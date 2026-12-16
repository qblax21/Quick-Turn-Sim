// SPDX-License-Identifier: Apache-2.0
//! The force-feedback torque pipeline.
//!
//! The simulation produces raw physical steering torque at the physics
//! rate. This pipeline turns it into a device command:
//!
//! ```text
//! raw torque (N·m)
//!   → gain
//!   → low-pass filter
//!   → slew-rate limiter
//!   → + damping, friction, inertia   (from the physical wheel's motion)
//!   → + road-detail, kerb, clutch-shudder and gear-grind channels (optional)
//!   → ÷ device peak torque
//!   → soft clip
//!   → minimum force                  (optional, for weak or belt-driven bases)
//!   → sign
//!   → device
//! ```
//!
//! Every intermediate signal is returned in an [`FfbSample`] so telemetry
//! can record the signal before and after filtering and clipping.
//!
//! Sign convention: positive torque pushes the steering wheel to the left
//! (counter-clockwise seen by the driver), matching the simulation's
//! steering sign. A device that uses the opposite sense is handled by
//! `invert` in the configuration.

use serde::Deserialize;

/// Pipeline settings, mirroring the files in `data/ffb`.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct FfbConfig {
    /// Identifier, equal to the data file stem.
    pub id: String,
    /// Display name.
    pub name: String,
    /// Free-text description.
    #[serde(default)]
    pub description: String,
    /// False while the preset has not been tuned on the real device.
    pub tuned: bool,
    /// Reverse the output sign for devices whose positive force is to the
    /// right.
    pub invert: bool,
    /// Torque the device produces at full output, N·m.
    pub device_max_torque_nm: f64,
    /// Total rotation the device is set to, lock to lock, rad.
    pub device_rotation_rad: f64,
    /// Multiplier on the physical steering torque.
    pub gain: f64,
    /// Low-pass cutoff on the steering torque, Hz. Zero disables it.
    pub lowpass_cutoff_hz: f64,
    /// Largest rate of change of the steering torque, N·m/s. Zero disables
    /// the limiter.
    pub slew_limit_nm_per_s: f64,
    /// Output level, 0 to 1, where the soft clip starts to compress.
    pub soft_clip_knee: f64,
    /// Damping added at the wheel, N·m per rad/s.
    pub damping_nm_s_per_rad: f64,
    /// Friction added at the wheel, N·m.
    pub friction_nm: f64,
    /// Wheel speed over which the friction effect reaches full strength,
    /// rad/s.
    pub friction_smoothing_rad_per_s: f64,
    /// Inertia added at the wheel, N·m per rad/s².
    pub inertia_nm_s2_per_rad: f64,
    /// Cutoff of the filter on measured wheel velocity, Hz.
    pub velocity_filter_hz: f64,
    /// Road-detail channel gain, N·m per newton of left-right front load
    /// difference above the high-pass corner.
    pub road_detail_gain_nm_per_n: f64,
    /// Kerb channel gain, N·m per newton, applied while a front wheel is on
    /// a kerb surface.
    pub kerb_gain_nm_per_n: f64,
    /// High-pass corner of the detail channels, Hz.
    pub detail_highpass_hz: f64,
    /// Limit on the summed detail channels, N·m.
    pub detail_limit_nm: f64,
    /// How often the device is updated, Hz.
    pub device_update_rate_hz: f64,
    /// Smallest output, as a fraction of device peak, that any non-zero
    /// command is raised to. It lifts small forces above the friction and
    /// dead zone of a weak base. Zero disables it. It changes only what is
    /// sent to the device, never the simulation.
    #[serde(default)]
    pub min_force: f64,
    /// Clutch-shudder channel: amplitude at full shudder, N·m. A light cue
    /// of the clutch taking up drive; a real car passes it through the
    /// chassis and pedal more than the steering column. Zero disables it.
    #[serde(default)]
    pub clutch_shudder_nm: f64,
    /// Gear-grind channel: amplitude while a gear is refused, N·m. A cue
    /// of what the gear lever would feel; zero disables it.
    #[serde(default)]
    pub gear_grind_nm: f64,
    /// Soft lock: degrees past the car's full lock at which the wall pushes
    /// back with the base's full torque. Smaller is firmer; zero turns the
    /// wall off.
    #[serde(default = "default_soft_lock_full_deg")]
    pub soft_lock_full_deg: f64,
    /// Damping of the wall while the wheel moves further into it, N·m per
    /// rad/s.
    #[serde(default = "default_soft_lock_damping")]
    pub soft_lock_damping_nm_s_per_rad: f64,
    /// Drift (D-166): pull toward counter-steer as the rear slides, N·m at
    /// the wheel per radian of rear-axle slip past `drift_slip_start_rad`.
    /// It stands for what a real column feels in a slide, the front tyres'
    /// aligning moment swinging the wheel toward the direction of travel,
    /// made stronger so it reads through a belt-driven base. Zero turns it
    /// off (every preset but the drift one).
    #[serde(default)]
    pub drift_counter_nm_per_rad: f64,
    /// Rear-axle slip, rad, below which the pull is off; it ramps in over
    /// the next `drift_slip_start_rad` again, so it never steps.
    #[serde(default)]
    pub drift_slip_start_rad: f64,
    /// Largest counter-steer pull, N·m at the wheel.
    #[serde(default)]
    pub drift_counter_max_nm: f64,
    /// The cue at the limit (D-166): share of the steering torque taken
    /// away as the front tyres run past their peak slip angle, 0 to 1. Zero
    /// turns it off.
    #[serde(default)]
    pub limit_lightening: f64,
    /// Front slip angle, rad, where the lightening starts; it is full a
    /// further `limit_slip_range_rad` on.
    #[serde(default = "default_limit_slip")]
    pub limit_slip_start_rad: f64,
    /// See `limit_slip_start_rad`.
    #[serde(default = "default_limit_slip")]
    pub limit_slip_range_rad: f64,
    /// Rumble on a loose surface at full strength, N·m at the wheel
    /// (D-170); each surface's `ffb_rumble` sets its share. Zero is off.
    #[serde(default)]
    pub surface_rumble_nm: f64,
    /// Kerb rumble at full strength, N·m at the wheel (D-196): a tone at
    /// the rate the kerb's ribs pass under the tyres, scaled by how high up
    /// the kerb's profile they are. Zero is off.
    #[serde(default)]
    pub kerb_rumble_nm: f64,
    /// Road feel (D-196): one multiplier on all surface texture (road
    /// detail, kerb detail, kerb and loose-surface rumble), 0 to
    /// [`MAX_ROAD_FEEL`]. 1 is the preset as written. The texture is held
    /// under the soft-clip knee whatever this is, so it never adds clipping.
    #[serde(default = "default_road_feel")]
    pub road_feel: f64,
}

