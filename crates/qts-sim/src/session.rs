// SPDX-License-Identifier: Apache-2.0
//! A session: one car on one track, stepped deterministically.

use crate::data::{DataError, DataRoot};
use crate::setup::Setup;
use crate::track::{GateKind, Track, CONE_RADIUS_M, MIN_RUN_FRACTION, WALL_RADIUS_M};
use qts_core::constants::{build_id, DEFAULT_TICK_RATE_HZ};
use qts_core::input::{buttons, InputFrame, GEAR_NO_REQUEST};
use qts_core::math::{fm, Vec3};
use qts_core::provenance::Provenance;
use qts_core::replay::ReplayHeader;
use qts_core::snapshot::{
    fnv1a64, restore_bytes, snapshot_bytes, Snapshot, SnapshotError, StateReader, StateWriter,
};
use qts_core::step::Simulation;
use qts_tire::{SurfaceParams, TireParams};
use qts_vehicle::{Assists, Car, CarParams, DriverControls, Environment};

/// Settings chosen when a session is created.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SessionConfig {
    /// Physics rate, ticks per second.
    pub tick_rate_hz: u32,
    /// Driver assists.
    pub assists: Assists,
    /// Starting tire temperature, °C. `None` starts the tires at the
    /// track's road temperature.
    pub tire_start_temp_c: Option<f64>,
}

impl Default for SessionConfig {
    fn default() -> Self {
        Self {
            tick_rate_hz: DEFAULT_TICK_RATE_HZ,
            assists: Assists {
                auto_clutch: true,
                auto_shift: false,
                traction_control: true,
                engine_damage: false,
            },
            tire_start_temp_c: None,
        }
    }
}

/// Everything a session is built from, already loaded and validated.
#[derive(Clone, Debug)]
pub struct SessionAssets {
    /// Car parameters.
    pub car: CarParams,
    /// Front tire parameters.
    pub tire_front: TireParams,
    /// Rear tire parameters.
    pub tire_rear: TireParams,
    /// The track.
    pub track: Track,
    /// Hash over every data file that was loaded.
    pub content_hash: u64,
    /// Provenance of every physical parameter that was loaded.
    pub provenance: Vec<Provenance>,
    /// The setup applied to the car and tires (empty: as in the files).
    pub setup: Setup,
    /// The car's safe drift baseline (D-127), if the data has one. Not
    /// part of the content hash: nothing simulated reads it.
    pub drift_baseline: Option<Setup>,
}

impl SessionAssets {
    /// Loads a car, its tires, all surfaces and a track from `root`.
    pub fn load(root: &DataRoot, car_id: &str, track_id: &str) -> Result<Self, DataError> {
        let car = root.load_car(car_id)?;
        let tire_front = root.load_tire(&car.value.tire_front)?;
        let tire_rear = root.load_tire(&car.value.tire_rear)?;
        let surfaces = root.load_all_surfaces()?;
        let (track_def, track_hash) = root.load_track(track_id)?;

        let mut hashes = vec![
            car.content_hash,
            tire_front.content_hash,
            tire_rear.content_hash,
        ];
        let mut provenance = Vec::new();
        let prefix = |list: &[Provenance], label: &str, out: &mut Vec<Provenance>| {
            for p in list {
                out.push(Provenance {
                    path: format!("{label}:{}", p.path),
                    source: p.source.clone(),
                    confidence: p.confidence,
                });
            }
        };
        prefix(&car.provenance, &format!("car/{car_id}"), &mut provenance);
        prefix(
            &tire_front.provenance,
            &format!("tire/{}", tire_front.value.id),
            &mut provenance,
        );
        if tire_rear.value.id != tire_front.value.id {
            prefix(
                &tire_rear.provenance,
                &format!("tire/{}", tire_rear.value.id),
                &mut provenance,
            );
        }
        let mut surface_params: Vec<SurfaceParams> = Vec::new();
        for s in surfaces {
            hashes.push(s.content_hash);
            prefix(
                &s.provenance,
                &format!("surface/{}", s.value.id),
                &mut provenance,
            );
            surface_params.push(s.value);
        }
        hashes.push(track_hash);
        let track =
            Track::new(track_def, surface_params).map_err(|message| DataError::Invalid {
                path: root.path().join("tracks").join(format!("{track_id}.toml")),
                message,
            })?;
        let mut bytes = Vec::with_capacity(hashes.len() * 8);
        for h in hashes {
            bytes.extend_from_slice(&h.to_le_bytes());
        }
        Ok(Self {
            car: car.value,
            tire_front: tire_front.value,
            tire_rear: tire_rear.value,
            track,
            content_hash: fnv1a64(&bytes),
            provenance,
            setup: Setup::default(),
            drift_baseline: crate::setup::safe_drift_baseline(root.path(), car_id).map_err(
                |message| DataError::Invalid {
                    path: root
                        .path()
                        .join(crate::setup::SAFE_DRIFT_DIR)
                        .join(format!("{car_id}.txt")),
                    message,
                },
            )?,
        })
    }
}

