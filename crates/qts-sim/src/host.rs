// SPDX-License-Identifier: Apache-2.0
//! The real-time host.
//!
//! A [`RealtimeHost`] owns a thread that steps a [`Session`] against the
//! wall clock at the physics rate, runs the force-feedback pipeline every
//! tick, talks to the steering device, and publishes poses for the renderer
//! to interpolate. Physics and force feedback therefore run at the physics
//! rate whatever the frame rate is.
//!
//! This is host code: it is the only place in the workspace that reads a
//! clock. The clock decides how many ticks to run and nothing else; no time
//! value ever reaches [`Simulation::step`].

use crate::direct_input::DirectInputs;
use crate::ffb_log::{FfbLogStatus, FfbLogger, CLIP_THRESHOLD};
use crate::ghost::{GhostLap, GhostRecorder};
use crate::lap_telemetry::LapRecorder;
use crate::session::Session;
use crate::telemetry;
use crate::wheel_link::{DeviceOpener, Plug, WheelLink};
use qts_core::input::{InputFrame, AXIS_MAX};
use qts_core::replay::ReplayRecorder;
use qts_core::step::{FixedStepDriver, Simulation};
use qts_ffb::{DeviceInfo, FfbConfig, FfbDevice, FfbInput, FfbPipeline, FfbSample};
use qts_telemetry::TelemetryWriter;
use qts_vehicle::drivetrain::DriveTelemetry;
use qts_vehicle::WheelOutput;
use std::fs::File;
use std::io::BufWriter;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, TryRecvError};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

/// The share of the wheel's peak torque "auto gain to peak" aims a lap's
/// peak at (D-158): 90 %, leaving room above it before the clip.
pub const PEAK_GAIN_TARGET: f64 = 0.9;
/// How long the sim thread sleeps between checks of the clock.
const IDLE_SLEEP: Duration = Duration::from_micros(250);
/// Longest stretch of ticks an input change is spread over, as a fraction
/// of a second.
const MAX_INPUT_RAMP_S: f64 = 0.05;

/// Settings for a host.
#[derive(Clone, Debug)]
pub struct HostOptions {
    /// Force-feedback pipeline configuration.
    pub ffb: FfbConfig,
    /// Most ticks run in one wake-up. Bounds catch-up after a stall.
    pub max_catch_up_ticks: u32,
    /// Spread each change of the analog inputs over the interval between
    /// input updates, so frame-rate input does not reach the physics as a
    /// staircase.
    pub interpolate_inputs: bool,
    /// File holding the best-lap ghost for this car and track. It is read
    /// at start if it exists and fits the session, and rewritten whenever
    /// a faster lap is driven. `None` keeps the ghost in memory only.
    pub ghost_path: Option<PathBuf>,
}

/// A device opened on a worker thread, or why not (D-206).
type OpenedFfb = Result<Box<dyn FfbDevice>, qts_ffb::FfbError>;
/// A lost wheel and directly read controls found again, or `None`.
type Relinked = Option<(Option<Box<dyn FfbDevice>>, Option<Box<DirectInputs>>)>;

/// Finds a lost wheel again (D-182): by its identifier, then by its name
/// among the attached devices, and reopens directly read controls. Runs on
/// a worker thread when the game has a window (D-206).
fn find_again(
    opener: &DeviceOpener,
    target: Option<(String, Option<isize>, String)>,
    map: Option<crate::direct_input::DirectInputMap>,
) -> Relinked {
    let mut device = None;
    if let Some((id, window, name)) = target {
        let by_name = || {
            (opener.list)()
                .into_iter()
                .find(|d| d.name == name)
                .ok_or_else(|| qts_ffb::FfbError::NotFound(name.clone()))
                .and_then(|d| (opener.ffb)(&d.id, window))
        };
        match (opener.ffb)(&id, window).or_else(|_| by_name()) {
            Ok(d) => device = Some(d),
            Err(_) => return None,
        }
    }
    let mut direct = None;
    if let Some(map) = map {
        let open = &opener.input;
        let (d, errors) = DirectInputs::open(map, |id| open(id).map_err(|e| e.to_string()));
        if !errors.is_empty() {
            return None;
        }
        direct = Some(Box::new(d));
    }
    Some((device, direct))
}

/// Pose of one wheel for drawing.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct WheelPose {
    /// Wheel centre in the car's body frame, m.
    pub center_body: [f64; 3],
    /// Steer angle relative to the body, rad.
    pub steer_angle: f64,
    /// Rotation about the spin axis, rad.
    pub spin_angle: f64,
}

/// Pose of the car for drawing, in the simulation's world frame (x forward,
/// y left, z up).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct RenderPose {
    /// Tick this pose belongs to.
    pub tick: u64,
    /// Position of the sprung centre of gravity, m.
    pub pos: [f64; 3],
    /// Orientation as a quaternion `[w, x, y, z]`.
    pub rot: [f64; 4],
    /// Wheel poses.
    pub wheels: [WheelPose; 4],
}

impl Default for RenderPose {
    fn default() -> Self {
        Self {
            tick: 0,
            pos: [0.0; 3],
            rot: [1.0, 0.0, 0.0, 0.0],
            wheels: [WheelPose::default(); 4],
        }
    }
}

impl RenderPose {
    /// The car's pose in `session` now.
    pub fn of(session: &Session) -> Self {
        let car = session.car();
        let s = &car.state;
        let mut wheels = [WheelPose::default(); 4];
        for (i, w) in wheels.iter_mut().enumerate() {
            let out = &car.output().wheels[i];
            *w = WheelPose {
                center_body: out.center_body,
                steer_angle: out.steer_angle,
                spin_angle: s.wheel_angle[i],
            };
        }
        Self {
            tick: session.tick(),
            pos: s.pos.to_array(),
            rot: [s.rot.w, s.rot.x, s.rot.y, s.rot.z],
            wheels,
        }
    }

    /// Blends two poses; `alpha` 0 gives `a`, 1 gives `b`.
    pub fn lerp(a: &RenderPose, b: &RenderPose, alpha: f64) -> RenderPose {
        let t = alpha.clamp(0.0, 1.0);
        let mix = |x: f64, y: f64| x + (y - x) * t;
        let mut out = *b;
        for i in 0..3 {
            out.pos[i] = mix(a.pos[i], b.pos[i]);
        }
        // Normalised linear blend along the shorter arc; poses one tick
        // apart are close enough that this is indistinguishable from slerp.
        let dot: f64 = (0..4).map(|i| a.rot[i] * b.rot[i]).sum();
        let sign = if dot < 0.0 { -1.0 } else { 1.0 };
        let mut norm = 0.0;
        for i in 0..4 {
            out.rot[i] = mix(a.rot[i], sign * b.rot[i]);
            norm += out.rot[i] * out.rot[i];
        }
        let norm = norm.sqrt();
        if norm > 1e-12 {
            for r in &mut out.rot {
                *r /= norm;
            }
        } else {
            out.rot = b.rot;
        }
        for i in 0..4 {
            let (wa, wb) = (&a.wheels[i], &b.wheels[i]);
            for k in 0..3 {
                out.wheels[i].center_body[k] = mix(wa.center_body[k], wb.center_body[k]);
            }
            out.wheels[i].steer_angle = mix(wa.steer_angle, wb.steer_angle);
            // Spin angles wrap at ±π; blend across the wrap.
            let mut delta = wb.spin_angle - wa.spin_angle;
            if delta > std::f64::consts::PI {
                delta -= 2.0 * std::f64::consts::PI;
            } else if delta < -std::f64::consts::PI {
                delta += 2.0 * std::f64::consts::PI;
            }
            out.wheels[i].spin_angle = wa.spin_angle + delta * t;
        }
        out
    }
}

/// Values for the HUD and debug overlay, from the latest tick.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct HudState {
    /// Tick these values belong to.
    pub tick: u64,
    /// Speed over the ground, m/s.
    pub speed: f64,
    /// Drivetrain values (gear, engine speed, battery).
    pub drive: DriveTelemetry,
    /// Per-wheel values (slip, load, temperatures).
    pub wheels: [WheelOutput; 4],
    /// Raw steering torque, N·m.
    pub steering_torque_nm: f64,
    /// Brake bias in use, percent of the brake torque at the front (D-151).
    pub brake_bias_front_pct: f64,
    /// Hits on trees and barriers so far.
    pub impact_count: u32,
    /// Impulse of the last hit, N·s.
    pub impact_impulse_ns: f64,
    /// Toe and camber knocked out per corner, rad (D-185).
    pub alignment_damage: [[f64; 2]; 4],
    /// Hits that bent a corner.
    pub alignment_hits: u32,
    /// Steering-wheel angle the sim is using, rad.
    pub steering_wheel_angle: f64,
    /// Acceleration in body axes, m/s².
    pub accel_body: [f64; 3],
    /// True while a timed run is in progress.
    pub run_active: bool,
    /// Time in the current run, s.
    pub run_time_s: f64,
    /// Duration of the last completed run, s. Zero if none.
    pub last_time_s: f64,
    /// Best completed run, s. Zero if none.
    pub best_time_s: f64,
    /// Completed runs.
    pub runs: u32,
    /// Cones down in the current run.
    pub cones_hit: u32,
    /// Cones down in the last completed run.
    pub last_cones_hit: u32,
    /// Runs that reached the finish without taking the course.
    pub invalid_runs: u32,
    /// True once the current lap has gone beyond the track limits.
    pub limits_broken: bool,
    /// Times the track limits were broken this session.
    pub limit_breaches: u32,
    /// Controls the physics used on the last tick: steering (−1 to 1,
    /// positive left), accelerator, brake, clutch and handbrake (0 to 1).
    pub input: [f64; 5],
    /// Gear the controls asked for on the last tick: an H-pattern lever's
    /// gate (0 in neutral, -1 reverse), or `GEAR_NO_REQUEST` when no
    /// shifter is in use. When it differs from the gearbox's gear, the
    /// gear did not go in (clutch not down, or revs not matched).
    pub lever: i8,
}