/// Largest road-feel multiplier.
pub const MAX_ROAD_FEEL: f64 = 2.0;

fn default_road_feel() -> f64 {
    1.0
}

fn default_limit_slip() -> f64 {
    0.12
}

fn default_soft_lock_full_deg() -> f64 {
    3.0
}

fn default_soft_lock_damping() -> f64 {
    0.5
}

/// Frequency of the clutch-shudder cue, Hz: the order of the first
/// torsional mode of a front-drive driveline, where clutch judder sits.
pub const SHUDDER_HZ: f64 = 11.0;
/// Frequencies of the gear-grind cue, Hz. Real tooth clash is far above
/// what a wheel base reproduces; two incommensurate tones in its range
/// give the rattle.
pub const GRIND_HZ: [f64; 2] = [37.0, 53.0];
/// The surface rumble's two tones, Hz (D-170): stones under the tyres,
/// felt as a coarse buzz; judgement, not measured.
pub const RUMBLE_HZ: [f64; 2] = [23.0, 41.0];
/// Range of the kerb rumble's tone, Hz (D-196): below it the ribs are
/// single knocks the road detail already carries; above it a belt-driven
/// base passes little and the 60 Hz low-pass of the presets would sit.
pub const KERB_RUMBLE_HZ: (f64, f64) = (8.0, 60.0);

impl FfbConfig {
    /// Checks that values are inside the ranges the pipeline assumes.
    pub fn validate(&self) -> Result<(), String> {
        let positive = |name: &str, v: f64| {
            if v.is_finite() && v > 0.0 {
                Ok(())
            } else {
                Err(format!("{name} must be positive and finite, got {v}"))
            }
        };
        let non_negative = |name: &str, v: f64| {
            if v.is_finite() && v >= 0.0 {
                Ok(())
            } else {
                Err(format!("{name} must be zero or positive, got {v}"))
            }
        };
        positive("device_max_torque_nm", self.device_max_torque_nm)?;
        positive("device_rotation_rad", self.device_rotation_rad)?;
        non_negative("gain", self.gain)?;
        non_negative("lowpass_cutoff_hz", self.lowpass_cutoff_hz)?;
        non_negative("slew_limit_nm_per_s", self.slew_limit_nm_per_s)?;
        if !(0.0..1.0).contains(&self.soft_clip_knee) {
            return Err(format!(
                "soft_clip_knee must be in [0, 1), got {}",
                self.soft_clip_knee
            ));
        }
        non_negative("damping_nm_s_per_rad", self.damping_nm_s_per_rad)?;
        non_negative("friction_nm", self.friction_nm)?;
        positive(
            "friction_smoothing_rad_per_s",
            self.friction_smoothing_rad_per_s,
        )?;
        non_negative("inertia_nm_s2_per_rad", self.inertia_nm_s2_per_rad)?;
        positive("velocity_filter_hz", self.velocity_filter_hz)?;
        non_negative("road_detail_gain_nm_per_n", self.road_detail_gain_nm_per_n)?;
        non_negative("kerb_gain_nm_per_n", self.kerb_gain_nm_per_n)?;
        positive("detail_highpass_hz", self.detail_highpass_hz)?;
        non_negative("detail_limit_nm", self.detail_limit_nm)?;
        non_negative("clutch_shudder_nm", self.clutch_shudder_nm)?;
        non_negative("gear_grind_nm", self.gear_grind_nm)?;
        non_negative("surface_rumble_nm", self.surface_rumble_nm)?;
        non_negative("kerb_rumble_nm", self.kerb_rumble_nm)?;
        if !(0.0..=MAX_ROAD_FEEL).contains(&self.road_feel) {
            return Err(format!(
                "road_feel must be between 0 and {MAX_ROAD_FEEL}, got {}",
                self.road_feel
            ));
        }
        non_negative("soft_lock_full_deg", self.soft_lock_full_deg)?;
        non_negative(
            "soft_lock_damping_nm_s_per_rad",
            self.soft_lock_damping_nm_s_per_rad,
        )?;
        positive("device_update_rate_hz", self.device_update_rate_hz)?;
        if !(0.0..=MAX_MIN_FORCE).contains(&self.min_force) {
            return Err(format!(
                "min_force must be between 0 and {MAX_MIN_FORCE}, got {}",
                self.min_force
            ));
        }
        Ok(())
    }
}