/// Lap and run timing, in ticks.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Timing {
    /// True between a start and the matching finish.
    pub running: bool,
    /// Tick at which the current run started.
    pub start_tick: u64,
    /// Duration of the last completed run, ticks. Zero if none.
    pub last_ticks: u64,
    /// Shortest completed run, ticks. Zero if none.
    pub best_ticks: u64,
    /// Completed runs.
    pub runs: u32,
    /// Runs that reached the finish without taking the course: a
    /// checkpoint missed, too short, or impossibly fast. They set no time.
    pub invalid_runs: u32,
    /// Checkpoints crossed so far in the current run, in order.
    pub checkpoints_passed: u32,
    /// Ticks in a row with all four wheels outside the track limits.
    pub off_limits_ticks: u32,
    /// True once the current run has broken the track limits; it will not
    /// count.
    pub limits_broken: bool,
    /// Times the track limits were broken in this session.
    pub limit_breaches: u32,
    /// Distance covered in the current run, micrometres. Kept as an
    /// integer so the timing state stays exactly comparable.
    pub run_distance_um: u64,
    /// Cones knocked down in the current run.
    pub cones_hit: u32,
    /// Cones knocked down in the last completed run.
    pub last_cones_hit: u32,
    /// One entry per cone: true once knocked down.
    pub cone_down: Vec<bool>,
}

impl Timing {
    fn new(cones: usize) -> Self {
        Self {
            cone_down: vec![false; cones],
            ..Self::default()
        }
    }

    fn stand_cones_up(&mut self) {
        self.cone_down.iter_mut().for_each(|c| *c = false);
        self.cones_hit = 0;
    }
}

/// Brake bias change per cockpit button press: half a percent of the
/// brake torque moved between the axles (D-151). Unverified: a typical
/// step of a race car's bias adjuster, no source.
pub const BIAS_STEP: f64 = 0.005;

/// One car on one track.
#[derive(Debug)]
pub struct Session {
    setup: Setup,
    config: SessionConfig,
    car: Car,
    track: Track,
    env: Environment,
    dt: f64,
    tick: u64,
    prev_buttons: u16,
    /// Brake bias steps from the cockpit (D-151): each moves the front
    /// share of the brake torque by [`BIAS_STEP`]. State: in the snapshot.
    bias_steps: i32,
    timing: Timing,
    content_hash: u64,
    half_length: f64,
    half_width: f64,
    box_center_x: f64,
    /// Total mass and yaw inertia, for contacts with trees and barriers.
    mass: f64,
    /// Report of the last hit on a tree or barrier, for sound and force
    /// feedback. Not part of the simulated state: nothing in the physics
    /// reads it.
    impact_count: u32,
    impact_impulse_ns: f64,
    impact_kick_nm: f64,
    yaw_inertia: f64,
    /// Where the setup gives rear grip away against the car's safe drift
    /// baseline, in words (D-127).
    setup_notes: Vec<String>,
    /// The controls the last tick ran with, for the drift coach (D-127).
    /// Not simulated state: it is the input, already in every replay.
    controls: DriverControls,
    /// A push from another car for the next step, and the one the last
    /// step ran with (D-144). Inputs, not state: replays store them.
    push: Option<[f64; 6]>,
    last_push: Option<[f64; 6]>,
    /// Light mechanical damage (D-185): on, the hits that bent a corner,
    /// and toe and camber added per corner (FL, FR, RL, RR), rad, with the
    /// setup's signs. State: in the snapshot when on or bent.
    alignment_on: bool,
    alignment_hits: u32,
    alignment: [[f64; 2]; 4],
    /// How track limits judge a wheel off (D-204). Configuration, not
    /// state: replays carry it in their header.
    limits_rule: LimitsRule,
}

/// How track limits judge a wheel off (D-204).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum LimitsRule {
    /// Off once the wheel centre is beyond the limits: every session
    /// before D-204, and replays and records made then.
    WheelCentre,
    /// Off only once the whole contact patch is beyond them: on while
    /// either edge of the tread, across the wheel, is still on the road or
    /// a kerb. New sessions.
    #[default]
    TyreEdge,
}

impl LimitsRule {
    /// The value stored in replay and record headers.
    pub fn code(self) -> u8 {
        match self {
            Self::WheelCentre => 0,
            Self::TyreEdge => 1,
        }
    }

    /// From a header's value; anything unknown is the old rule.
    pub fn from_code(code: u8) -> Self {
        if code == 1 {
            Self::TyreEdge
        } else {
            Self::WheelCentre
        }
    }
}

/// Highest average speed a timed run may have and still count, m/s. Well
/// above anything the cars can do; it catches a run that skipped the course.
pub const MAX_PLAUSIBLE_SPEED: f64 = 100.0;
/// Share of the closing speed returned when the body hits a tree or barrier.
const OBSTACLE_RESTITUTION: f64 = 0.15;
/// Friction of the body sliding along a tree or barrier.
const OBSTACLE_FRICTION: f64 = 0.4;
/// Closing speed above which a contact is reported as a hit, m/s.
const IMPACT_REPORT_SPEED: f64 = 0.5;
/// Largest steering kick a hit adds, N·m at the column.
const IMPACT_KICK_NM: f64 = 12.0;
/// Impulse at which the kick is at its largest, N·s.
const IMPACT_KICK_FULL_NS: f64 = 6000.0;
/// Time constant with which the kick dies away, s.
const IMPACT_KICK_DECAY_S: f64 = 0.07;
/// Alignment damage (D-185). Every figure is a guess: no measurement of
/// these cars exists. Closing speed below which a hit costs nothing, m/s:
/// 2.7 m/s is the 6 mph of the IIHS bumper tests, which road cars mostly
/// pass without suspension damage.
const DAMAGE_FREE_SPEED: f64 = 2.7;
/// Only a hit this close to a wheel centre reaches the suspension, m. The
/// body touches barriers only at its four corners, 0.9 to 1 m from the
/// nearest wheel on these cars, so a corner hit stands for one on the
/// wheel arch behind it; a door or mid-bumper hit, further away, bends
/// bodywork, which is not modelled.
const DAMAGE_REACH_M: f64 = 1.1;
/// Toe and camber knocked out per m/s of closing speed above the free
/// speed, rad: about 0.25 and 0.35 degrees, so a 20 km/h side hit moves
/// toe by about 0.7 degrees and camber by about 1 degree, the range a
/// bent tie rod or strut shows on an alignment rig.
const DAMAGE_TOE_PER_M_S: f64 = 0.0044;
const DAMAGE_CAMBER_PER_M_S: f64 = 0.0061;
/// The most a corner can be knocked out, rad (about 2 and 3 degrees):
/// beyond that the part breaks, which is not modelled.
const DAMAGE_TOE_MAX: f64 = 0.035;
const DAMAGE_CAMBER_MAX: f64 = 0.052;
/// Marks the alignment record at the end of a snapshot.
const ALIGNMENT_MARK: u32 = 0xA11C_0D01;
/// How long all four wheels may be off the track before the lap is
/// broken, s. Long enough to ignore a single-tick graze from contact
/// geometry, far shorter than any real excursion.
pub const LIMITS_GRACE_S: f64 = 0.02;
/// Overlap left in place after a contact, m, so a car resting against a
/// barrier does not jitter.
const OBSTACLE_SLOP_M: f64 = 0.002;