impl HudState {
    pub(crate) fn of(session: &Session) -> Self {
        let out = session.car().output();
        let t = session.timing();
        Self {
            tick: session.tick(),
            speed: out.speed,
            drive: out.drive,
            wheels: out.wheels,
            steering_torque_nm: out.steering_torque_nm,
            impact_count: session.impact().0,
            brake_bias_front_pct: session.brake_bias_front_pct(),
            impact_impulse_ns: session.impact().1,
            alignment_damage: session.alignment_damage().0,
            alignment_hits: session.alignment_damage().1,
            steering_wheel_angle: out.steering_wheel_angle,
            accel_body: out.accel_body,
            run_active: t.running,
            run_time_s: session.run_time(),
            last_time_s: session.ticks_to_seconds(t.last_ticks),
            best_time_s: session.ticks_to_seconds(t.best_ticks),
            runs: t.runs,
            cones_hit: t.cones_hit,
            last_cones_hit: t.last_cones_hit,
            invalid_runs: t.invalid_runs,
            limits_broken: t.limits_broken && t.running,
            limit_breaches: t.limit_breaches,
            input: [0.0; 5],
            lever: qts_core::input::GEAR_NO_REQUEST,
        }
    }
}

/// How late driver input reaches the physics, measured over about the
/// last second. Times are from when the value was read to the end of the
/// tick that first used it in full.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct InputDelay {
    /// Per-frame path: mean time from the front end handing over a value
    /// to the physics having all of it (the hand-over is spread over the
    /// ticks until the next frame), ms. Does not include how old the value
    /// already was when the front end read it.
    pub frame_mean_ms: f64,
    /// Per-frame path, largest, ms.
    pub frame_max_ms: f64,
    /// Device read on the physics thread: mean time from the read to the
    /// end of the tick that used it, ms.
    pub direct_mean_ms: f64,
    /// Device read on the physics thread, largest, ms.
    pub direct_max_ms: f64,
    /// Measured lag of the front end's steering behind the device's read
    /// on the physics thread, ms, when both read the same wheel. This one
    /// includes everything: the front end's polling, its frame and the
    /// hand-over.
    pub frame_steer_lag_ms: Option<f64>,
    /// Force commands written to the wheel per second of real time, measured
    /// (D-155). The preset asks for `device_update_rate_hz`; the host can
    /// only write on a tick, so this is what reaches the device driver.
    pub ffb_write_rate_hz: f64,
    /// Longest real time between two force commands, ms.
    pub ffb_gap_max_ms: f64,
    /// Input to force: mean time from the start of the tick that read the
    /// controls to the force command that first carries their effect, ms
    /// (D-155). Ends where the command is handed to the device driver; the
    /// driver, USB and the base's own loop come after and are not measured.
    pub input_to_ffb_mean_ms: f64,
    /// Input to force, largest, ms.
    pub input_to_ffb_max_ms: f64,
}

#[derive(Default)]
struct DelayWindow {
    frame_sum: f64,
    frame_n: u32,
    frame_max: f64,
    direct_sum: f64,
    direct_n: u32,
    direct_max: f64,
    writes: u32,
    gap_max: f64,
    io_sum: f64,
    io_max: f64,
}

impl DelayWindow {
    fn report(&self, lag: Option<f64>, window_s: f64) -> InputDelay {
        let mean = |sum: f64, n: u32| if n > 0 { sum / f64::from(n) } else { 0.0 };
        InputDelay {
            frame_mean_ms: mean(self.frame_sum, self.frame_n) * 1000.0,
            frame_max_ms: self.frame_max * 1000.0,
            direct_mean_ms: mean(self.direct_sum, self.direct_n) * 1000.0,
            direct_max_ms: self.direct_max * 1000.0,
            frame_steer_lag_ms: lag,
            ffb_write_rate_hz: f64::from(self.writes) / window_s.max(1e-9),
            ffb_gap_max_ms: self.gap_max * 1000.0,
            input_to_ffb_mean_ms: mean(self.io_sum, self.writes) * 1000.0,
            input_to_ffb_max_ms: self.io_max * 1000.0,
        }
    }
}

/// Health and diagnostics of a running host.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct HostStatus {
    /// The open steering device, if any.
    pub device: Option<DeviceInfo>,
    /// Whether the wheel is there (D-140).
    pub wheel: WheelLink,
    /// Name of the wheel being reconnected or last connected.
    pub wheel_name: String,
    /// Last device or file error, cleared when the next related command
    /// succeeds.
    pub last_error: Option<String>,
    /// True while force output is enabled.
    pub ffb_enabled: bool,
    /// Latest force-feedback pipeline sample.
    pub ffb: FfbSample,
    /// Share of recent ticks (about the last second) in which the soft clip
    /// was compressing the output.
    pub clip_fraction: f64,
    /// Share of the lap in progress spent clipping, percent.
    pub clip_lap_percent: f64,
    /// Share of the last finished lap spent clipping, percent.
    pub clip_last_lap_percent: Option<f64>,
    /// Force-feedback ticks since the host started, those clipping and
    /// the sum of the output's size (full scale 1), for measuring clipping
    /// over any stretch by difference (the blind A/B test, D-201).
    pub ffb_ticks: u64,
    /// See [`HostStatus::ffb_ticks`].
    pub ffb_clipped_ticks: u64,
    /// See [`HostStatus::ffb_ticks`].
    pub ffb_abs_output_sum: f64,
    /// A practice save point is held (D-202).
    pub has_save_point: bool,
    /// Times the car was put back at the save point in this session.
    pub restores: u32,
    /// The gain that keeps clipping under [`GAIN_TARGET_CLIP_PERCENT`] on
    /// this lap (D-123), once there are enough samples.
    pub suggested_gain: Option<f64>,
    /// The gain that puts this lap's peak at 90 % of the wheel's peak
    /// torque (D-158).
    pub suggested_gain_peak: Option<f64>,
    /// Largest `|requested|` force over the last two seconds or so, as a
    /// fraction of the device's peak. Above the soft-clip knee the wheel is
    /// being compressed; above one it is saturated.
    pub peak_requested: f64,
    /// The force-feedback log, if one was asked for.
    pub ffb_log: FfbLogStatus,
    /// Ticks simulated per second of real time, measured.
    pub measured_tick_rate_hz: f64,
    /// The fixed physics rate the session steps at, Hz. Physics and force
    /// feedback run at this rate on the host thread whatever the frame
    /// rate is.
    pub tick_rate_hz: u32,
    /// Mean wall-clock time of one tick (physics step and force-feedback
    /// pipeline) over the last second, microseconds.
    pub step_mean_us: f64,
    /// Longest single tick over the last second, microseconds. A tick must
    /// take less than the tick period (1000 µs at 1000 Hz) for the host to
    /// keep up.
    pub step_worst_us: f64,
    /// Most ticks run in a single wake-up during the last second. Above a
    /// handful means the thread is being scheduled late.
    pub worst_wake_ticks: u32,
    /// Real time discarded because the host fell too far behind, s.
    pub dropped_time_s: f64,
    /// A mapped input device reports 0 on every axis: asleep, or its
    /// pedals unplugged; its pedals are read as released (D-173).
    pub input_silent: bool,
    /// Rows written to the telemetry file, if one is open.
    pub telemetry_rows: Option<u64>,
    /// Laps written to per-lap telemetry files, if lap telemetry is on.
    pub lap_files: Option<u32>,
    /// The newest lap file written, or what went wrong.
    pub lap_file_last: String,
    /// Frames in the replay being recorded, if any.
    pub replay_frames: Option<usize>,
    /// True while the simulation is paused.
    pub paused: bool,
    /// Angle of the physical wheel, rad, positive left, if a device reports
    /// it.
    pub device_angle_rad: Option<f64>,
    /// True while controls are read from their devices on the physics
    /// thread.
    pub direct_inputs: bool,
    /// How late input reaches the physics.
    pub input_delay: InputDelay,
}

/// A second car driven by the computer (D-122): an opponent or a tandem
/// lead. It runs its own session on the same track, stepped with the
/// player's. Since D-144 the two bodies touch: see [`crate::contact`].
pub struct Opponent {
    /// Its session.
    pub session: Session,
    /// Its driver.
    pub driver: crate::ai::AiDriver,
    /// True for a tandem lead (started ahead), judged by the tandem judge
    /// (D-137).
    pub lead: bool,
    /// True for a tandem chase car (started behind, D-142): it keeps its
    /// gap to the player, and the tandem judge scores it.
    pub chase: bool,
    /// A race against the player, timed from the first step (D-139).
    pub race: Option<crate::championship::RaceJudge>,
}

impl Opponent {
    /// An opponent in `session`, starting `ahead_m` along the line from the
    /// start: a tandem lead starts ahead of the player, a tandem chase car
    /// (negative `ahead_m`) behind.
    pub fn new(mut session: Session, mut driver: crate::ai::AiDriver, ahead_m: f64) -> Self {
        if ahead_m > 0.0 {
            driver.place_ahead(&mut session, ahead_m);
        } else if ahead_m < 0.0 {
            driver.place_behind(&mut session, -ahead_m);
        }
        Self {
            session,
            driver,
            lead: ahead_m > 0.0,
            chase: ahead_m < 0.0,
            race: None,
        }
    }

    /// The same, racing the player over `laps` laps (D-139).
    #[must_use]
    pub fn racing(mut self, laps: u32) -> Self {
        self.race = Some(crate::championship::RaceJudge::new(laps));
        self
    }
}

/// Clipping the gain helper aims under, percent of a lap (D-123); a little
/// under the 2 percent asked for, as the estimate is not exact.
pub const GAIN_TARGET_CLIP_PERCENT: f64 = 1.5;