/// What the pipeline is given each physics tick.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct FfbInput {
    /// Raw steering torque at the column from the simulation, N·m.
    pub steering_torque_nm: f64,
    /// Angle of the physical wheel, rad, positive left. `None` when no
    /// device is connected or it cannot report position.
    pub device_angle_rad: Option<f64>,
    /// Left minus right front tire load, N. Source of the detail channels.
    pub front_load_difference_n: f64,
    /// Share of the front wheels on a kerb surface, 0, 0.5 or 1.
    pub kerb_contact: f64,
    /// Clutch shudder intensity from the drivetrain, 0 to 1.
    pub clutch_shudder: f64,
    /// Gear grind intensity from the gearbox, 0 to 1.
    pub gear_grind: f64,
    /// The car's steering-wheel angle at full lock, rad, for the soft lock.
    /// `None` leaves the wheel free.
    pub lock_angle_rad: Option<f64>,
    /// Slip of the rear axle, rad: the direction its centre moves against
    /// the body's heading, positive when it moves left (the tail out to
    /// the left, which wants steering to the left) (D-166).
    pub rear_axle_slip_rad: f64,
    /// Mean slip angle of the front tyres, rad, unsigned (D-166).
    pub front_slip_rad: f64,
    /// Rumble of the surface under the front tyres, 0 to 1, already
    /// scaled up from rest with speed (D-170).
    pub surface_rumble: f64,
    /// Kerb rumble under the front tyres, 0 to 1 (D-196): the share on a
    /// kerb, weighted by how high up its profile each tyre is, and scaled
    /// up from rest with speed.
    pub kerb_rumble: f64,
    /// Rate the kerb's ribs pass under the tyres, Hz: speed over the
    /// kerb's rib pitch. Held inside [`KERB_RUMBLE_HZ`].
    pub kerb_rumble_hz: f64,
}

/// Every stage of the pipeline for one tick.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct FfbSample {
    /// Raw steering torque from the simulation, N·m.
    pub raw_nm: f64,
    /// After gain, before filtering, N·m.
    pub scaled_nm: f64,
    /// After the low-pass filter and slew limiter, N·m.
    pub filtered_nm: f64,
    /// Damping, friction and inertia effects, N·m.
    pub effects_nm: f64,
    /// Road-detail, kerb, clutch-shudder and gear-grind channels, N·m.
    pub detail_nm: f64,
    /// The road-texture part of `detail_nm` before its limit, N·m (D-158).
    pub road_nm: f64,
    /// The kerb and drivetrain-cue part of `detail_nm` before its limit,
    /// N·m (D-158).
    pub kerb_nm: f64,
    /// Counter-steer pull in a slide, N·m at the wheel (D-166).
    pub drift_nm: f64,
    /// Total requested output as a fraction of device peak torque, before
    /// the soft clip. May exceed ±1.
    pub requested: f64,
    /// Output sent to the device, −1 to 1, in the simulation's sign
    /// convention (before `invert`).
    pub output: f64,
    /// How much the soft clip removed: `|requested|` minus the clipped
    /// level before the minimum force is added. Never negative.
    pub clipped: f64,
    /// Filtered velocity of the physical wheel, rad/s.
    pub wheel_velocity_rad_s: f64,
    /// Soft-lock wall torque, N·m (zero inside the car's lock).
    pub soft_lock_nm: f64,
}

impl FfbSample {
    /// The command for the device, with `invert` applied.
    pub fn device_command(&self, config: &FfbConfig) -> f32 {
        let v = if config.invert {
            -self.output
        } else {
            self.output
        };
        v as f32
    }
}

/// Smooth saturation: identity up to `knee`, then a `tanh` curve that
/// approaches ±1 without ever reaching it. Continuous in value and slope.
pub fn soft_clip(x: f64, knee: f64) -> f64 {
    let knee = knee.clamp(0.0, 0.999);
    let magnitude = x.abs();
    if magnitude <= knee {
        return x;
    }
    let span = 1.0 - knee;
    let out = knee + span * ((magnitude - knee) / span).tanh();
    out.copysign(x)
}

/// Largest minimum-force setting accepted. Above this the wheel would
/// have little range left to say anything with.
pub const MAX_MIN_FORCE: f64 = 0.3;

/// Output level, as a fraction of full scale, over which the minimum force
/// fades in. Commands closer to zero are scaled linearly, so the output
/// stays continuous through zero and the wheel does not chatter about the
/// centre.
pub const MIN_FORCE_RAMP: f64 = 0.01;

/// Raises any non-zero output to at least `min_force`, keeping the order
/// of magnitudes and the full-scale end: `|y| = m + (1 − m)·|x|`, faded in
/// linearly below [`MIN_FORCE_RAMP`] so it is continuous at zero.
pub fn apply_min_force(x: f64, min_force: f64) -> f64 {
    let m = min_force.clamp(0.0, MAX_MIN_FORCE);
    if m <= 0.0 {
        return x;
    }
    let a = x.abs().min(1.0);
    let lifted = |v: f64| m + (1.0 - m) * v;
    let y = if a >= MIN_FORCE_RAMP {
        lifted(a)
    } else {
        a / MIN_FORCE_RAMP * lifted(MIN_FORCE_RAMP)
    };
    y.copysign(x)
}

/// One-pole filter coefficient for a cutoff and step: the fraction of the
/// way to the input the state moves each step.
fn lowpass_alpha(cutoff_hz: f64, dt: f64) -> f64 {
    let tau = 1.0 / (2.0 * std::f64::consts::PI * cutoff_hz);
    dt / (tau + dt)
}

/// The pipeline state. Not part of the deterministic simulation state.
#[derive(Clone, Debug)]
pub struct FfbPipeline {
    config: FfbConfig,
    dt: f64,
    lowpass: f64,
    slewed: f64,
    primed: bool,
    prev_angle: Option<f64>,
    velocity: f64,
    prev_velocity: f64,
    accel: f64,
    detail_prev_in: f64,
    detail_hp: f64,
    shudder_phase: f64,
    rumble_phase: [f64; 2],
    kerb_phase: f64,
    grind_phase: [f64; 2],
}