impl Session {
    /// Builds a session with the car at the track's spawn point.
    pub fn new(assets: SessionAssets, config: SessionConfig) -> Result<Self, String> {
        if config.tick_rate_hz < 100 || config.tick_rate_hz > 10_000 {
            return Err(format!(
                "tick rate {} Hz is outside the supported range 100 to 10000",
                config.tick_rate_hz
            ));
        }
        let def = assets.track.def();
        let env = Environment {
            gravity: qts_core::constants::GRAVITY_M_S2,
            air_temp_c: def.air_temp_c,
            road_temp_c: def.road_temp_c,
        };
        let tire_temp = config.tire_start_temp_c.unwrap_or(def.road_temp_c);
        let body = &assets.car.body;
        let half_length = 0.5 * body.length_m;
        let half_width = 0.5 * body.width_m;
        let box_center_x = body.box_center_x();
        let susp = &assets.car.suspension;
        let mass =
            body.sprung_mass_kg + 2.0 * (susp.front.unsprung_mass_kg + susp.rear.unsprung_mass_kg);
        let yaw_inertia = body.inertia_yaw_kg_m2 * mass / body.sprung_mass_kg;
        let setup_notes = assets.drift_baseline.as_ref().map_or(Vec::new(), |base| {
            let items =
                crate::setup::setup_items(&assets.car, &assets.tire_front, &assets.tire_rear);
            crate::setup::rear_grip_notes(&items, &assets.setup, base, &assets.tire_rear)
        });
        let mut car = Car::new(
            assets.car,
            assets.tire_front,
            assets.tire_rear,
            env.gravity,
            tire_temp,
        )?;
        let (x, y, heading) = assets.track.spawn();
        car.place(x, y, heading, assets.track.ground_height(x, y));
        let timing = Timing::new(assets.track.cones().len());
        Ok(Self {
            setup: assets.setup,
            config,
            car,
            track: assets.track,
            env,
            dt: 1.0 / f64::from(config.tick_rate_hz),
            tick: 0,
            prev_buttons: 0,
            bias_steps: 0,
            timing,
            content_hash: assets.content_hash,
            half_length,
            half_width,
            box_center_x,
            mass,
            impact_count: 0,
            impact_impulse_ns: 0.0,
            impact_kick_nm: 0.0,
            yaw_inertia,
            setup_notes,
            controls: DriverControls::default(),
            push: None,
            last_push: None,
            alignment_on: false,
            alignment_hits: 0,
            alignment: [[0.0; 2]; 4],
            limits_rule: LimitsRule::default(),
        })
    }

    /// Rebuilds the session a replay was recorded in: same car, track,
    /// rate and setup. Refuses if the data files have changed since.
    pub fn for_replay(root: &DataRoot, header: &ReplayHeader) -> Result<Self, String> {
        let config = SessionConfig {
            tick_rate_hz: header.tick_rate_hz,
            ..SessionConfig::default()
        };
        let setup = Setup::from_text(&header.setup)?;
        let assets = SessionAssets::load(root, &header.car_id, &header.track_id)
            .map_err(|e| e.to_string())?
            .with_setup(&setup)?;
        let mut session = Self::new(assets, config)?;
        // A recording judges limits as it was recorded (D-204).
        session.limits_rule = LimitsRule::from_code(header.limits_rule);
        if session.content_hash() != header.content_hash {
            return Err(format!(
                "the car or track files have changed since this was recorded (content hash {:016x}, recording has {:016x})",
                session.content_hash(),
                header.content_hash
            ));
        }
        Ok(session)
    }

    /// The setup the car was built with.
    pub fn setup(&self) -> &Setup {
        &self.setup
    }

    /// Loads the named car and track from `root` and builds a session.
    pub fn from_data(
        root: &DataRoot,
        car_id: &str,
        track_id: &str,
        config: SessionConfig,
    ) -> Result<Self, String> {
        let assets = SessionAssets::load(root, car_id, track_id).map_err(|e| e.to_string())?;
        Self::new(assets, config)
    }

    /// The car.
    pub fn car(&self) -> &Car {
        &self.car
    }

    /// Mutable access to the car, for scripted manoeuvres that set up an
    /// initial condition. Not for use while a replay is being recorded.
    pub fn car_mut(&mut self) -> &mut Car {
        &mut self.car
    }

    /// The track.
    pub fn track(&self) -> &Track {
        &self.track
    }

    /// Hits on trees and barriers so far, and the impulse of the last one
    /// in N·s. For sound; not simulated state.
    pub fn impact(&self) -> (u32, f64) {
        (self.impact_count, self.impact_impulse_ns)
    }