/// Instructions for the sim thread.
pub enum HostCommand {
    /// Let the computer drive the player's car through the same inputs
    /// (D-122), or hand it back with `None`. For the render bench and
    /// demonstrations; the session should have no assists.
    SetAiDriver(Option<crate::ai::AiConfig>),
    /// Start a drift-school drill (D-169), or stop it with `None`.
    SetDrill(Option<crate::drift_school::Drill>),
    /// Add a computer-driven car beside the player's, or remove it.
    SetOpponent(Option<Box<Opponent>>),
    /// Unplug every device in software (true) or plug them back (false),
    /// to check the handling of a lost wheel (D-140).
    SimulateUnplug(bool),
    /// Open a steering device by identifier. `window` is the native handle
    /// of the application window.
    OpenDevice {
        /// Identifier from `qts_ffb::platform::enumerate`.
        id: String,
        /// Native window handle, if the platform needs one.
        window: Option<isize>,
    },
    /// Release the steering device.
    CloseDevice,
    /// Replace the pipeline configuration.
    SetFfbConfig(Box<FfbConfig>),
    /// Enable or disable force output without closing the device.
    SetFfbEnabled(bool),
    /// Take steering directly from the open device at the physics rate,
    /// mapping its angle one-to-one onto the car's steering wheel.
    SetDirectSteering(bool),
    /// Map the wheel's angle one to one onto the car's steering wheel,
    /// using the base's rotation (on by default).
    SetMatchRotation(bool),
    /// Start writing telemetry to a file at about the given sample rate.
    StartTelemetry {
        /// Output path.
        path: PathBuf,
        /// Rows per second.
        sample_rate_hz: f64,
    },
    /// Close the telemetry file.
    StopTelemetry,
    /// Write every lap to its own telemetry file in this directory, or
    /// stop with `None`.
    SetLapTelemetry(Option<PathBuf>),
    /// Start recording a replay from the current state.
    StartReplay {
        /// Ticks between stored state hashes.
        hash_interval: u32,
    },
    /// Stop recording and write the replay to a file.
    StopReplay {
        /// Output path.
        path: PathBuf,
    },
    /// Write the replay recorded so far to a file and keep recording.
    SaveReplay {
        /// Output path.
        path: PathBuf,
    },
    /// Pause or resume stepping.
    SetPaused(bool),
    /// Log the force-feedback signal for the next full lap into a CSV file.
    StartFfbLog {
        /// Output path.
        path: PathBuf,
    },
    /// Stop the force-feedback log, saving a lap in progress as far as it
    /// went.
    StopFfbLog,
    /// Read the mapped controls from their devices every tick, or stop
    /// (`None`) and use only what the front end sends.
    SetDirectInputs(Option<Box<DirectInputs>>),
    /// Keep the session's state as the practice save point (D-202).
    SavePoint,
    /// Put the car back at the save point (D-202). Refused with another
    /// car on the track or a drill running. From then on no lap of this
    /// session is kept as a time-trial record or ghost, and the replay
    /// restarts from the restored state.
    RestorePoint,
}

impl std::fmt::Debug for HostCommand {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let name = match self {
            HostCommand::OpenDevice { .. } => "OpenDevice",
            HostCommand::CloseDevice => "CloseDevice",
            HostCommand::SetFfbConfig(_) => "SetFfbConfig",
            HostCommand::SetFfbEnabled(_) => "SetFfbEnabled",
            HostCommand::SetDirectSteering(_) => "SetDirectSteering",
            HostCommand::SetMatchRotation(_) => "SetMatchRotation",
            HostCommand::StartTelemetry { .. } => "StartTelemetry",
            HostCommand::StopTelemetry => "StopTelemetry",
            HostCommand::SetLapTelemetry(_) => "SetLapTelemetry",
            HostCommand::StartReplay { .. } => "StartReplay",
            HostCommand::StopReplay { .. } => "StopReplay",
            HostCommand::SetAiDriver(_) => "SetAiDriver",
            HostCommand::SetDrill(_) => "SetDrill",
            HostCommand::SetOpponent(_) => "SetOpponent",
            HostCommand::SimulateUnplug(_) => "SimulateUnplug",
            HostCommand::SaveReplay { .. } => "SaveReplay",
            HostCommand::SetPaused(_) => "SetPaused",
            HostCommand::StartFfbLog { .. } => "StartFfbLog",
            HostCommand::StopFfbLog => "StopFfbLog",
            HostCommand::SetDirectInputs(_) => "SetDirectInputs",
            HostCommand::SavePoint => "SavePoint",
            HostCommand::RestorePoint => "RestorePoint",
        };
        f.write_str(name)
    }
}

#[derive(Default)]
struct InputSlot {
    frame: InputFrame,
    sequence: u64,
    sent_at: Option<Instant>,
}

#[derive(Default)]
struct Published {
    previous: RenderPose,
    current: RenderPose,
    alpha: f64,
    hud: HudState,
    cones_down: Vec<bool>,
    ghost: Option<RenderPose>,
    opponent: Option<RenderPose>,
    race: Option<crate::championship::RaceState>,
    ghost_time_s: f64,
    ghost_score: Option<f64>,
    ghost_delta_s: Option<f64>,
    ghost_setup: String,
    drill: Option<(crate::drift_school::Drill, crate::drift_school::DrillState)>,
}

struct Shared {
    stop: AtomicBool,
    coach: Mutex<Option<Arc<Mutex<crate::coach::CoachSlot>>>>,
    drift: Mutex<Option<Arc<Mutex<crate::drift::DriftSlot>>>>,
    input: Mutex<InputSlot>,
    commands: Mutex<Vec<HostCommand>>,
    published: Mutex<Published>,
    status: Mutex<HostStatus>,
}

impl Shared {
    fn for_session(session: &Session) -> Arc<Self> {
        let pose = RenderPose::of(session);
        Arc::new(Shared {
            stop: AtomicBool::new(false),
            coach: Mutex::new(None),
            drift: Mutex::new(None),
            input: Mutex::new(InputSlot::default()),
            commands: Mutex::new(Vec::new()),
            published: Mutex::new(Published {
                previous: pose,
                current: pose,
                alpha: 1.0,
                hud: HudState::of(session),
                cones_down: session.timing().cone_down.clone(),
                ghost: None,
                opponent: None,
                race: None,
                ghost_time_s: 0.0,
                ghost_score: None,
                ghost_delta_s: None,
                ghost_setup: String::new(),
                drill: None,
            }),
            status: Mutex::new(HostStatus {
                ffb_enabled: true,
                ..HostStatus::default()
            }),
        })
    }
}

/// Locks a mutex, recovering the data if another thread panicked while
/// holding it. The protected values are plain data that stay usable.
fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Builds the pipeline input for the session's last tick.
pub fn ffb_input(session: &Session, device_angle_rad: Option<f64>) -> FfbInput {
    let out = session.car().output();
    let surfaces = session.track().surfaces();
    let on_kerb = |i: usize| {
        surfaces
            .get(usize::from(out.wheels[i].surface_index))
            .is_some_and(|s| s.id == "kerb")
    };
    let kerb_contact = 0.5 * (f64::from(u8::from(on_kerb(0))) + f64::from(u8::from(on_kerb(1))));
    let (clutch_shudder, gear_grind) = drivetrain_cues(&out.drive);
    FfbInput {
        // A hit on a tree or barrier adds a short kick to the column torque.
        steering_torque_nm: out.steering_torque_nm + session.impact_kick_nm(),
        device_angle_rad,
        front_load_difference_n: out.wheels[0].load - out.wheels[1].load,
        kerb_contact,
        clutch_shudder,
        gear_grind,
        lock_angle_rad: Some(session.car().params().steering.max_wheel_angle_rad),
        rear_axle_slip_rad: rear_axle_slip(session),
        front_slip_rad: 0.5 * (out.wheels[0].slip_angle.abs() + out.wheels[1].slip_angle.abs()),
        // Loose-surface rumble under the fronts, up from rest by 5 m/s.
        surface_rumble: 0.5
            * (0..2)
                .map(|i| {
                    surfaces
                        .get(usize::from(out.wheels[i].surface_index))
                        .map_or(0.0, |s| s.ffb_rumble)
                })
                .sum::<f64>()
            * (out.speed / 5.0).clamp(0.0, 1.0),
        kerb_rumble: kerb_rumble(session),
        kerb_rumble_hz: out.speed / KERB_RIB_PITCH_M,
    }
}

/// Spacing of a kerb's ribs, m (D-196): the kerb surface's texture
/// wavelength. Club kerbs are ridged across at a few tenths of a metre;
/// judgement, not measured.
pub const KERB_RIB_PITCH_M: f64 = 0.3;

/// Kerb height at which the rumble is at full strength, m (D-196): the top
/// of the club-circuit kerbs of the tracks (25 to 50 mm, D-156). A flat
/// painted kerb still has ridged paint: it rumbles at [`KERB_FLAT_SHARE`].
pub const KERB_FULL_HEIGHT_M: f64 = 0.04;

/// Share of the kerb rumble on a kerb with no height (D-196); judgement.
pub const KERB_FLAT_SHARE: f64 = 0.3;

/// Kerb rumble under the front tyres, 0 to 1 (D-196): for each front tyre
/// on a kerb surface, how high up the kerb's profile it sits, with the
/// flat share as a floor; averaged over the two, and faded in from rest by
/// 10 m/s, below which the ribs are single knocks the road detail carries.
pub fn kerb_rumble(session: &Session) -> f64 {
    let car = session.car();
    let out = car.output();
    let track = session.track();
    let surfaces = track.surfaces();
    let st = &car.state;
    let share = (0..2)
        .map(|i| {
            let w = &out.wheels[i];
            let on_kerb = surfaces
                .get(usize::from(w.surface_index))
                .is_some_and(|s| s.id == "kerb");
            if !on_kerb {
                return 0.0;
            }
            let [x, y, z] = w.center_body;
            let c = st.pos + st.rot.rotate(qts_core::math::Vec3::new(x, y, z));
            let up = (track.kerb_ridge(c.x, c.y) / KERB_FULL_HEIGHT_M).clamp(0.0, 1.0);
            KERB_FLAT_SHARE + (1.0 - KERB_FLAT_SHARE) * up
        })
        .sum::<f64>()
        * 0.5;
    share * (out.speed / 10.0).clamp(0.0, 1.0)
}