impl FfbPipeline {
    /// Creates a pipeline stepped `tick_rate_hz` times per second.
    pub fn new(config: FfbConfig, tick_rate_hz: u32) -> Result<Self, String> {
        config.validate()?;
        Ok(Self {
            config,
            dt: 1.0 / f64::from(tick_rate_hz.max(1)),
            lowpass: 0.0,
            slewed: 0.0,
            primed: false,
            prev_angle: None,
            velocity: 0.0,
            prev_velocity: 0.0,
            accel: 0.0,
            detail_prev_in: 0.0,
            detail_hp: 0.0,
            shudder_phase: 0.0,
            rumble_phase: [0.0; 2],
            kerb_phase: 0.0,
            grind_phase: [0.0; 2],
        })
    }

    /// The active configuration.
    pub fn config(&self) -> &FfbConfig {
        &self.config
    }

    /// Replaces the configuration, keeping filter state.
    pub fn set_config(&mut self, config: FfbConfig) -> Result<(), String> {
        config.validate()?;
        self.config = config;
        Ok(())
    }

    /// Clears all filter state, for example after the car is reset.
    pub fn reset(&mut self) {
        self.lowpass = 0.0;
        self.slewed = 0.0;
        self.primed = false;
        self.prev_angle = None;
        self.velocity = 0.0;
        self.prev_velocity = 0.0;
        self.accel = 0.0;
        self.detail_prev_in = 0.0;
        self.detail_hp = 0.0;
        self.shudder_phase = 0.0;
        self.rumble_phase = [0.0; 2];
        self.kerb_phase = 0.0;
        self.grind_phase = [0.0; 2];
    }

    /// 0 below the front tyres' peak slip, 1 well past it (D-166), with a
    /// smooth step between so the cue is clear but never a jolt.
    fn lightening(&self, front_slip_rad: f64) -> f64 {
        let c = &self.config;
        if !front_slip_rad.is_finite() || c.limit_slip_range_rad <= 0.0 {
            return 0.0;
        }
        let t = ((front_slip_rad.abs() - c.limit_slip_start_rad) / c.limit_slip_range_rad)
            .clamp(0.0, 1.0);
        t * t * (3.0 - 2.0 * t)
    }