    /// Steering-column torque added by recent hits, N·m: a short kick that
    /// dies away. For force feedback; not simulated state.
    pub fn impact_kick_nm(&self) -> f64 {
        self.impact_kick_nm
    }

    /// Where the setup gives rear grip away against the car's safe drift
    /// baseline, in words; empty when it does not, or there is none.
    pub fn setup_notes(&self) -> &[String] {
        &self.setup_notes
    }

    /// Front share of the brake torque the setup gives, and the range the
    /// cockpit adjustment may move it in: the garage's own range (D-151).
    fn brake_bias_range(&self) -> (f64, f64, f64) {
        let b = &self.car.params().brakes;
        let base = b.max_torque_front_nm / (b.max_torque_front_nm + b.max_torque_rear_nm).max(1e-9);
        (base, 0.5_f64.min(base), (base + 0.05).max(0.85))
    }

    /// Moves the brake bias by `steps` of [`BIAS_STEP`], within the garage's
    /// range, and hands the car its new split (D-151).
    fn step_brake_bias(&mut self, steps: i32) {
        let (base, lo, hi) = self.brake_bias_range();
        let next = self.bias_steps + steps;
        let share = base + BIAS_STEP * f64::from(next);
        if share >= lo - 1e-9 && share <= hi + 1e-9 {
            self.bias_steps = next;
        }
        self.apply_brake_bias();
    }

    fn apply_brake_bias(&mut self) {
        let (base, _, _) = self.brake_bias_range();
        self.car.set_brake_front_share(if self.bias_steps == 0 {
            None
        } else {
            Some(base + BIAS_STEP * f64::from(self.bias_steps))
        });
    }

    /// Brake bias in use, percent of the brake torque at the front.
    pub fn brake_bias_front_pct(&self) -> f64 {
        100.0 * self.car.brake_front_share()
    }

    /// The controls the last tick ran with, decoded from its input frame.
    pub fn controls(&self) -> &DriverControls {
        &self.controls
    }

    /// Timing state.
    pub fn timing(&self) -> &Timing {
        &self.timing
    }

    /// A practice save point (D-202): the whole session state, car, tyre
    /// temperatures and wear, engine, timing and cones included.
    pub fn save_point(&self) -> Vec<u8> {
        snapshot_bytes(self)
    }

    /// Puts the car and everything about it back as it was at a save
    /// point (D-202). What is not put back: the clock runs on (the tick
    /// stays monotonic and the run in progress keeps the time it had at
    /// the point), and the session's tallies (runs, invalid runs, last and
    /// best time, breaches) stay as they are now. A run in progress is
    /// marked as not counting, as if the limits were broken without a
    /// breach. A bad point leaves the session unchanged.
    pub fn restore_point(&mut self, bytes: &[u8]) -> Result<(), SnapshotError> {
        let now = snapshot_bytes(self);
        let tick = self.tick;
        let t = &self.timing;
        let tallies = (
            t.runs,
            t.invalid_runs,
            t.last_ticks,
            t.best_ticks,
            t.last_cones_hit,
            t.limit_breaches,
        );
        if let Err(e) = restore_bytes(self, bytes) {
            restore_bytes(self, &now).expect("the session's own state loads");
            return Err(e);
        }
        if self.tick > tick {
            restore_bytes(self, &now).expect("the session's own state loads");
            return Err(SnapshotError::Invalid(
                "save point from later in the session",
            ));
        }
        let shift = tick - self.tick;
        self.tick = tick;
        let t = &mut self.timing;
        t.start_tick += shift;
        (
            t.runs,
            t.invalid_runs,
            t.last_ticks,
            t.best_ticks,
            t.last_cones_hit,
            t.limit_breaches,
        ) = tallies;
        if t.running {
            t.limits_broken = true;
        }
        Ok(())
    }

    /// Session settings.
    pub fn config(&self) -> &SessionConfig {
        &self.config
    }

    /// Air and road temperatures and gravity.
    pub fn environment(&self) -> &Environment {
        &self.env
    }

    /// Hash of the data files this session was built from.
    pub fn content_hash(&self) -> u64 {
        self.content_hash
    }

    /// Seconds elapsed in the current timed run, or zero if none is active.
    pub fn run_time(&self) -> f64 {
        if self.timing.running {
            (self.tick - self.timing.start_tick) as f64 * self.dt
        } else {
            0.0
        }
    }

    /// Converts a tick count to seconds at this session's rate.
    pub fn ticks_to_seconds(&self, ticks: u64) -> f64 {
        ticks as f64 * self.dt
    }

    /// A replay header describing this session.
    pub fn replay_header(&self, hash_interval: u32) -> ReplayHeader {
        ReplayHeader {
            tick_rate_hz: self.config.tick_rate_hz,
            car_id: self.car.params().id.clone(),
            track_id: self.track.def().id.clone(),
            content_hash: self.content_hash,
            build_id: build_id(),
            hash_interval,
            start_tick: self.tick,
            setup: self.setup.to_text(),
            limits_rule: self.limits_rule.code(),
        }
    }

    /// How track limits judge a wheel off (D-204).
    pub fn limits_rule(&self) -> LimitsRule {
        self.limits_rule
    }

    /// Judges track limits the old way or the new (D-204). For replays and
    /// comparisons; new sessions use the tyre edge.
    pub fn set_limits_rule(&mut self, rule: LimitsRule) {
        self.limits_rule = rule;
    }

    /// Puts the car back at the spawn point and clears the current run.
    fn reset_to_spawn(&mut self) {
        let (x, y, heading) = self.track.spawn();
        self.car
            .place(x, y, heading, self.track.ground_height(x, y));
        self.timing.running = false;
        self.timing.stand_cones_up();
    }