/// Slip of the rear axle, rad (D-166): the direction its centre moves
/// against the body's heading, positive when it moves left. Zero when
/// barely moving.
pub fn rear_axle_slip(session: &Session) -> f64 {
    let out = session.car().output();
    let body = &session.car().params().body;
    let b = body.wheelbase_m - body.cg_to_front_axle_m;
    let (vx, vy) = (out.vel_body[0], out.vel_body[1] - b * out.yaw_rate);
    if vx.hypot(vy) < 2.0 {
        return 0.0;
    }
    qts_core::math::fm::atan2(vy, vx.abs().max(0.5))
}

/// Clutch-shudder and gear-grind intensities, 0 to 1, from the drivetrain.
///
/// Shudder grows with the share of the clutch's capacity it is carrying
/// while slipping at low speed, where judder lives, and fades once the
/// plates lock or slip fast. Grind grows with the speed the synchroniser
/// is failing to match. Both are cues chosen by judgement, not measured.
pub fn drivetrain_cues(d: &DriveTelemetry) -> (f64, f64) {
    let smooth = |x: f64| {
        let x = x.clamp(0.0, 1.0);
        x * x * (3.0 - 2.0 * x)
    };
    let slip = d.clutch_slip_rad_s.abs();
    let shudder = if d.clutch_capacity_nm > 0.0 && d.clutch_engagement > 0.0 {
        let load = (d.clutch_torque_nm.abs() / d.clutch_capacity_nm).min(1.0);
        let window = smooth((slip - 2.0) / 10.0) * (1.0 - smooth((slip - 60.0) / 120.0));
        (2.0 * load).min(1.0) * window
    } else {
        0.0
    };
    let grind = if d.grinding {
        0.3 + 0.7 * (d.grind_speed_rad_s / 150.0).min(1.0)
    } else {
        0.0
    };
    (shudder, grind)
}

/// A session running in real time on its own thread.
pub struct RealtimeHost {
    shared: Arc<Shared>,
    thread: Option<JoinHandle<Session>>,
}

impl RealtimeHost {
    /// Starts stepping `session` in real time.
    pub fn start(session: Session, options: HostOptions) -> Result<Self, String> {
        let pipeline = FfbPipeline::new(options.ffb.clone(), session.tick_rate_hz())?;
        let shared = Shared::for_session(&session);
        let thread_shared = Arc::clone(&shared);
        let thread = std::thread::Builder::new()
            .name("sim".into())
            .spawn(move || SimThread::new(session, pipeline, options, thread_shared).run())
            .map_err(|e| format!("could not start the simulation thread: {e}"))?;
        Ok(Self {
            shared,
            thread: Some(thread),
        })
    }

    /// Supplies the latest driver input. Call as often as input is sampled.
    pub fn set_input(&self, frame: InputFrame) {
        let mut slot = lock(&self.shared.input);
        slot.frame = frame;
        slot.sequence += 1;
        slot.sent_at = Some(Instant::now());
    }

    /// The coach's newest corner-by-corner report on the last counted lap
    /// against the best lap before it (D-106).
    pub fn coach(&self) -> crate::coach::CoachSlot {
        lock(&self.shared.coach)
            .as_ref()
            .map(|slot| lock(slot).clone())
            .unwrap_or_default()
    }

    /// The drift judge's state (D-114): inactive on a track without zones.
    pub fn drift(&self) -> crate::drift::DriftSlot {
        lock(&self.shared.drift)
            .as_ref()
            .map(|slot| lock(slot).clone())
            .unwrap_or_default()
    }

    /// Queues a command for the sim thread.
    pub fn send(&self, command: HostCommand) {
        lock(&self.shared.commands).push(command);
    }

    /// The pose to draw now (interpolated between the last two ticks) and
    /// the latest HUD values.
    pub fn render(&self) -> (RenderPose, HudState) {
        let p = lock(&self.shared.published);
        (RenderPose::lerp(&p.previous, &p.current, p.alpha), p.hud)
    }

    /// Pose of the best-lap ghost at this moment of the current run, if a
    /// run is in progress and a best lap exists, and that lap's time in
    /// seconds (zero if there is none).
    pub fn ghost(&self) -> (Option<RenderPose>, f64) {
        let p = lock(&self.shared.published);
        (p.ghost, p.ghost_time_s)
    }

    /// Pose of the computer-driven car, if there is one (D-122).
    pub fn opponent(&self) -> Option<RenderPose> {
        lock(&self.shared.published).opponent
    }

    /// The race against the computer, if one is on (D-139).
    pub fn race(&self) -> Option<crate::championship::RaceState> {
        lock(&self.shared.published).race.clone()
    }

    /// Drift score of the ghost's lap, on a track with judged corners.
    pub fn ghost_score(&self) -> Option<f64> {
        lock(&self.shared.published).ghost_score
    }

    /// Time against the best lap at the car's present position, s;
    /// negative is ahead. `None` when there is nothing to compare with.
    pub fn ghost_delta(&self) -> Option<f64> {
        lock(&self.shared.published).ghost_delta_s
    }

    /// The drift-school drill under way and where it stands (D-169).
    pub fn drill(&self) -> Option<(crate::drift_school::Drill, crate::drift_school::DrillState)> {
        lock(&self.shared.published).drill.clone()
    }

    /// Setup the best lap was driven with, as canonical text (empty for
    /// the car as delivered or when there is no best lap).
    pub fn ghost_setup(&self) -> String {
        lock(&self.shared.published).ghost_setup.clone()
    }

    /// Which cones are currently knocked down, in track cone order.
    pub fn cones_down(&self) -> Vec<bool> {
        lock(&self.shared.published).cones_down.clone()
    }

    /// Current diagnostics.
    pub fn status(&self) -> HostStatus {
        lock(&self.shared.status).clone()
    }

    /// Stops the thread and returns the session in its final state.
    pub fn stop(mut self) -> Option<Session> {
        self.shared.stop.store(true, Ordering::SeqCst);
        self.thread.take().and_then(|t| t.join().ok())
    }
}