    /// Processes one physics tick.
    pub fn step(&mut self, input: &FfbInput) -> FfbSample {
        let c = &self.config;
        let dt = self.dt;
        let raw = if input.steering_torque_nm.is_finite() {
            input.steering_torque_nm
        } else {
            0.0
        };
        let scaled = raw * c.gain;
        let load_in = if input.front_load_difference_n.is_finite() {
            input.front_load_difference_n
        } else if self.primed {
            self.detail_prev_in
        } else {
            0.0
        };

        // Low-pass, then slew limit.
        if !self.primed {
            self.lowpass = scaled;
            self.slewed = scaled;
            self.detail_prev_in = load_in;
            self.primed = true;
        }
        if c.lowpass_cutoff_hz > 0.0 {
            self.lowpass += lowpass_alpha(c.lowpass_cutoff_hz, dt) * (scaled - self.lowpass);
        } else {
            self.lowpass = scaled;
        }
        if c.slew_limit_nm_per_s > 0.0 {
            let step = c.slew_limit_nm_per_s * dt;
            self.slewed += (self.lowpass - self.slewed).clamp(-step, step);
        } else {
            self.slewed = self.lowpass;
        }
        // The cue at the limit (D-166): lighter past the fronts' peak.
        let filtered = self.slewed
            * (1.0 - c.limit_lightening.clamp(0.0, 1.0) * self.lightening(input.front_slip_rad));

        // Wheel motion from the measured angle.
        let raw_velocity = match (input.device_angle_rad, self.prev_angle) {
            (Some(now), Some(before)) if now.is_finite() => (now - before) / dt,
            _ => 0.0,
        };
        self.prev_angle = input.device_angle_rad.filter(|a| a.is_finite());
        let alpha = lowpass_alpha(c.velocity_filter_hz, dt);
        self.velocity += alpha * (raw_velocity - self.velocity);
        let raw_accel = (self.velocity - self.prev_velocity) / dt;
        self.prev_velocity = self.velocity;
        self.accel += alpha * (raw_accel - self.accel);
        let effects = -c.damping_nm_s_per_rad * self.velocity
            - c.friction_nm * (self.velocity / c.friction_smoothing_rad_per_s).tanh()
            - c.inertia_nm_s2_per_rad * self.accel;

        // Detail channels: high-passed front load difference.
        let hp_alpha = 1.0 / (1.0 + 2.0 * std::f64::consts::PI * c.detail_highpass_hz * dt);
        let load = load_in;
        self.detail_hp = hp_alpha * (self.detail_hp + load - self.detail_prev_in);
        self.detail_prev_in = load;
        let detail_gain =
            c.road_detail_gain_nm_per_n + c.kerb_gain_nm_per_n * input.kerb_contact.clamp(0.0, 1.0);
        // Vibration cues from the drivetrain, at fixed frequencies.
        let tau = std::f64::consts::TAU;
        self.shudder_phase = (self.shudder_phase + SHUDDER_HZ * dt).fract();
        for (phase, hz) in self.grind_phase.iter_mut().zip(GRIND_HZ) {
            *phase = (*phase + hz * dt).fract();
        }
        let finite01 = |v: f64| {
            if v.is_finite() {
                v.clamp(0.0, 1.0)
            } else {
                0.0
            }
        };
        let shudder =
            c.clutch_shudder_nm * finite01(input.clutch_shudder) * (tau * self.shudder_phase).sin();
        let grind = c.gear_grind_nm
            * finite01(input.gear_grind)
            * 0.5
            * ((tau * self.grind_phase[0]).sin() + (tau * self.grind_phase[1]).sin());
        // Loose-surface rumble (D-170): two tones by the surface's share.
        for (phase, hz) in self.rumble_phase.iter_mut().zip(RUMBLE_HZ) {
            *phase = (*phase + hz * dt).fract();
        }
        let rumble = c.surface_rumble_nm
            * finite01(input.surface_rumble)
            * 0.5
            * ((tau * self.rumble_phase[0]).sin() + (tau * self.rumble_phase[1]).sin());
        // Kerb rumble (D-196): a tone at the rib rate, by profile height.
        let kerb_hz = if input.kerb_rumble_hz.is_finite() {
            input
                .kerb_rumble_hz
                .clamp(KERB_RUMBLE_HZ.0, KERB_RUMBLE_HZ.1)
        } else {
            KERB_RUMBLE_HZ.0
        };
        self.kerb_phase = (self.kerb_phase + kerb_hz * dt).fract();
        let kerb_tone =
            c.kerb_rumble_nm * finite01(input.kerb_rumble) * (tau * self.kerb_phase).sin();
        // Surface texture, by the road-feel multiplier (D-196).
        let feel = c.road_feel.clamp(0.0, MAX_ROAD_FEEL);
        let road = self.detail_hp * c.road_detail_gain_nm_per_n * feel;
        let kerb_texture =
            (self.detail_hp * (detail_gain - c.road_detail_gain_nm_per_n) + kerb_tone + rumble)
                * feel;
        let kerb = kerb_texture + shudder + grind;

        // Counter-steer pull in a slide (D-166), ramped in past the start.
        let slip = if input.rear_axle_slip_rad.is_finite() {
            input.rear_axle_slip_rad
        } else {
            0.0
        };
        let past = (slip.abs() - c.drift_slip_start_rad).max(0.0);
        let ramp = if c.drift_slip_start_rad > 0.0 {
            (past / c.drift_slip_start_rad).min(1.0)
        } else {
            1.0
        };
        let drift = (c.drift_counter_nm_per_rad * past * ramp).min(c.drift_counter_max_nm.max(0.0))
            * slip.signum();

        // The texture lives in the room left under the soft-clip knee
        // (D-196): it never takes the request past the knee, so whatever
        // road feel is set it adds no clipping. Cues from the drivetrain
        // keep the whole detail ceiling, as before.
        let base = filtered + effects + drift;
        let room = (c.soft_clip_knee * c.device_max_torque_nm - base.abs())
            .max(0.0)
            .min(c.detail_limit_nm);
        let texture = (road + kerb_texture).clamp(-room, room);
        let detail = (texture + shudder + grind).clamp(-c.detail_limit_nm, c.detail_limit_nm);

        let requested = (filtered + effects + detail + drift) / c.device_max_torque_nm;
        let clipped_level = soft_clip(requested, c.soft_clip_knee);
        let output = apply_min_force(clipped_level, c.min_force);

        // Soft lock: past the car's full lock a stiff wall, reaching the
        // base's full torque `soft_lock_full_deg` further on, damped while
        // the wheel keeps going. It is added after the soft clip so it is
        // never compressed, and it can take the output to full scale.
        // Force pushing the wheel further out fades to nothing across the
        // same distance (D-116), so the wall has the base's whole torque
        // against a wheel thrown into it, as a drift's self-aligning torque
        // does; without this the two cancelled until twice as far in.
        let mut wall = 0.0;
        let mut output = output;
        if let (Some(lock), Some(angle)) = (input.lock_angle_rad, input.device_angle_rad) {
            let excess = angle.abs() - lock;
            if c.soft_lock_full_deg > 0.0 && excess > 0.0 && angle.is_finite() {
                let full = c.soft_lock_full_deg.to_radians();
                let k = c.device_max_torque_nm / full;
                let outward = (self.velocity * angle.signum()).max(0.0);
                wall = -(k * excess + c.soft_lock_damping_nm_s_per_rad * outward) * angle.signum();
                if output * angle.signum() > 0.0 {
                    output *= (1.0 - excess / full).max(0.0);
                }
            }
        }
        let output = (output + wall / c.device_max_torque_nm).clamp(-1.0, 1.0);
        FfbSample {
            raw_nm: raw,
            scaled_nm: scaled,
            filtered_nm: filtered,
            effects_nm: effects,
            detail_nm: detail,
            road_nm: road,
            kerb_nm: kerb,
            drift_nm: drift,
            requested,
            output,
            clipped: (requested.abs() - clipped_level.abs()).max(0.0),
            wheel_velocity_rad_s: self.velocity,
            soft_lock_nm: wall,
        }
    }
}