    /// Whether the run in progress may set a time if it finishes now: every
    /// checkpoint passed, most of the course covered and a plausible time.
    fn run_counts(&self) -> bool {
        let t = &self.timing;
        let length = self.track.timed_length_m();
        let covered = t.run_distance_um as f64 * 1.0e-6;
        let seconds = self.ticks_to_seconds(self.tick - t.start_tick);
        t.checkpoints_passed as usize == self.track.checkpoints().len()
            && !t.limits_broken
            && covered >= MIN_RUN_FRACTION * length
            && seconds * MAX_PLAUSIBLE_SPEED >= length
    }

    /// Track limits: a run is broken once all four wheels have been off the
    /// road and kerbs for [`LIMITS_GRACE_S`].
    fn update_limits(&mut self) {
        if !self.timing.running || !self.track.has_limits() {
            self.timing.off_limits_ticks = 0;
            return;
        }
        let state = &self.car.state;
        let rule = self.limits_rule;
        let all_off = self.car.output().wheels.iter().enumerate().all(|(i, w)| {
            let [x, y, z] = w.center_body;
            let c = state.pos + state.rot.rotate(Vec3::new(x, y, z));
            match rule {
                LimitsRule::WheelCentre => !self.track.within_limits(c.x, c.y),
                LimitsRule::TyreEdge => {
                    // Both edges of the tread, across the steered wheel.
                    let half = 0.5 * self.car.tire_params(i / 2).geometry.width_m;
                    let (s, k) = (fm::sin(w.steer_angle), fm::cos(w.steer_angle));
                    let a = state.rot.rotate(Vec3::new(-s * half, k * half, 0.0));
                    !self.track.within_limits(c.x + a.x, c.y + a.y)
                        && !self.track.within_limits(c.x - a.x, c.y - a.y)
                }
            }
        });
        if !all_off {
            self.timing.off_limits_ticks = 0;
            return;
        }
        self.timing.off_limits_ticks = self.timing.off_limits_ticks.saturating_add(1);
        let grace = (LIMITS_GRACE_S * f64::from(self.config.tick_rate_hz)).ceil() as u32;
        if self.timing.off_limits_ticks >= grace.max(1) && !self.timing.limits_broken {
            self.timing.limits_broken = true;
            self.timing.limit_breaches += 1;
        }
    }

    fn update_timing(&mut self, before: [f64; 2], after: [f64; 2]) {
        if self.timing.running {
            let moved = fm::hypot(after[0] - before[0], after[1] - before[1]);
            self.timing.run_distance_um += (moved * 1.0e6) as u64;
        }
        // Checkpoints count only forward and in order.
        if self.timing.running {
            let next = self.timing.checkpoints_passed as usize;
            if let Some(c) = self.track.checkpoints().get(next) {
                if c.crossed_forward(before, after) {
                    self.timing.checkpoints_passed += 1;
                }
            }
        }
        for gate in self.track.gates() {
            // Gates work only in the direction of travel, so reversing over
            // a line neither starts nor ends a run.
            if !gate.crossed_forward(before, after) {
                continue;
            }
            let finishing = matches!(gate.kind, GateKind::Finish | GateKind::StartFinish);
            let starting = matches!(gate.kind, GateKind::Start | GateKind::StartFinish);
            if finishing && self.timing.running && !self.run_counts() {
                self.timing.invalid_runs += 1;
                self.timing.running = false;
            } else if finishing && self.timing.running {
                let ticks = self.tick - self.timing.start_tick;
                self.timing.last_ticks = ticks;
                self.timing.last_cones_hit = self.timing.cones_hit;
                if self.timing.best_ticks == 0 || ticks < self.timing.best_ticks {
                    self.timing.best_ticks = ticks;
                }
                self.timing.runs += 1;
                self.timing.running = false;
            }
            if starting {
                self.timing.running = true;
                self.timing.start_tick = self.tick;
                self.timing.run_distance_um = 0;
                self.timing.checkpoints_passed = 0;
                self.timing.limits_broken = false;
                self.timing.off_limits_ticks = 0;
                self.timing.stand_cones_up();
            }
        }
    }

    /// Stops the body outline passing through trees and barriers. The body
    /// is treated as a rectangle seen from above and each contact as a
    /// rigid impact in the ground plane: an impulse that removes the
    /// closing speed, with a little bounce and sliding friction, and a
    /// shift that removes the overlap. Height is ignored.
    fn resolve_obstacles(&mut self) {
        if self.track.trees().is_empty() && self.track.walls().is_empty() {
            return;
        }
        let reach = self.half_length + self.half_width;
        // Where the body was at the start of the pass, for cheap rejection;
        // a contact moves it by far less than the margin.
        let (cx, cy) = self.box_center();
        let near = reach + 1.0;
        for i in 0..self.track.trees().len() {
            let tree = self.track.trees()[i];
            if (tree.pos[0] - cx).abs() > near || (tree.pos[1] - cy).abs() > near {
                continue;
            }
            self.contact_circle(tree.pos, tree.trunk_radius, reach);
        }
        for i in 0..self.track.walls().len() {
            let wall = self.track.walls()[i];
            // Cheap rejection against the bounding box of the piece.
            let pad = near;
            if cx < wall.a[0].min(wall.b[0]) - pad
                || cx > wall.a[0].max(wall.b[0]) + pad
                || cy < wall.a[1].min(wall.b[1]) - pad
                || cy > wall.a[1].max(wall.b[1]) + pad
            {
                continue;
            }
            // The ends of the piece against the body, then the corners of
            // the body against the piece.
            self.contact_circle(wall.a, WALL_RADIUS_M, reach);
            self.contact_circle(wall.b, WALL_RADIUS_M, reach);
            for (sx, sy) in [(1.0, 1.0), (1.0, -1.0), (-1.0, 1.0), (-1.0, -1.0)] {
                let (cx, cy) = self.box_center();
                let yaw = self.car.state.rot.yaw();
                let (sin, cos) = (fm::sin(yaw), fm::cos(yaw));
                let (lx, ly) = (sx * self.half_length, sy * self.half_width);
                let corner = [cx + cos * lx - sin * ly, cy + sin * lx + cos * ly];
                let (dx, dy) = (wall.b[0] - wall.a[0], wall.b[1] - wall.a[1]);
                let len2 = dx * dx + dy * dy;
                let t = if len2 > 0.0 {
                    (((corner[0] - wall.a[0]) * dx + (corner[1] - wall.a[1]) * dy) / len2)
                        .clamp(0.0, 1.0)
                } else {
                    0.0
                };
                let nearest = [wall.a[0] + dx * t, wall.a[1] + dy * t];
                let (ox, oy) = (nearest[0] - corner[0], nearest[1] - corner[1]);
                let dist = fm::hypot(ox, oy);
                if dist < WALL_RADIUS_M && dist > 1e-9 {
                    self.apply_contact(corner, [ox / dist, oy / dist], WALL_RADIUS_M - dist);
                }
            }
        }
    }