impl Drop for RealtimeHost {
    fn drop(&mut self) {
        self.shared.stop.store(true, Ordering::SeqCst);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

/// The host's per-tick work driven by the caller's clock instead of its
/// own thread: the same input ramping, physics step and force-feedback
/// pipeline as [`RealtimeHost`], for tests that script the timing (render
/// stalls, a late wake-up) and for benchmarks.
pub struct SteppedHost {
    sim: SimThread,
    driver: FixedStepDriver,
}

impl SteppedHost {
    /// Wraps `session` as the real-time host would.
    pub fn new(session: Session, options: HostOptions) -> Result<Self, String> {
        let pipeline = FfbPipeline::new(options.ffb.clone(), session.tick_rate_hz())?;
        let shared = Shared::for_session(&session);
        let driver = FixedStepDriver::new(session.tick_rate_hz(), options.max_catch_up_ticks);
        Ok(Self {
            sim: SimThread::new(session, pipeline, options, shared),
            driver,
        })
    }

    /// Supplies the latest driver input, as the renderer would.
    pub fn set_input(&self, frame: InputFrame) {
        let mut slot = lock(&self.sim.shared.input);
        slot.frame = frame;
        slot.sequence += 1;
        slot.sent_at = Some(Instant::now());
    }

    /// Lets `elapsed_s` of the caller's time pass, as one wake-up of the
    /// host thread: runs the ticks that are due and returns each tick's
    /// force-feedback sample.
    pub fn advance(&mut self, elapsed_s: f64) -> Vec<FfbSample> {
        self.sim.service_link();
        let ticks = if self.sim.paused {
            0
        } else {
            self.driver.advance(elapsed_s)
        };
        let mut out = Vec::new();
        for _ in 0..ticks {
            if self.sim.paused {
                break;
            }
            self.sim.tick();
            out.push(self.sim.last_sample);
        }
        out
    }

    /// The session being stepped.
    pub fn session(&self) -> &Session {
        &self.sim.session
    }

    /// Opens devices with `opener` instead of the platform's (D-140).
    pub fn set_device_opener(&mut self, opener: DeviceOpener) {
        self.sim.opener = self.sim.plug.opener(opener);
    }

    /// The force-feedback configuration in use.
    pub fn ffb_config(&self) -> &FfbConfig {
        self.sim.pipeline.config()
    }

    /// Runs a command as the real-time host's thread would.
    pub fn command(&mut self, command: HostCommand) {
        self.sim.handle(command);
    }

    /// Times the car was put back at the save point (D-202), and the last
    /// command error.
    pub fn restores(&self) -> (u32, Option<&str>) {
        (self.sim.restores, self.sim.last_error.as_deref())
    }

    /// The wheel's state and whether the session is paused.
    pub fn wheel(&self) -> (WheelLink, bool) {
        (self.sim.link, self.sim.paused)
    }

    /// Tries to reconnect a lost wheel now rather than at the next retry.
    pub fn retry_wheel_now(&mut self) {
        self.sim.retry_at = None;
        self.sim.service_link();
    }

    /// Mean and worst tick time since the last call, microseconds.
    pub fn take_step_report(&mut self) -> (f64, f64) {
        self.sim.take_step_report()
    }
}

struct SimThread {
    session: Session,
    pipeline: FfbPipeline,
    options: HostOptions,
    shared: Arc<Shared>,
    device: Option<Box<dyn FfbDevice>>,
    // Keeping hold of the wheel (D-140).
    opener: DeviceOpener,
    plug: Plug,
    link: WheelLink,
    wheel_name: String,
    /// The force-feedback device asked for: identifier, window, name.
    ffb_target: Option<(String, Option<isize>, String)>,
    /// The input map asked for, calibration included.
    direct_map: Option<crate::direct_input::DirectInputMap>,
    /// The last tick's direct read found a silent device (D-173).
    input_silent: bool,
    retry_at: Option<Instant>,
    /// A device being opened on a worker thread (D-206): DirectInput's
    /// device listing takes about a quarter of a second, which stood the
    /// simulation still when it ran here.
    opening: Option<(String, Option<isize>, Receiver<OpenedFfb>)>,
    /// A lost wheel being found again on a worker thread (D-206).
    relinking: Option<Receiver<Relinked>>,
    /// Set when a device failed during a tick.
    wheel_failed: Option<String>,
    ffb_enabled: bool,
    direct_steering: bool,
    match_rotation: bool,
    paused: bool,
    telemetry: Option<TelemetryWriter<BufWriter<File>>>,
    laps: Option<LapRecorder>,
    recorder: Option<ReplayRecorder>,
    ghost: GhostRecorder,
    /// The best run through each judged drift zone (D-162).
    zone_ghosts: crate::zone_ghost::ZoneGhosts,
    /// The drift-school drill under way (D-169).
    drill: Option<crate::drift_school::DrillJudge>,
    /// Every counted lap kept as a verifiable record if it is among this
    /// computer's best (D-167).
    trials: crate::time_trial::TrialKeeper,
    ai: Option<crate::ai::AiDriver>,
    opponent: Option<Box<Opponent>>,
    opponent_prev: Option<RenderPose>,
    opponent_cur: Option<RenderPose>,
    /// Contact with the other car this tick (D-144).
    contact: Option<crate::contact::Contact>,
    coach: crate::coach::CoachRecorder,
    drift: crate::drift::DriftJudge,
    tandem: Option<crate::tandem::TandemJudge>,
    row: Vec<f64>,
    // Input interpolation.
    seen_sequence: u64,
    ticks_since_input: u32,
    ramp_from: InputFrame,
    ramp_to: InputFrame,
    ramp_len: u32,
    ramp_pos: u32,
    // Device angle, ramped between reads.
    device_divider: u32,
    device_phase: u32,
    angle_from: f64,
    angle_to: f64,
    angle_valid: bool,
    // Published poses.
    previous: RenderPose,
    current: RenderPose,
    last_sample: FfbSample,
    last_error: Option<String>,
    clip_fraction: f64,
    ffb_ticks: u64,
    ffb_clipped_ticks: u64,
    ffb_abs_output_sum: f64,
    save_point: Option<Vec<u8>>,
    restores: u32,
    clip_lap: crate::lap_telemetry::LapClipMeter,
    gain_helper: crate::lap_telemetry::GainHelper,
    // Peak requested force: the current and previous one-second windows.
    peak_now: f64,
    peak_before: f64,
    peak_ticks: u32,
    ffb_log: Option<FfbLogger>,
    ffb_log_status: FfbLogStatus,
    // Driver input read on this thread, and delay measurement.
    direct: Option<Box<DirectInputs>>,
    ramp_sent_at: Option<Instant>,
    delay: DelayWindow,
    /// When the last force command went to the wheel (D-155).
    last_write: Option<Instant>,
    /// Start of the oldest tick whose controls no force command has
    /// carried yet (D-155).
    unsent_read: Option<Instant>,
    delay_report: InputDelay,
    last_frame: InputFrame,
    // Wall-clock time per tick over the current one-second window.
    step_sum_s: f64,
    step_n: u32,
    step_worst_s: f64,
}

fn ramp_axis(from: i16, to: i16, pos: u32, len: u32) -> i16 {
    if pos >= len {
        return to;
    }
    let t = f64::from(pos) / f64::from(len);
    (f64::from(from) + (f64::from(to) - f64::from(from)) * t).round() as i16
}

impl SimThread {
    fn new(
        session: Session,
        pipeline: FfbPipeline,
        options: HostOptions,
        shared: Arc<Shared>,
    ) -> Self {
        let plug = Plug::default();
        let pose = RenderPose::of(&session);
        let rate = f64::from(session.tick_rate_hz());
        let device_divider = (rate / options.ffb.device_update_rate_hz).round().max(1.0) as u32;
        // A missing, unreadable or mismatched ghost file just means no ghost.
        let saved = options
            .ghost_path
            .as_ref()
            .and_then(|path| std::fs::read(path).ok())
            .and_then(|bytes| GhostLap::from_bytes(&bytes).ok())
            .filter(|lap| lap.fits(&session) && lap.is_valid_lap(&session));
        // The coach's best lap lives next to the ghost file.
        let coach = crate::coach::CoachRecorder::new(
            &session,
            options
                .ghost_path
                .as_ref()
                .map(|p| p.with_extension("coach.csv")),
        );
        *lock(&shared.coach) = Some(coach.slot());
        let drift = crate::drift::DriftJudge::new(&session);
        *lock(&shared.drift) = Some(drift.slot());
        // Zone ghosts live beside the lap ghost, in `zones` (D-162).
        let zone_dir = options
            .ghost_path
            .as_ref()
            .and_then(|p| p.parent())
            .map(|d| d.join("zones"));
        let zone_ghosts = crate::zone_ghost::ZoneGhosts::new(&session, zone_dir.as_deref());
        // Time-trial records beside the ghosts, in `records` (D-167).
        let record_dir = options
            .ghost_path
            .as_ref()
            .and_then(|p| p.parent())
            .and_then(|d| d.parent())
            .map(|d| d.join("records"));
        let trials = crate::time_trial::TrialKeeper::new(&session, record_dir.as_deref());
        Self {
            drift,
            tandem: None,
            // On a drift track the ghost is the best-scored lap (D-118).
            ai: None,
            opponent: None,
            opponent_prev: None,
            opponent_cur: None,
            contact: None,
            ghost: if session.track().def().drift.is_some() {
                GhostRecorder::by_drift_score(saved)
            } else {
                GhostRecorder::new(saved)
            },
            coach,
            zone_ghosts,
            drill: None,
            trials,
            session,
            pipeline,
            options,
            shared,
            device: None,
            ffb_enabled: true,
            direct_steering: false,
            match_rotation: true,
            paused: false,
            telemetry: None,
            laps: None,
            recorder: None,
            row: Vec::new(),
            seen_sequence: 0,
            ticks_since_input: 0,
            ramp_from: InputFrame::default(),
            ramp_to: InputFrame::default(),
            ramp_len: 1,
            ramp_pos: 1,
            device_divider,
            device_phase: 0,
            angle_from: 0.0,
            angle_to: 0.0,
            angle_valid: false,
            previous: pose,
            current: pose,
            last_sample: FfbSample::default(),
            last_error: None,
            clip_fraction: 0.0,
            ffb_ticks: 0,
            ffb_clipped_ticks: 0,
            ffb_abs_output_sum: 0.0,
            save_point: None,
            restores: 0,
            clip_lap: Default::default(),
            gain_helper: Default::default(),
            peak_now: 0.0,
            peak_before: 0.0,
            peak_ticks: 0,
            ffb_log: None,
            ffb_log_status: FfbLogStatus::Off,
            direct: None,
            ramp_sent_at: None,
            delay: DelayWindow::default(),
            last_write: None,
            unsent_read: None,
            delay_report: InputDelay::default(),
            last_frame: InputFrame::default(),
            step_sum_s: 0.0,
            step_n: 0,
            step_worst_s: 0.0,
            opener: plug.opener(DeviceOpener::default()),
            plug,
            link: WheelLink::None,
            wheel_name: String::new(),
            ffb_target: None,
            direct_map: None,
            input_silent: false,
            retry_at: None,
            opening: None,
            relinking: None,
            wheel_failed: None,
        }
    }

    /// The wheel stopped answering (D-140): force off at once, the session
    /// paused so the car is not driven on stale or missing inputs, and the
    /// devices let go so they can be opened afresh.
    fn lose_wheel(&mut self, why: String) {
        self.silence_device();
        self.device = None;
        self.angle_valid = false;
        self.direct = None;
        self.paused = true;
        self.link = WheelLink::Lost;
        self.retry_at = None;
        self.last_error = Some(format!("wheel disconnected: {why}"));
    }

    /// Reconnects a lost wheel: every half second, the force-feedback
    /// device by identifier and then by name, and the input devices of the
    /// map. The pipeline's preset and the map's calibration were kept.
    fn service_link(&mut self) {
        // A device opened on its worker thread (D-206) goes in here.
        if let Some((id, window, rx)) = &self.opening {
            match rx.try_recv() {
                Ok(result) => {
                    let (id, window) = (id.clone(), *window);
                    self.opening = None;
                    self.install_device(id, window, result);
                }
                Err(TryRecvError::Empty) => {}
                Err(TryRecvError::Disconnected) => {
                    self.opening = None;
                    self.last_error = Some("opening the device failed".into());
                }
            }
        }
        if self.link != WheelLink::Lost {
            self.relinking = None;
            return;
        }
        if let Some(rx) = &self.relinking {
            match rx.try_recv() {
                Ok(found) => {
                    self.relinking = None;
                    if let Some((device, direct)) = found {
                        self.relinked(device, direct);
                    }
                }
                Err(TryRecvError::Empty) => {}
                Err(TryRecvError::Disconnected) => self.relinking = None,
            }
            return;
        }
        let now = Instant::now();
        if self.retry_at.is_some_and(|t| now < t) {
            return;
        }
        self.retry_at = Some(now + Duration::from_millis(500));
        let opener = self.opener.clone();
        let target = self.ffb_target.clone();
        let map = self.direct_map.clone();
        // A wheel opened with no window of the game's gets a hidden window
        // of its own, which lives only as long as the thread that made it:
        // that case is found here, as before.
        if target.as_ref().is_some_and(|t| t.1.is_none()) {
            if let Some((device, direct)) = find_again(&opener, target, map) {
                self.relinked(device, direct);
            }
            return;
        }
        let (tx, rx) = mpsc::channel();
        let spawned = std::thread::Builder::new()
            .name("qts-device-relink".into())
            .spawn(move || {
                let _ = tx.send(find_again(&opener, target, map));
            });
        if spawned.is_ok() {
            self.relinking = Some(rx);
        }
    }

    /// Puts a found-again wheel and directly read controls back.
    fn relinked(&mut self, device: Option<Box<dyn FfbDevice>>, direct: Option<Box<DirectInputs>>) {
        if let Some(d) = device {
            self.wheel_name = d.info().name.clone();
            self.device = Some(d);
        }
        if let Some(mut d) = direct {
            d.set_compare_steering(true);
            self.direct = Some(d);
        }
        self.link = WheelLink::Reconnected;
        self.last_error = None;
    }

    fn handle(&mut self, command: HostCommand) {
        match command {
            HostCommand::OpenDevice { id, window } => {
                self.close_device();
                self.opening = None;
                let open = self.opener.ffb.clone();
                // With the game's window, the device is opened on a worker
                // thread and put in by `service_link` (D-206); the same
                // DirectInput calls, off the physics thread. Without one,
                // here: the hidden window it makes must outlive the call.
                match window {
                    Some(_) => {
                        let (tx, rx) = mpsc::channel();
                        let worker_id = id.clone();
                        let spawned = std::thread::Builder::new()
                            .name("qts-device-open".into())
                            .spawn(move || {
                                let _ = tx.send(open(&worker_id, window));
                            });
                        match spawned {
                            Ok(_) => self.opening = Some((id, window, rx)),
                            Err(e) => self.last_error = Some(format!("opening the device: {e}")),
                        }
                    }
                    None => {
                        let result = open(&id, window);
                        self.install_device(id, window, result);
                    }
                }
            }
            HostCommand::CloseDevice => {
                self.close_device();
                self.opening = None;
                self.ffb_target = None;
                if self.direct_map.is_none() {
                    self.link = WheelLink::None;
                }
            }
            HostCommand::SimulateUnplug(on) => self.plug.set_unplugged(on),
            HostCommand::SetFfbConfig(config) => {
                let rate = f64::from(self.session.tick_rate_hz());
                self.device_divider = (rate / config.device_update_rate_hz).round().max(1.0) as u32;
                match self.pipeline.set_config(*config) {
                    Ok(()) => self.last_error = None,
                    Err(e) => self.last_error = Some(format!("force-feedback configuration: {e}")),
                }
            }
            HostCommand::SetFfbEnabled(enabled) => {
                self.ffb_enabled = enabled;
                if !enabled {
                    self.silence_device();
                }
            }
            HostCommand::SetDirectSteering(enabled) => self.direct_steering = enabled,
            HostCommand::SetMatchRotation(on) => self.match_rotation = on,
            HostCommand::SetDrill(drill) => {
                let rate = self.session.tick_rate_hz();
                self.drill = drill.map(|d| crate::drift_school::DrillJudge::new(d, rate));
            }
            HostCommand::SetAiDriver(config) => {
                self.ai = match config {
                    Some(c) => match crate::ai::AiDriver::new(self.session.track(), c) {
                        Ok(mut ai) => {
                            ai.sync(&self.session);
                            Some(ai)
                        }
                        Err(e) => {
                            self.last_error = Some(format!("AI driver: {e}"));
                            None
                        }
                    },
                    None => None,
                }
            }
            HostCommand::SetOpponent(opponent) => {
                self.opponent_prev = opponent.as_ref().map(|o| RenderPose::of(&o.session));
                self.opponent_cur = self.opponent_prev;
                self.opponent = opponent;
                // The judge scores whichever car chases (D-137, D-142).
                self.tandem = self.opponent.as_ref().and_then(|o| {
                    if o.lead {
                        Some(crate::tandem::TandemJudge::new(
                            &self.session,
                            self.drift.slot(),
                        ))
                    } else if o.chase {
                        Some(crate::tandem::TandemJudge::new(
                            &o.session,
                            self.drift.slot(),
                        ))
                    } else {
                        None
                    }
                });
                if self.tandem.is_none() {
                    lock(&self.drift.slot()).tandem = None;
                }
            }
            HostCommand::StartTelemetry {
                path,
                sample_rate_hz,
            } => {
                let rate = f64::from(self.session.tick_rate_hz());
                let decimation = (rate / sample_rate_hz.max(1.0)).round().max(1.0) as u32;
                let result = File::create(&path).and_then(|file| {
                    TelemetryWriter::new(
                        BufWriter::new(file),
                        &telemetry::generator(),
                        &telemetry::metadata(&self.session, rate / f64::from(decimation)),
                        &telemetry::channels(),
                        decimation,
                    )
                });
                match result {
                    Ok(writer) => {
                        self.telemetry = Some(writer);
                        self.last_error = None;
                    }
                    Err(e) => self.last_error = Some(format!("telemetry {}: {e}", path.display())),
                }
            }
            HostCommand::StopTelemetry => self.close_telemetry(),
            HostCommand::SetLapTelemetry(dir) => {
                if let Some(mut old) = self.laps.take() {
                    old.wait();
                }
                if let Some(dir) = dir {
                    match LapRecorder::new(&dir, &self.session) {
                        Ok(r) => self.laps = Some(r),
                        Err(e) => self.last_error = Some(format!("lap telemetry: {e}")),
                    }
                }
            }
            HostCommand::StartReplay { hash_interval } => {
                let header = self.session.replay_header(hash_interval);
                self.recorder = Some(ReplayRecorder::start(header, &self.session));
            }
            HostCommand::SaveReplay { path } => {
                if let Some(recorder) = &self.recorder {
                    let bytes = recorder.clone().finish().to_bytes();
                    match std::fs::write(&path, bytes) {
                        Ok(()) => self.last_error = None,
                        Err(e) => self.last_error = Some(format!("replay {}: {e}", path.display())),
                    }
                }
            }
            HostCommand::StopReplay { path } => {
                if let Some(recorder) = self.recorder.take() {
                    match std::fs::write(&path, recorder.finish().to_bytes()) {
                        Ok(()) => self.last_error = None,
                        Err(e) => self.last_error = Some(format!("replay {}: {e}", path.display())),
                    }
                }
            }
            HostCommand::SavePoint => self.save_point = Some(self.session.save_point()),
            HostCommand::RestorePoint => self.restore_point(),
            HostCommand::StartFfbLog { path } => {
                self.ffb_log = Some(FfbLogger::arm(path, &self.session));
            }
            HostCommand::SetDirectInputs(direct) => {
                let plug = self.plug.clone();
                self.direct_map = direct
                    .as_ref()
                    .filter(|d| d.has_devices())
                    .map(|d| d.map().clone());
                if self.direct_map.is_some() {
                    self.link = WheelLink::Connected;
                } else if self.ffb_target.is_none() {
                    self.link = WheelLink::None;
                }
                self.direct = direct.map(|mut d| {
                    d.wrap_devices(|dev| plug.input(dev));
                    d.set_compare_steering(true);
                    d
                });
            }
            HostCommand::StopFfbLog => {
                if let Some(log) = self.ffb_log.as_mut() {
                    log.stop(&self.session, self.pipeline.config());
                }
            }
            HostCommand::SetPaused(paused) => {
                // A lost wheel keeps the session paused until it is back.
                if !paused && self.link == WheelLink::Lost {
                    return;
                }
                if !paused && self.link == WheelLink::Reconnected {
                    self.link = WheelLink::Connected;
                }
                self.paused = paused;
                if paused {
                    self.silence_device();
                }
            }
        }
    }

    fn silence_device(&mut self) {
        if let Some(device) = self.device.as_mut() {
            let _ = device.stop();
        }
    }

    /// Takes a device that was opened, or the error opening it gave.
    fn install_device(&mut self, id: String, window: Option<isize>, result: OpenedFfb) {
        match result {
            Ok(device) => {
                self.wheel_name = device.info().name.clone();
                self.ffb_target = Some((id, window, self.wheel_name.clone()));
                self.device = Some(device);
                self.link = WheelLink::Connected;
                self.last_error = None;
            }
            Err(e) => self.last_error = Some(e.to_string()),
        }
    }

    fn close_device(&mut self) {
        self.silence_device();
        self.device = None;
        self.angle_valid = false;
    }

    fn close_telemetry(&mut self) {
        if let Some(writer) = self.telemetry.take() {
            if let Err(e) = writer.finish() {
                self.last_error = Some(format!("telemetry: {e}"));
            }
        }
    }

    /// The input frame for the next tick.
    fn next_frame(&mut self) -> InputFrame {
        let (target, sequence, sent_at) = {
            let slot = lock(&self.shared.input);
            (slot.frame, slot.sequence, slot.sent_at)
        };
        if sequence != self.seen_sequence {
            self.seen_sequence = sequence;
            self.ramp_sent_at = sent_at;
            let rate = f64::from(self.session.tick_rate_hz());
            let longest = (MAX_INPUT_RAMP_S * rate).max(1.0) as u32;
            self.ramp_from = self.interpolated();
            self.ramp_to = target;
            self.ramp_len = if self.options.interpolate_inputs {
                self.ticks_since_input.clamp(1, longest)
            } else {
                1
            };
            self.ramp_pos = 0;
            self.ticks_since_input = 0;
        }
        self.ticks_since_input = self.ticks_since_input.saturating_add(1);
        self.ramp_pos = self.ramp_pos.saturating_add(1);
        self.interpolated()
    }

    fn interpolated(&self) -> InputFrame {
        let (a, b, pos, len) = (&self.ramp_from, &self.ramp_to, self.ramp_pos, self.ramp_len);
        InputFrame {
            steer: ramp_axis(a.steer, b.steer, pos, len),
            throttle: ramp_axis(a.throttle, b.throttle, pos, len),
            brake: ramp_axis(a.brake, b.brake, pos, len),
            clutch: ramp_axis(a.clutch, b.clutch, pos, len),
            handbrake: ramp_axis(a.handbrake, b.handbrake, pos, len),
            // Buttons and gear selection are events, not levels.
            gear_request: b.gear_request,
            buttons: b.buttons,
        }
    }

    /// Reads the device every `device_divider` ticks and ramps the angle in
    /// between, so its derivative is not a train of spikes.
    fn device_angle(&mut self) -> Option<f64> {
        let rotation = self.pipeline.config().device_rotation_rad;
        if self.device_phase == 0 {
            if let Some(device) = self.device.as_mut() {
                match device.read_steering() {
                    Ok(Some(axis)) => {
                        // Devices report positive to the right; the sim's
                        // steering is positive to the left.
                        let angle = -f64::from(axis) * 0.5 * rotation;
                        self.angle_from = if self.angle_valid {
                            self.angle_to
                        } else {
                            angle
                        };
                        self.angle_to = angle;
                        self.angle_valid = true;
                    }
                    Ok(None) => self.angle_valid = false,
                    Err(e) => {
                        self.wheel_failed = Some(e.to_string());
                        self.angle_valid = false;
                    }
                }
            } else {
                self.angle_valid = false;
            }
        }
        if !self.angle_valid {
            return None;
        }
        let t = f64::from(self.device_phase + 1) / f64::from(self.device_divider);
        Some(self.angle_from + (self.angle_to - self.angle_from) * t)
    }

    fn tick(&mut self) {
        let began = Instant::now();
        self.tick_inner();
        let took = began.elapsed().as_secs_f64();
        self.step_sum_s += took;
        self.step_n += 1;
        self.step_worst_s = self.step_worst_s.max(took);
    }

    fn tick_inner(&mut self) {
        let mut frame = self.next_frame();
        let ramp_done = self.ramp_pos >= self.ramp_len;
        let read_at = Instant::now();
        self.unsent_read.get_or_insert(read_at);
        let mut direct_steer = None;
        if let Some(direct) = self.direct.as_mut() {
            let report = direct.apply(&mut frame);
            if !report.ok {
                // Not stepped on a frame with a device's controls missing.
                let why = direct.last_error().unwrap_or("read failed").to_string();
                self.lose_wheel(why);
                return;
            }
            direct_steer = report.steer;
            self.input_silent = report.silent;
        }
        let rotation = self.pipeline.config().device_rotation_rad;
        let lock = self.session.car().params().steering.max_wheel_angle_rad;
        if let Some(s) = direct_steer {
            if self.match_rotation {
                // One degree at the driver's wheel is one degree of the
                // car's steering wheel (D-083).
                let m = qts_ffb::matched_steer(f64::from(s), rotation, lock);
                frame.steer = (m * f64::from(AXIS_MAX)).round() as i16;
            }
        }
        // The physical wheel's angle, for the pipeline's effects and the
        // soft lock: from the force-feedback device if it reports one,
        // otherwise from the mapped steering axis.
        let angle = self
            .device_angle()
            .or_else(|| direct_steer.map(|s| f64::from(s) * 0.5 * rotation));
        // The computer at the wheel: its frame replaces everything the
        // player's devices made, gear lever included.
        if let Some(ai) = self.ai.as_mut() {
            use crate::drivers::Driver;
            // The computer at the player's wheel races the other car as
            // cleanly as the other car races it (D-146).
            ai.rival = self
                .opponent
                .as_ref()
                .map(|o| crate::ai::Rival::of(&o.session));
            frame = ai.frame(&self.session);
        }
        if self.direct_steering && self.ai.is_none() {
            if let Some(a) = angle {
                let lock_angle = self.session.car().params().steering.max_wheel_angle_rad;
                let steer = (a / lock_angle).clamp(-1.0, 1.0);
                frame.steer = (steer * f64::from(AXIS_MAX)).round() as i16;
            }
        }
        // Contact with the other car (D-144), from both states before
        // either steps.
        self.contact = match self.opponent.as_mut() {
            Some(o) => crate::contact::apply(&mut self.session, &mut o.session),
            None => None,
        };
        self.session.step(&frame);
        if let Some(d) = self.drill.as_mut() {
            d.observe(&crate::drift_school::DrillSample::of(&self.session));
        }
        // After a restore (D-202) no lap of the session is a record.
        let solo = self.ai.is_none() && self.opponent.is_none() && self.restores == 0;
        self.trials.observe(&self.session, frame, solo);
        self.last_frame = frame;
        let stepped = Instant::now();
        if self.direct.is_some() {
            let d = stepped.duration_since(read_at).as_secs_f64();
            self.delay.direct_sum += d;
            self.delay.direct_n += 1;
            self.delay.direct_max = self.delay.direct_max.max(d);
        }
        if ramp_done {
            if let Some(sent) = self.ramp_sent_at.take() {
                let d = stepped.duration_since(sent).as_secs_f64();
                self.delay.frame_sum += d;
                self.delay.frame_n += 1;
                self.delay.frame_max = self.delay.frame_max.max(d);
            }
        }

        let input = ffb_input(&self.session, angle);
        let sample = self.pipeline.step(&input);
        self.last_sample = sample;
        if let Some(d) = self.drill.as_mut() {
            d.observe_ffb(sample.clipped);
        }
        let rate = f64::from(self.session.tick_rate_hz());
        let clipping = if sample.clipped > CLIP_THRESHOLD {
            1.0
        } else {
            0.0
        };
        self.clip_fraction += (clipping - self.clip_fraction) / rate;
        self.ffb_ticks += 1;
        self.ffb_clipped_ticks += clipping as u64;
        self.ffb_abs_output_sum += sample.output.abs();
        {
            let t = self.session.timing();
            self.clip_lap
                .observe((t.runs, t.invalid_runs), t.running, sample.clipped);
            self.gain_helper
                .observe((t.runs, t.invalid_runs), t.running, sample.requested);
        }
        self.peak_now = self.peak_now.max(sample.requested.abs());
        self.peak_ticks += 1;
        if self.peak_ticks >= self.session.tick_rate_hz() {
            self.peak_before = self.peak_now;
            self.peak_now = 0.0;
            self.peak_ticks = 0;
        }
        if let Some(log) = self.ffb_log.as_mut() {
            log.observe(
                &self.session,
                &frame,
                &input,
                &sample,
                self.pipeline.config(),
            );
        }

        if self.device_phase == 0 && self.ffb_enabled {
            if let Some(device) = self.device.as_mut() {
                let command = sample.device_command(self.pipeline.config());
                if let Err(e) = device.set_torque(command) {
                    // A device that fails once is let go and reconnected
                    // (D-140) rather than retried a thousand times a second.
                    self.wheel_failed = Some(e.to_string());
                }
                // Measured, not used by the physics (D-155).
                let now = Instant::now();
                if let Some(last) = self.last_write.replace(now) {
                    let gap = now.duration_since(last).as_secs_f64();
                    self.delay.gap_max = self.delay.gap_max.max(gap);
                }
                if let Some(read) = self.unsent_read.take() {
                    let d = now.duration_since(read).as_secs_f64();
                    self.delay.io_sum += d;
                    self.delay.io_max = self.delay.io_max.max(d);
                }
                self.delay.writes += 1;
            }
        }
        if let Some(why) = self.wheel_failed.take() {
            self.lose_wheel(why);
        }
        self.device_phase = (self.device_phase + 1) % self.device_divider;

        if let Some(writer) = self.telemetry.as_mut() {
            telemetry::fill_row(&self.session, &frame, &sample, &mut self.row);
            if let Err(e) = writer.sample(&self.row) {
                self.last_error = Some(format!("telemetry: {e}"));
                self.telemetry = None;
            }
        }
        if let Some(laps) = self.laps.as_mut() {
            laps.observe(&self.session, &frame, &sample);
        }
        self.coach.observe(&self.session, &frame);
        self.drift.observe(&self.session);
        if let Some(recorder) = self.recorder.as_mut() {
            recorder.record(frame, &self.session);
        }
        self.previous = self.current;
        self.current = RenderPose::of(&self.session);
        if let Some(o) = self.opponent.as_mut() {
            use crate::drivers::Driver;
            if o.chase {
                o.driver.speed_scale = crate::tandem::chase_speed_scale(&o.session, &self.session);
            }
            o.driver.rival = Some(crate::ai::Rival::of(&self.session));
            let f = o.driver.frame(&o.session);
            o.session.step(&f);
            self.opponent_prev = self.opponent_cur;
            self.opponent_cur = Some(RenderPose::of(&o.session));
            if let Some(j) = self.tandem.as_mut() {
                if o.chase {
                    j.observe(&o.session, &self.session);
                } else {
                    j.observe(&self.session, &o.session);
                }
            }
            if let Some(r) = o.race.as_mut() {
                r.observe(&self.session, &o.session);
            }
        }
        // Restored sessions (D-202) leave the saved ghosts alone.
        if self.restores == 0 {
            self.zone_ghosts
                .observe(&self.session, &self.drift, &self.current);
        }
        let score = self.drift.just_counted();
        if self
            .ghost
            .observe_scored(&self.session, &self.current, score)
            && self.restores == 0
        {
            self.save_ghost();
        }
    }

    /// Mean and worst tick time of the window just ended, microseconds,
    /// and a fresh window.
    fn take_step_report(&mut self) -> (f64, f64) {
        let mean = if self.step_n > 0 {
            self.step_sum_s / f64::from(self.step_n)
        } else {
            0.0
        };
        let report = (mean * 1e6, self.step_worst_s * 1e6);
        self.step_sum_s = 0.0;
        self.step_n = 0;
        self.step_worst_s = 0.0;
        report
    }

    /// Puts the car back at the practice save point (D-202).
    fn restore_point(&mut self) {
        let Some(point) = self.save_point.as_ref() else {
            self.last_error = Some("no save point: press Save point first".into());
            return;
        };
        if self.opponent.is_some() || self.drill.is_some() {
            self.last_error = Some(
                "restore points are for practice alone, not with another car or a drill".into(),
            );
            return;
        }
        if let Err(e) = self.session.restore_point(point) {
            self.last_error = Some(format!("save point: {e}"));
            return;
        }
        self.restores += 1;
        self.last_error = None;
        // No blur from the old place to the new one.
        let pose = RenderPose::of(&self.session);
        self.previous = pose;
        self.current = pose;
        // The force filters start again from the restored car.
        self.pipeline.reset();
        // The replay goes on from here: a recording is exact from its first
        // snapshot, so it restarts from the restored state, and verifies.
        if let Some(old) = self.recorder.take() {
            let header = self.session.replay_header(old.header().hash_interval);
            self.recorder = Some(ReplayRecorder::start(header, &self.session));
        }
    }

    /// Writes the best lap to the ghost file, if one was asked for.
    fn save_ghost(&mut self) {
        let (Some(path), Some(lap)) = (self.options.ghost_path.as_ref(), self.ghost.best()) else {
            return;
        };
        if let Some(dir) = path.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        if let Err(e) = std::fs::write(path, lap.to_bytes()) {
            self.last_error = Some(format!("ghost {}: {e}", path.display()));
        }
    }

    fn run(mut self) -> Session {
        let rate = self.session.tick_rate_hz();
        let mut driver = FixedStepDriver::new(rate, self.options.max_catch_up_ticks);
        let mut last = Instant::now();
        let mut window_start = last;
        let mut window_ticks = 0u32;
        let mut worst_wake = 0u32;
        let mut measured_rate = 0.0;
        let mut reported_worst = 0u32;
        let mut step_report = (0.0, 0.0);
        while !self.shared.stop.load(Ordering::SeqCst) {
            let commands: Vec<HostCommand> = std::mem::take(&mut *lock(&self.shared.commands));
            for command in commands {
                self.handle(command);
            }
            let now = Instant::now();
            let elapsed = now.duration_since(last).as_secs_f64();
            last = now;
            let ticks = if self.paused {
                0
            } else {
                driver.advance(elapsed)
            };
            self.service_link();
            for _ in 0..ticks {
                if self.paused {
                    break;
                }
                self.tick();
            }
            window_ticks += ticks;
            worst_wake = worst_wake.max(ticks);
            let window = now.duration_since(window_start).as_secs_f64();
            if window >= 1.0 {
                let tick_ms = 1000.0 / f64::from(rate.max(1));
                let lag = self
                    .direct
                    .as_ref()
                    .and_then(|d| d.steering_lag_ticks())
                    .map(|(ticks, _)| f64::from(ticks) * tick_ms);
                self.delay_report = std::mem::take(&mut self.delay).report(lag, window);
                measured_rate = f64::from(window_ticks) / window;
                reported_worst = worst_wake;
                step_report = self.take_step_report();
                window_start = now;
                window_ticks = 0;
                worst_wake = 0;
            }
            {
                let mut p = lock(&self.shared.published);
                p.previous = self.previous;
                p.current = self.current;
                p.alpha = if self.paused { 1.0 } else { driver.alpha() };
                p.hud = HudState::of(&self.session);
                let f = &self.last_frame;
                p.hud.lever = self.last_frame.gear_request;
                p.hud.input = [
                    f.steer_f64(),
                    f.throttle_f64(),
                    f.brake_f64(),
                    f.clutch_f64(),
                    f.handbrake_f64(),
                ];
                p.cones_down.clear();
                p.cones_down
                    .extend_from_slice(&self.session.timing().cone_down);
                // In a judged zone with a best run, that run (D-162).
                p.ghost = self
                    .zone_ghosts
                    .pose_now(&self.session)
                    .or_else(|| self.ghost.pose_now(&self.session, p.alpha));
                p.opponent = match (self.opponent_prev, self.opponent_cur) {
                    (Some(a), Some(b)) => Some(RenderPose::lerp(&a, &b, p.alpha)),
                    _ => None,
                };
                p.race = self
                    .opponent
                    .as_ref()
                    .and_then(|o| o.race.as_ref())
                    .map(|r| r.state().clone());
                p.ghost_time_s = self.ghost.best().map_or(0.0, GhostLap::seconds);
                p.ghost_delta_s = self.ghost.delta_s();
                p.ghost_score = self.ghost.best().and_then(|b| b.drift_score);
                p.drill = self.drill.as_ref().map(|d| (d.drill(), d.state().clone()));
                if let Some(best) = self.ghost.best() {
                    if p.ghost_setup != best.setup {
                        p.ghost_setup.clone_from(&best.setup);
                    }
                }
            }
            {
                let mut s = lock(&self.shared.status);
                s.device = self.device.as_ref().map(|d| d.info().clone());
                s.wheel = self.link;
                s.wheel_name.clone_from(&self.wheel_name);
                s.last_error = self.last_error.clone();
                s.ffb_enabled = self.ffb_enabled;
                s.ffb = self.last_sample;
                s.clip_fraction = self.clip_fraction;
                s.clip_lap_percent = self.clip_lap.this_lap_percent();
                s.ffb_ticks = self.ffb_ticks;
                s.ffb_clipped_ticks = self.ffb_clipped_ticks;
                s.ffb_abs_output_sum = self.ffb_abs_output_sum;
                s.has_save_point = self.save_point.is_some();
                s.restores = self.restores;
                s.clip_last_lap_percent = self.clip_lap.last_lap_percent;
                let cfg = self.pipeline.config();
                s.suggested_gain = self.gain_helper.suggest(
                    cfg.gain,
                    cfg.soft_clip_knee,
                    GAIN_TARGET_CLIP_PERCENT,
                    f64::from(self.session.tick_rate_hz()),
                );
                s.suggested_gain_peak = self.gain_helper.suggest_peak(
                    cfg.gain,
                    PEAK_GAIN_TARGET,
                    f64::from(self.session.tick_rate_hz()),
                );
                s.peak_requested = self.peak_now.max(self.peak_before);
                if let Some(log) = self.ffb_log.as_mut() {
                    self.ffb_log_status = log.status();
                    if log.is_done() {
                        self.ffb_log = None;
                    }
                }
                s.ffb_log = self.ffb_log_status.clone();
                s.measured_tick_rate_hz = measured_rate;
                s.tick_rate_hz = rate;
                (s.step_mean_us, s.step_worst_us) = step_report;
                s.worst_wake_ticks = reported_worst;
                s.dropped_time_s = driver.dropped_time();
                s.input_silent = self.input_silent;
                s.telemetry_rows = self.telemetry.as_ref().map(|t| t.rows());
                s.lap_files = self.laps.as_ref().map(|l| l.laps_written());
                if let Some(last) = self.laps.as_mut().and_then(|l| l.poll()) {
                    s.lap_file_last = match last {
                        Ok(p) => p.display().to_string(),
                        Err(e) => format!("failed: {e}"),
                    };
                }
                s.replay_frames = self.recorder.as_ref().map(|r| r.len());
                s.paused = self.paused;
                s.direct_inputs = self.direct.is_some();
                s.input_delay = self.delay_report;
                if let Some(e) = self.direct.as_ref().and_then(|d| d.last_error()) {
                    s.last_error = Some(format!("input: {e}"));
                }
                s.device_angle_rad = if self.angle_valid {
                    Some(self.angle_to)
                } else {
                    None
                };
            }
            std::thread::sleep(IDLE_SLEEP);
        }
        // Commands sent just before stopping, such as writing a replay, are
        // still carried out.
        let commands: Vec<HostCommand> = std::mem::take(&mut *lock(&self.shared.commands));
        for command in commands {
            self.handle(command);
        }
        self.close_device();
        self.close_telemetry();
        if let Some(mut laps) = self.laps.take() {
            laps.wait();
        }
        self.session
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pose_blend_takes_the_short_way_round() {
        let mut a = RenderPose::default();
        let mut b = RenderPose::default();
        a.pos = [0.0, 0.0, 0.0];
        b.pos = [2.0, 4.0, 6.0];
        // The same orientation written with opposite signs must not blend
        // through zero.
        a.rot = [0.6, 0.0, 0.0, 0.8];
        b.rot = [-0.6, 0.0, 0.0, -0.8];
        a.wheels[0].spin_angle = 3.0;
        b.wheels[0].spin_angle = -3.0; // wrapped past π
        let mid = RenderPose::lerp(&a, &b, 0.5);
        assert_eq!(mid.pos, [1.0, 2.0, 3.0]);
        let norm: f64 = mid.rot.iter().map(|r| r * r).sum::<f64>().sqrt();
        assert!((norm - 1.0).abs() < 1e-12);
        assert!((mid.rot[0].abs() - 0.6).abs() < 1e-12);
        let expected = 3.0 + 0.5 * (2.0 * std::f64::consts::PI - 6.0);
        assert!((mid.wheels[0].spin_angle - expected).abs() < 1e-12);
        assert_eq!(RenderPose::lerp(&a, &b, 0.0).pos, a.pos);
        assert_eq!(RenderPose::lerp(&a, &b, 7.0).pos, b.pos);
    }

    #[test]
    fn axis_ramp_is_linear_and_ends_on_target() {
        assert_eq!(ramp_axis(0, 1000, 0, 10), 0);
        assert_eq!(ramp_axis(0, 1000, 5, 10), 500);
        assert_eq!(ramp_axis(0, 1000, 10, 10), 1000);
        assert_eq!(ramp_axis(0, 1000, 99, 10), 1000);
        assert_eq!(ramp_axis(-200, 200, 1, 4), -100);
    }
}