/// A plain configuration for tests: no filtering, no effects.
#[doc(hidden)]
pub fn test_config() -> FfbConfig {
    FfbConfig {
        id: "test".into(),
        name: "Test".into(),
        description: String::new(),
        tuned: false,
        invert: false,
        device_max_torque_nm: 10.0,
        device_rotation_rad: 15.7,
        gain: 1.0,
        lowpass_cutoff_hz: 0.0,
        slew_limit_nm_per_s: 0.0,
        soft_clip_knee: 0.8,
        damping_nm_s_per_rad: 0.0,
        friction_nm: 0.0,
        friction_smoothing_rad_per_s: 0.5,
        inertia_nm_s2_per_rad: 0.0,
        velocity_filter_hz: 40.0,
        road_detail_gain_nm_per_n: 0.0,
        kerb_gain_nm_per_n: 0.0,
        detail_highpass_hz: 8.0,
        detail_limit_nm: 2.0,
        device_update_rate_hz: 500.0,
        min_force: 0.0,
        clutch_shudder_nm: 0.0,
        gear_grind_nm: 0.0,
        soft_lock_full_deg: 3.0,
        soft_lock_damping_nm_s_per_rad: 0.5,
        drift_counter_nm_per_rad: 0.0,
        drift_slip_start_rad: 0.0,
        drift_counter_max_nm: 0.0,
        limit_lightening: 0.0,
        limit_slip_start_rad: 0.12,
        limit_slip_range_rad: 0.12,
        surface_rumble_nm: 0.0,
        kerb_rumble_nm: 0.0,
        road_feel: 1.0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn torque(nm: f64) -> FfbInput {
        FfbInput {
            steering_torque_nm: nm,
            ..FfbInput::default()
        }
    }

    #[test]
    fn soft_clip_is_identity_below_the_knee_and_never_reaches_one() {
        assert_eq!(soft_clip(0.5, 0.8), 0.5);
        assert_eq!(soft_clip(-0.8, 0.8), -0.8);
        let mut previous = 0.8;
        for i in 1..2000 {
            let x = 0.8 + i as f64 * 0.01;
            let y = soft_clip(x, 0.8);
            assert!(y > previous || y >= 1.0 - 1e-12, "must keep rising");
            assert!(y <= 1.0);
            previous = y;
        }
        assert!(
            soft_clip(1.5, 0.8) < 1.0,
            "moderate overdrive stays below full scale"
        );
        assert_eq!(soft_clip(-3.0, 0.8), -soft_clip(3.0, 0.8));
    }

    #[test]
    fn soft_clip_has_no_kink_at_the_knee() {
        let knee = 0.7;
        let h = 1e-6;
        let below = (soft_clip(knee, knee) - soft_clip(knee - h, knee)) / h;
        let above = (soft_clip(knee + h, knee) - soft_clip(knee, knee)) / h;
        assert!((below - 1.0).abs() < 1e-6);
        assert!(
            (above - 1.0).abs() < 1e-4,
            "slope just above the knee: {above}"
        );
    }

    #[test]
    fn gain_and_device_torque_set_the_scale() {
        let mut cfg = test_config();
        cfg.gain = 0.5;
        let mut p = FfbPipeline::new(cfg, 1000).unwrap();
        let s = p.step(&torque(8.0));
        assert_eq!(s.raw_nm, 8.0);
        assert_eq!(s.scaled_nm, 4.0);
        assert!((s.requested - 0.4).abs() < 1e-12);
        assert!((s.output - 0.4).abs() < 1e-12);
        assert_eq!(s.clipped, 0.0);
    }

    #[test]
    fn overdrive_is_compressed_and_reported() {
        let mut p = FfbPipeline::new(test_config(), 1000).unwrap();
        let s = p.step(&torque(25.0));
        assert!((s.requested - 2.5).abs() < 1e-12);
        assert!(s.output > 0.8 && s.output < 1.0);
        assert!((s.clipped - (2.5 - s.output)).abs() < 1e-12);
    }

    #[test]
    fn invert_flips_only_the_device_command() {
        let mut cfg = test_config();
        cfg.invert = true;
        let mut p = FfbPipeline::new(cfg.clone(), 1000).unwrap();
        let s = p.step(&torque(3.0));
        assert!(s.output > 0.0);
        assert!(s.device_command(&cfg) < 0.0);
    }

    #[test]
    fn low_pass_reaches_63_percent_after_one_time_constant() {
        let mut cfg = test_config();
        cfg.lowpass_cutoff_hz = 10.0;
        let mut p = FfbPipeline::new(cfg, 1000).unwrap();
        p.step(&torque(0.0));
        let tau = 1.0 / (2.0 * std::f64::consts::PI * 10.0);
        let ticks = (tau * 1000.0).round() as usize;
        let mut s = FfbSample::default();
        for _ in 0..ticks {
            s = p.step(&torque(5.0));
        }
        assert!(
            (s.filtered_nm / 5.0 - 0.632).abs() < 0.03,
            "{}",
            s.filtered_nm
        );
        for _ in 0..1000 {
            s = p.step(&torque(5.0));
        }
        assert!((s.filtered_nm - 5.0).abs() < 1e-6);
    }

    #[test]
    fn slew_limiter_bounds_the_rate_of_change() {
        let mut cfg = test_config();
        cfg.slew_limit_nm_per_s = 100.0;
        let mut p = FfbPipeline::new(cfg, 1000).unwrap();
        p.step(&torque(0.0));
        let mut previous = 0.0;
        for i in 0..60 {
            let s = p.step(&torque(5.0));
            assert!(s.filtered_nm - previous <= 0.1 + 1e-12);
            previous = s.filtered_nm;
            if i >= 50 {
                assert!((s.filtered_nm - 5.0).abs() < 1e-9);
            }
        }
    }

    #[test]
    fn first_sample_does_not_ramp_from_zero() {
        let mut cfg = test_config();
        cfg.lowpass_cutoff_hz = 5.0;
        cfg.slew_limit_nm_per_s = 10.0;
        let mut p = FfbPipeline::new(cfg, 1000).unwrap();
        assert_eq!(p.step(&torque(4.0)).filtered_nm, 4.0);
    }

    #[test]
    fn damping_and_friction_oppose_wheel_motion() {
        let mut cfg = test_config();
        cfg.damping_nm_s_per_rad = 0.5;
        cfg.friction_nm = 0.3;
        let mut p = FfbPipeline::new(cfg, 1000).unwrap();
        let mut s = FfbSample::default();
        // Wheel turning left at 2 rad/s.
        for i in 0..500 {
            s = p.step(&FfbInput {
                device_angle_rad: Some(2.0 * i as f64 * 0.001),
                ..FfbInput::default()
            });
        }
        assert!((s.wheel_velocity_rad_s - 2.0).abs() < 0.01);
        // 0.5 × 2 of damping plus nearly all of the 0.3 friction.
        assert!((s.effects_nm + 1.3).abs() < 0.01, "{}", s.effects_nm);
        // Losing the device stops the effects rather than spiking them.
        let lost = p.step(&FfbInput::default());
        assert!(lost.effects_nm.abs() <= s.effects_nm.abs() + 1e-9);
    }

    #[test]
    fn inertia_opposes_wheel_acceleration() {
        let mut cfg = test_config();
        cfg.inertia_nm_s2_per_rad = 0.02;
        let mut p = FfbPipeline::new(cfg, 1000).unwrap();
        let mut s = FfbSample::default();
        // Constant angular acceleration of 10 rad/s² to the left.
        for i in 0..800 {
            let t = i as f64 * 0.001;
            s = p.step(&FfbInput {
                device_angle_rad: Some(0.5 * 10.0 * t * t),
                ..FfbInput::default()
            });
        }
        assert!((s.effects_nm + 0.2).abs() < 0.02, "{}", s.effects_nm);
    }

    /// The overlay's split (D-158): road plus kerb is the detail channel
    /// while it is inside its limit.
    #[test]
    fn detail_splits_into_road_and_kerb() {
        let mut cfg = test_config();
        cfg.road_detail_gain_nm_per_n = 0.001;
        cfg.kerb_gain_nm_per_n = 0.004;
        let mut p = FfbPipeline::new(cfg, 1000).unwrap();
        let mut seen = 0.0f64;
        for i in 0..400 {
            let s = p.step(&FfbInput {
                front_load_difference_n: 200.0 * (i as f64 * 0.3).sin(),
                kerb_contact: 0.5,
                ..FfbInput::default()
            });
            assert!((s.road_nm + s.kerb_nm - s.detail_nm).abs() < 1e-12);
            seen = seen.max(s.road_nm.abs()).max(s.kerb_nm.abs());
        }
        assert!(seen > 0.0);
    }

    #[test]
    fn detail_channel_passes_vibration_and_blocks_steady_load_difference() {
        let mut cfg = test_config();
        cfg.road_detail_gain_nm_per_n = 0.001;
        cfg.kerb_gain_nm_per_n = 0.004;
        let mut p = FfbPipeline::new(cfg, 1000).unwrap();
        // A steady 2000 N difference (cornering) decays to nothing.
        let mut s = FfbSample::default();
        for _ in 0..2000 {
            s = p.step(&FfbInput {
                front_load_difference_n: 2000.0,
                ..FfbInput::default()
            });
        }
        assert!(s.detail_nm.abs() < 1e-3, "{}", s.detail_nm);
        // A 30 Hz, ±300 N vibration comes through; more on a kerb.
        let mut peak_road: f64 = 0.0;
        let mut peak_kerb: f64 = 0.0;
        for i in 0..2000 {
            let t = i as f64 * 0.001;
            let load = 2000.0 + 300.0 * (2.0 * std::f64::consts::PI * 30.0 * t).sin();
            let on_kerb = i >= 1000;
            let s = p.step(&FfbInput {
                front_load_difference_n: load,
                kerb_contact: if on_kerb { 1.0 } else { 0.0 },
                ..FfbInput::default()
            });
            if i > 200 && !on_kerb {
                peak_road = peak_road.max(s.detail_nm.abs());
            } else if i > 1200 {
                peak_kerb = peak_kerb.max(s.detail_nm.abs());
            }
        }
        assert!(
            peak_road > 0.2 && peak_road < 0.31,
            "road detail {peak_road}"
        );
        assert!(
            peak_kerb > 3.0 * peak_road,
            "kerb {peak_kerb} vs road {peak_road}"
        );
        assert!(peak_kerb <= 2.0 + 1e-12, "detail limit");
    }

    #[test]
    fn min_force_lifts_small_commands_and_keeps_full_scale() {
        assert_eq!(apply_min_force(0.3, 0.0), 0.3);
        assert_eq!(apply_min_force(0.0, 0.1), 0.0);
        // Above the ramp: m + (1 - m)·x.
        assert!((apply_min_force(0.2, 0.1) - 0.28).abs() < 1e-12);
        assert!((apply_min_force(-0.2, 0.1) + 0.28).abs() < 1e-12);
        assert!((apply_min_force(1.0, 0.1) - 1.0).abs() < 1e-12);
        // Continuous at the end of the ramp and monotonic through zero.
        let h = 1e-9;
        let below = apply_min_force(MIN_FORCE_RAMP - h, 0.1);
        let above = apply_min_force(MIN_FORCE_RAMP + h, 0.1);
        assert!((above - below).abs() < 1e-6);
        let mut previous = -1.0;
        for i in -1000..=1000 {
            let y = apply_min_force(f64::from(i) / 1000.0, 0.15);
            assert!(y >= previous);
            previous = y;
        }
    }

    #[test]
    fn min_force_is_not_counted_as_clipping() {
        let mut cfg = test_config();
        cfg.min_force = 0.2;
        let mut p = FfbPipeline::new(cfg, 1000).unwrap();
        let s = p.step(&torque(1.0));
        assert!((s.requested - 0.1).abs() < 1e-12);
        assert!((s.output - 0.28).abs() < 1e-12);
        assert_eq!(s.clipped, 0.0);
        let s = p.step(&torque(25.0));
        assert!(s.clipped > 1.0);
        let mut cfg = test_config();
        cfg.min_force = 0.5;
        assert!(FfbPipeline::new(cfg, 1000).is_err());
    }

    #[test]
    fn drivetrain_cues_vibrate_at_their_gain_and_stay_inside_the_detail_limit() {
        // Off by default: the intensities change nothing.
        let mut plain = FfbPipeline::new(test_config(), 1000).unwrap();
        let quiet = FfbInput {
            steering_torque_nm: 2.0,
            clutch_shudder: 1.0,
            gear_grind: 1.0,
            ..FfbInput::default()
        };
        for _ in 0..200 {
            assert_eq!(plain.step(&quiet).detail_nm, 0.0);
        }
        let mut cfg = test_config();
        cfg.clutch_shudder_nm = 0.5;
        cfg.gear_grind_nm = 0.4;
        cfg.detail_limit_nm = 2.0;
        let peak = |input: FfbInput, cfg: &FfbConfig| {
            let mut p = FfbPipeline::new(cfg.clone(), 1000).unwrap();
            let (mut lo, mut hi) = (0.0_f64, 0.0_f64);
            for _ in 0..1000 {
                let d = p.step(&input).detail_nm;
                lo = lo.min(d);
                hi = hi.max(d);
            }
            (lo, hi)
        };
        let shudder = FfbInput {
            clutch_shudder: 1.0,
            ..FfbInput::default()
        };
        let (lo, hi) = peak(shudder, &cfg);
        assert!(
            (hi - 0.5).abs() < 0.01 && (lo + 0.5).abs() < 0.01,
            "{lo} {hi}"
        );
        let half = FfbInput {
            clutch_shudder: 0.5,
            ..FfbInput::default()
        };
        assert!((peak(half, &cfg).1 - 0.25).abs() < 0.01);
        let grind = FfbInput {
            gear_grind: 1.0,
            ..FfbInput::default()
        };
        let (lo, hi) = peak(grind, &cfg);
        assert!(hi > 0.3 && hi <= 0.4 + 1e-9 && lo < -0.3, "{lo} {hi}");
        // The detail ceiling still holds.
        cfg.detail_limit_nm = 0.1;
        let (lo, hi) = peak(shudder, &cfg);
        assert!(hi <= 0.1 + 1e-12 && lo >= -0.1 - 1e-12);
    }

    #[test]
    fn force_pushing_out_does_not_cancel_the_soft_lock() {
        // A full outward steering torque, two degrees past the car's lock:
        // the wheel is pushed back in, not further out (D-116).
        let cfg = test_config();
        let lock = 8.0;
        let mut p = FfbPipeline::new(cfg.clone(), 1000).unwrap();
        let angle = lock + 2_f64.to_radians();
        let mut s = p.step(&FfbInput::default());
        for _ in 0..200 {
            s = p.step(&FfbInput {
                steering_torque_nm: 10.0 * cfg.device_max_torque_nm / cfg.gain,
                device_angle_rad: Some(angle),
                lock_angle_rad: Some(lock),
                ..FfbInput::default()
            });
        }
        assert!(s.output < -0.2, "output {:.3} at the wall", s.output);
    }

    #[test]
    fn the_soft_lock_is_a_firm_wall_at_the_car_s_full_lock() {
        let cfg = test_config();
        let lock = 378_f64.to_radians();
        let at = |angle: f64| {
            let mut p = FfbPipeline::new(cfg.clone(), 1000).unwrap();
            let input = FfbInput {
                device_angle_rad: Some(angle),
                lock_angle_rad: Some(lock),
                ..FfbInput::default()
            };
            // Held still at that angle, so no damping.
            let mut s = p.step(&input);
            for _ in 0..50 {
                s = p.step(&input);
            }
            s
        };
        // Inside the lock: nothing.
        assert_eq!(at(lock - 0.01).soft_lock_nm, 0.0);
        assert_eq!(at(-(lock - 0.01)).output, 0.0);
        // Half way to the full-force angle: half the base's torque, back
        // toward the centre, on both sides.
        let half = at(lock + 1.5_f64.to_radians());
        assert!((half.soft_lock_nm + 0.5 * cfg.device_max_torque_nm).abs() < 1e-9);
        assert!((half.output + 0.5).abs() < 1e-9);
        let other = at(-(lock + 1.5_f64.to_radians()));
        assert!((other.output - 0.5).abs() < 1e-9);
        // Beyond: full force, never past it.
        assert_eq!(at(lock + 0.2).output, -1.0);
        // Not compressed by the soft clip: at 0.9 of full force (above the
        // 0.8 knee) the output is 0.9.
        let deep = at(lock + 2.7_f64.to_radians());
        assert!((deep.output + 0.9).abs() < 1e-9, "{}", deep.output);
        // Without a device angle or a lock, no wall.
        let mut p = FfbPipeline::new(cfg, 1000).unwrap();
        let s = p.step(&FfbInput {
            lock_angle_rad: Some(lock),
            ..FfbInput::default()
        });
        assert_eq!(s.soft_lock_nm, 0.0);
    }

    #[test]
    fn bad_inputs_and_bad_configs_are_contained() {
        let mut p = FfbPipeline::new(test_config(), 1000).unwrap();
        let s = p.step(&FfbInput {
            steering_torque_nm: f64::NAN,
            device_angle_rad: Some(f64::INFINITY),
            front_load_difference_n: f64::NAN,
            kerb_contact: 7.0,
            clutch_shudder: f64::NAN,
            gear_grind: f64::INFINITY,
            lock_angle_rad: Some(f64::NAN),
            rear_axle_slip_rad: f64::NAN,
            front_slip_rad: f64::INFINITY,
            surface_rumble: f64::NAN,
            kerb_rumble: f64::INFINITY,
            kerb_rumble_hz: f64::NAN,
        });
        assert!(s.output.is_finite() && s.output == 0.0);
        let mut cfg = test_config();
        cfg.soft_clip_knee = 1.0;
        assert!(FfbPipeline::new(cfg, 1000).is_err());
        let mut cfg = test_config();
        cfg.device_max_torque_nm = 0.0;
        assert!(FfbPipeline::new(cfg, 1000).is_err());
    }
}