    /// Light mechanical damage on drift tracks (D-185): a hard hit on a
    /// tree or barrier near a wheel bends that corner's toe and camber.
    /// Off by default here; the game sets it from its settings.
    pub fn set_alignment_damage(&mut self, on: bool) {
        self.alignment_on = on;
    }

    /// Whether alignment damage is on.
    pub fn alignment_damage_on(&self) -> bool {
        self.alignment_on
    }

    /// Toe and camber knocked out per corner (FL, FR, RL, RR), rad, with
    /// the setup's signs (toe positive in, camber negative top in), and
    /// the number of hits that did it.
    pub fn alignment_damage(&self) -> ([[f64; 2]; 4], u32) {
        (self.alignment, self.alignment_hits)
    }

    /// A hit at `point` (world) with the obstacle along `normal` (from the
    /// body into it) at `closing` m/s: bends the nearest corner if it is
    /// hard enough and near enough (D-185).
    fn bend_alignment(&mut self, point: [f64; 2], normal: [f64; 2], closing: f64) {
        if !self.alignment_on || closing <= DAMAGE_FREE_SPEED || self.track.def().drift.is_none() {
            return;
        }
        let s = &self.car.state;
        let yaw = s.rot.yaw();
        let (sin, cos) = (fm::sin(yaw), fm::cos(yaw));
        let (dx, dy) = (point[0] - s.pos.x, point[1] - s.pos.y);
        let (bx, by) = (dx * cos + dy * sin, -dx * sin + dy * cos);
        let ny = -normal[0] * sin + normal[1] * cos;
        let mounts = self.car.wheel_mounts();
        let mut nearest = 0;
        let mut best = f64::MAX;
        for (i, m) in mounts.iter().enumerate() {
            let d = fm::hypot(bx - m[0], by - m[1]);
            if d < best {
                best = d;
                nearest = i;
            }
        }
        if best > DAMAGE_REACH_M {
            return;
        }
        let m = mounts[nearest];
        let severity = closing - DAMAGE_FREE_SPEED;
        // Pushed in from its own side, the wheel's foot goes in and its
        // top out: camber toward positive, by the sideways share of the hit.
        let side = m[1].signum();
        let sideways = (ny * side).max(0.0);
        // Toe: struck ahead of its centre, the wheel's front is pushed in
        // (toe-in); behind, toe-out. Struck head on, toe-out.
        let toe_sign = if sideways > 0.3 {
            if bx > m[0] {
                1.0
            } else {
                -1.0
            }
        } else {
            -1.0
        };
        let a = &mut self.alignment[nearest];
        a[0] = (a[0] + toe_sign * DAMAGE_TOE_PER_M_S * severity)
            .clamp(-DAMAGE_TOE_MAX, DAMAGE_TOE_MAX);
        a[1] = (a[1] + sideways * DAMAGE_CAMBER_PER_M_S * severity).min(DAMAGE_CAMBER_MAX);
        self.alignment_hits = self.alignment_hits.wrapping_add(1);
        self.car.set_alignment_damage(self.alignment);
    }

    /// Turns traction control on or off from the next tick, as the
    /// in-car switch does (D-145).
    pub fn set_traction_control(&mut self, on: bool) {
        self.config.assists.traction_control = on;
    }

    /// The body outline seen from above, for contact between cars (D-144):
    /// centre x and y, heading, half length and half width, m and rad.
    pub fn outline(&self) -> [f64; 5] {
        let (x, y) = self.box_center();
        [
            x,
            y,
            self.car.state.rot.yaw(),
            self.half_length,
            self.half_width,
        ]
    }

    /// Velocity of the body at world point `x`, `y` in the ground plane,
    /// m/s.
    pub fn point_velocity(&self, x: f64, y: f64) -> [f64; 2] {
        let s = &self.car.state;
        let spin = s.rot.rotate(s.ang_vel);
        let (rx, ry) = (x - s.pos.x, y - s.pos.y);
        [s.vel.x - spin.z * ry, s.vel.y + spin.z * rx]
    }

    /// Centre of the body outline in the world.
    fn box_center(&self) -> (f64, f64) {
        let s = &self.car.state;
        let yaw = s.rot.yaw();
        (
            s.pos.x + fm::cos(yaw) * self.box_center_x,
            s.pos.y + fm::sin(yaw) * self.box_center_x,
        )
    }

    /// Contact between the body outline and a solid circle.
    fn contact_circle(&mut self, center: [f64; 2], radius: f64, reach: f64) {
        let (cx, cy) = self.box_center();
        let (dx, dy) = (center[0] - cx, center[1] - cy);
        let far = reach + radius;
        if dx.abs() > far || dy.abs() > far {
            return;
        }
        let yaw = self.car.state.rot.yaw();
        let (sin, cos) = (fm::sin(yaw), fm::cos(yaw));
        // The centre of the circle in the frame of the body.
        let lx = dx * cos + dy * sin;
        let ly = -dx * sin + dy * cos;
        let px = lx.clamp(-self.half_length, self.half_length);
        let py = ly.clamp(-self.half_width, self.half_width);
        let (ox, oy) = (lx - px, ly - py);
        let dist = fm::hypot(ox, oy);
        // Normal from the body toward the circle, and the overlap.
        let (nx, ny, depth) = if dist > 1e-9 {
            if dist >= radius {
                return;
            }
            (ox / dist, oy / dist, radius - dist)
        } else {
            // The centre is inside the outline: leave by the nearest side.
            let to_x = self.half_length - lx.abs();
            let to_y = self.half_width - ly.abs();
            if to_x < to_y {
                (lx.signum(), 0.0, to_x + radius)
            } else {
                (0.0, ly.signum(), to_y + radius)
            }
        };
        let point = [cx + cos * px - sin * py, cy + sin * px + cos * py];
        let normal = [cos * nx - sin * ny, sin * nx + cos * ny];
        self.apply_contact(point, normal, depth);
    }

    /// Applies one contact at `point` with `normal` pointing from the body
    /// into the obstacle and `depth` of overlap.
    fn apply_contact(&mut self, point: [f64; 2], normal: [f64; 2], depth: f64) {
        let s = &mut self.car.state;
        let (rx, ry) = (point[0] - s.pos.x, point[1] - s.pos.y);
        let mut spin = s.rot.rotate(s.ang_vel);
        let (vx, vy) = (s.vel.x - spin.z * ry, s.vel.y + spin.z * rx);
        let closing = vx * normal[0] + vy * normal[1];
        self.bend_alignment(point, normal, closing);
        let s = &mut self.car.state;
        if closing > 0.0 {
            let arm_n = rx * normal[1] - ry * normal[0];
            let j = (1.0 + OBSTACLE_RESTITUTION) * closing
                / (1.0 / self.mass + arm_n * arm_n / self.yaw_inertia);
            if closing > IMPACT_REPORT_SPEED {
                // Which side of the car was hit decides the way the wheel kicks.
                let yaw = s.rot.yaw();
                let lateral = -normal[0] * fm::sin(yaw) + normal[1] * fm::cos(yaw);
                let side = if lateral < 0.0 { -1.0 } else { 1.0 };
                self.impact_count = self.impact_count.wrapping_add(1);
                self.impact_impulse_ns = j;
                self.impact_kick_nm = (self.impact_kick_nm
                    + side * IMPACT_KICK_NM * (j / IMPACT_KICK_FULL_NS).min(1.0))
                .clamp(-IMPACT_KICK_NM, IMPACT_KICK_NM);
            }
            let tangent = [-normal[1], normal[0]];
            let sliding = vx * tangent[0] + vy * tangent[1];
            let arm_t = rx * tangent[1] - ry * tangent[0];
            let jt = (sliding / (1.0 / self.mass + arm_t * arm_t / self.yaw_inertia))
                .clamp(-OBSTACLE_FRICTION * j, OBSTACLE_FRICTION * j);
            let (px, py) = (
                -j * normal[0] - jt * tangent[0],
                -j * normal[1] - jt * tangent[1],
            );
            s.vel.x += px / self.mass;
            s.vel.y += py / self.mass;
            spin.z += (rx * py - ry * px) / self.yaw_inertia;
            s.ang_vel = s.rot.inverse_rotate(spin);
        }
        let shift = (depth - OBSTACLE_SLOP_M).max(0.0);
        s.pos.x -= normal[0] * shift;
        s.pos.y -= normal[1] * shift;
    }

    fn update_cones(&mut self) {
        if self.timing.cone_down.is_empty() {
            return;
        }
        let s = &self.car.state;
        let yaw = s.rot.yaw();
        let (sin, cos) = (qts_core::math::fm::sin(yaw), qts_core::math::fm::cos(yaw));
        // Centre of the body outline in the world.
        let cx = s.pos.x + cos * self.box_center_x;
        let cy = s.pos.y + sin * self.box_center_x;
        let reach = self.half_length + self.half_width + CONE_RADIUS_M;
        for (i, cone) in self.track.cones().iter().enumerate() {
            if self.timing.cone_down[i] {
                continue;
            }
            let (dx, dy) = (cone[0] - cx, cone[1] - cy);
            if dx.abs() > reach || dy.abs() > reach {
                continue;
            }
            let along = dx * cos + dy * sin;
            let across = -dx * sin + dy * cos;
            if along.abs() <= self.half_length + CONE_RADIUS_M
                && across.abs() <= self.half_width + CONE_RADIUS_M
            {
                self.timing.cone_down[i] = true;
                self.timing.cones_hit += 1;
            }
        }
    }

    /// True when every state value is finite.
    pub fn is_finite(&self) -> bool {
        self.car.is_finite()
    }
}

impl Simulation for Session {
    fn step(&mut self, input: &InputFrame) {
        let rising = input.buttons & !self.prev_buttons;
        self.prev_buttons = input.buttons;
        if rising & buttons::RESET != 0 {
            self.reset_to_spawn();
        }
        let bias_press = i32::from(rising & buttons::BIAS_FORWARD != 0)
            - i32::from(rising & buttons::BIAS_REARWARD != 0);
        if bias_press != 0 {
            self.step_brake_bias(bias_press);
        }
        let controls = DriverControls {
            steer: input.steer_f64(),
            throttle: input.throttle_f64(),
            brake: input.brake_f64(),
            clutch: input.clutch_f64(),
            handbrake: input.handbrake_f64(),
            shift_up: rising & buttons::SHIFT_UP != 0,
            shift_down: rising & buttons::SHIFT_DOWN != 0,
            starter: input.buttons & buttons::STARTER != 0,
            gear_request: if input.gear_request == GEAR_NO_REQUEST {
                None
            } else {
                Some(input.gear_request)
            },
        };
        let before = [self.car.state.pos.x, self.car.state.pos.y];
        self.last_push = self.push.take();
        if let Some(p) = self.last_push {
            self.car
                .push_once(Vec3::new(p[0], p[1], p[2]), Vec3::new(p[3], p[4], p[5]));
        }
        self.car.step(
            &controls,
            &self.config.assists,
            &self.track,
            &self.env,
            self.dt,
        );
        self.controls = controls;
        self.impact_kick_nm *= (1.0 - self.dt / IMPACT_KICK_DECAY_S).max(0.0);
        self.resolve_obstacles();
        self.tick += 1;
        let after = [self.car.state.pos.x, self.car.state.pos.y];
        self.update_timing(before, after);
        self.update_limits();
        self.update_cones();
    }

    fn tick(&self) -> u64 {
        self.tick
    }

    fn set_push(&mut self, push: Option<[f64; 6]>) {
        self.push = push;
    }

    fn last_push(&self) -> Option<[f64; 6]> {
        self.last_push
    }

    fn tick_rate_hz(&self) -> u32 {
        self.config.tick_rate_hz
    }
}

impl Snapshot for Session {
    fn save(&self, w: &mut StateWriter) {
        w.write_u64(self.tick);
        w.write_u16(self.prev_buttons);
        w.write_bool(self.config.assists.auto_clutch);
        w.write_bool(self.config.assists.auto_shift);
        w.write_bool(self.config.assists.traction_control);
        w.write_bool(self.config.assists.engine_damage);
        let t = &self.timing;
        w.write_bool(t.running);
        w.write_u64(t.start_tick);
        w.write_u64(t.last_ticks);
        w.write_u64(t.best_ticks);
        w.write_u32(t.runs);
        w.write_u64(t.run_distance_um);
        w.write_u32(t.invalid_runs);
        w.write_u32(t.checkpoints_passed);
        w.write_u32(t.off_limits_ticks);
        w.write_bool(t.limits_broken);
        w.write_u32(t.limit_breaches);
        w.write_u32(t.cones_hit);
        w.write_u32(t.last_cones_hit);
        w.write_u32(t.cone_down.len() as u32);
        for &down in &t.cone_down {
            w.write_bool(down);
        }
        self.car.save(w);
        // Appended only when moved (D-151), so snapshots and state hashes
        // of sessions that never touch the bias are as before it.
        if self.bias_steps != 0 {
            w.write_u32(self.bias_steps as u32);
        }
        // The same for alignment damage (D-185): only when on or bent.
        if self.alignment_on || self.alignment_hits != 0 {
            w.write_u32(ALIGNMENT_MARK);
            w.write_bool(self.alignment_on);
            w.write_u32(self.alignment_hits);
            for corner in &self.alignment {
                w.write_f64(corner[0]);
                w.write_f64(corner[1]);
            }
        }
    }

    fn load(&mut self, r: &mut StateReader<'_>) -> Result<(), SnapshotError> {
        self.tick = r.read_u64()?;
        self.prev_buttons = r.read_u16()?;
        self.config.assists.auto_clutch = r.read_bool()?;
        self.config.assists.auto_shift = r.read_bool()?;
        self.config.assists.traction_control = r.read_bool()?;
        self.config.assists.engine_damage = r.read_bool()?;
        let t = &mut self.timing;
        t.running = r.read_bool()?;
        t.start_tick = r.read_u64()?;
        t.last_ticks = r.read_u64()?;
        t.best_ticks = r.read_u64()?;
        t.runs = r.read_u32()?;
        t.run_distance_um = r.read_u64()?;
        t.invalid_runs = r.read_u32()?;
        t.checkpoints_passed = r.read_u32()?;
        t.off_limits_ticks = r.read_u32()?;
        t.limits_broken = r.read_bool()?;
        t.limit_breaches = r.read_u32()?;
        t.cones_hit = r.read_u32()?;
        t.last_cones_hit = r.read_u32()?;
        let cones = r.read_u32()? as usize;
        if cones != t.cone_down.len() {
            return Err(SnapshotError::Invalid(
                "cone count does not match the track",
            ));
        }
        for down in &mut t.cone_down {
            *down = r.read_bool()?;
        }
        self.car.load(r)?;
        self.bias_steps = 0;
        self.alignment_on = false;
        self.alignment_hits = 0;
        self.alignment = [[0.0; 2]; 4];
        while r.remaining() >= 4 {
            let v = r.read_u32()?;
            if v == ALIGNMENT_MARK {
                self.alignment_on = r.read_bool()?;
                self.alignment_hits = r.read_u32()?;
                for corner in &mut self.alignment {
                    corner[0] = r.read_f64()?;
                    corner[1] = r.read_f64()?;
                }
            } else {
                self.bias_steps = v as i32;
            }
        }
        self.car.set_alignment_damage(self.alignment);
        self.apply_brake_bias();
        Ok(())
    }
}
