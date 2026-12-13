// SPDX-License-Identifier: Apache-2.0
//! Hands-off settling (D-191): the steering wheel let go must come to rest.
//!
//! A simulated wheel base closes the loop: the force-feedback pipeline's
//! command, a few ticks late, turns a rim with inertia, viscous damping and
//! Coulomb friction, and the rim's angle, quantised as an encoder reads it,
//! steers the car. Two tests:
//!
//! 1. Release on a straight (after the free-steer release of ISO 17288-1):
//!    the car held at speed with the rim turned 30 degrees, then let go.
//!    With the light rim the rim must stay within 3 degrees of where it
//!    comes to rest from `RELEASE_SETTLE_S` on. The heavy rim is printed,
//!    not judged: at 25 to 35 m/s it can still swing (open, D-191).
//! 2. Release after a caught slide (the D-189 case): turn in, floor it, let
//!    go so the wheel snaps into opposite lock, hold the slide on the
//!    throttle for 2 s, then lift. The rim may reverse direction (by more
//!    than 20 degrees) at most `CATCH_MAX_SWINGS` times after the lift and
//!    must be still (rate RMS under 0.3 rad/s) in the last second of 6.
//!    How fast it then returns to centre is not judged: the car is down
//!    near walking pace, where there is little centring torque, as in a
//!    real car. A run in which the car spins and rolls backwards is not
//!    judged either: rolling backwards, caster turns a free wheel towards
//!    lock, as in a real car. The light rim (the D-189 case) must not spin.
//!
//! Both run on a flat world (the Proving Ground with its regions and
//! cones taken away), so nothing on the road disturbs the rim.
//!
//! Before D-191 neither settled: above about 50 km/h the free rim swung
//! lock to lock for good. The torsion bar was a filter that delayed the
//! centring torque without the rack side's inertia or damping acting on
//! the rim; it is now a light, damped rack-side mass behind the bar.

mod common;

use common::*;
use qts_core::input::{InputFrame, AXIS_MAX};
use qts_core::step::Simulation;
use qts_ffb::{matched_steer, FfbConfig, FfbPipeline};
use qts_sim::host::ffb_input;
use qts_sim::session::{Session, SessionAssets, SessionConfig};
use qts_sim::track::Track;
use qts_tire::params::SurfaceParams;
use qts_vehicle::Assists;

/// Light rim within 3 degrees of rest this long after letting go on a
/// straight. The slowest case measured at D-191 took 2.00 s (Tern GT,
/// 35 m/s).
const RELEASE_SETTLE_S: f64 = 3.0;
/// The rim judged on the straight: the CSL Elite estimate (D-089).
const JUDGED_RIM: f64 = 0.02;
/// Most reversals of the rim (by more than 20 degrees) after the lift.
const CATCH_MAX_SWINGS: usize = 3;

/// The simulated wheel base.
#[derive(Clone, Copy, Debug)]
struct Base {
    /// Rim and motor as one inertia, kg·m². Not published for the CSL
    /// Elite; 0.02 is the estimate the parked-car tests use (D-089) and
    /// 0.05 stands for a heavier rim.
    inertia: f64,
    /// The base's own viscous damping, N·m·s/rad. GUESS: not published.
    viscous: f64,
    /// The base's own Coulomb friction (belt and bearings), N·m. GUESS: not
    /// published.
    coulomb: f64,
    /// Ticks (ms) from the command to the motor torque.
    latency_ticks: usize,
}

const CSL: Base = Base {
    inertia: 0.02,
    viscous: 0.0,
    coulomb: 0.0,
    latency_ticks: 4,
};

/// The bases every test runs on: light and heavy rim, with and without a
/// little friction of its own.
const BASES: [Base; 4] = [
    CSL,
    Base {
        inertia: 0.05,
        ..CSL
    },
    Base {
        coulomb: 0.05,
        viscous: 0.005,
        ..CSL
    },
    Base {
        inertia: 0.05,
        coulomb: 0.05,
        viscous: 0.005,
        ..CSL
    },
];

struct Rim {
    angle: f64,
    rate: f64,
    queue: std::collections::VecDeque<f64>,
    base: Base,
}

impl Rim {
    fn new(base: Base, angle: f64) -> Self {
        Self {
            angle,
            rate: 0.0,
            queue: std::collections::VecDeque::from(vec![0.0; base.latency_ticks]),
            base,
        }
    }

    /// What the encoder reads.
    fn read(&self, rotation: f64) -> f64 {
        let step = rotation / 65536.0;
        (self.angle / step).round() * step
    }

    /// One millisecond under the motor's torque, N·m.
    fn step(&mut self, motor_nm: f64) {
        self.queue.push_back(motor_nm);
        let torque = self.queue.pop_front().unwrap_or(motor_nm);
        let b = self.base;
        let free = self.rate + (torque - b.viscous * self.rate) / b.inertia * 0.001;
        let slow = b.coulomb / b.inertia * 0.001;
        self.rate = if free.abs() <= slow {
            0.0
        } else {
            free - slow * free.signum()
        };
        self.angle += self.rate * 0.001;
    }
}

fn flat_session(car: &str, assists: Assists) -> Session {
    let root = data();
    let mut assets = SessionAssets::load(&root, car, "test_track").unwrap();
    let (mut def, _) = root.load_track("test_track").unwrap();
    def.regions.clear();
    def.cones.clear();
    let table: Vec<SurfaceParams> = root
        .load_all_surfaces()
        .unwrap()
        .into_iter()
        .map(|s| s.value)
        .collect();
    assets.track = Track::new(def, table).unwrap();
    let config = SessionConfig {
        assists,
        ..SessionConfig::default()
    };
    let mut s = Session::new(assets, config).unwrap();
    s.car_mut().place(0.0, 0.0, 0.0, 0.0);
    s
}

fn pipeline_for(preset: &str, s: &Session) -> (FfbConfig, FfbPipeline, f64) {
    let mut cfg: FfbConfig = data().load_ffb(preset).unwrap().value;
    // The base at its full 1080 degrees, so the car's lock is inside it.
    let rotation = 1080_f64.to_radians();
    cfg.device_rotation_rad = rotation;
    let pipeline = FfbPipeline::new(cfg.clone(), s.tick_rate_hz()).unwrap();
    (cfg, pipeline, rotation)
}

fn frame(steer: f64, throttle: f64, gear: Option<i8>) -> InputFrame {
    let mut f = InputFrame::from_analog(0.0, throttle, 0.0, 0.0, 0.0);
    f.steer = (steer.clamp(-1.0, 1.0) * f64::from(AXIS_MAX)).round() as i16;
    if let Some(g) = gear {
        f.gear_request = g;
    }
    f
}

/// Forward velocity, m/s (negative rolling backwards), and body slip
/// angle, deg.
fn speed_slip(s: &Session) -> (f64, f64) {
    let v = s.car().output().vel_body;
    (v[0], v[1].atan2(v[0].abs().max(0.5)).to_degrees())
}

/// Rim angle trace, rad, one sample per ms from the moment of interest.
struct Trace {
    angle: Vec<f64>,
    /// Forward velocity, m/s, and body slip angle, deg, per sample.
    car: Vec<(f64, f64)>,
}

impl Trace {
    /// Seconds after which the rim stays within `band_deg` of where it
    /// ends (the mean of its last second), and that resting angle, deg.
    fn settle(&self, band_deg: f64) -> (f64, f64) {
        let n = self.angle.len();
        let rest = self.angle[n - 1000..].iter().sum::<f64>() / 1000.0;
        let band = band_deg.to_radians();
        let last_out = (0..n).rev().find(|&i| (self.angle[i] - rest).abs() > band);
        let t = last_out.map_or(0.0, |i| (i + 1) as f64 * 0.001);
        (t, rest.to_degrees())
    }

    /// Reversals of the rim's direction by more than `deg`, the time of the
    /// last, s, and the rim rate RMS over the last second, rad/s.
    fn swings(&self, deg: f64) -> (usize, f64, f64) {
        let min = deg.to_radians();
        let (mut count, mut last) = (0, 0.0);
        let (mut extreme, mut dir) = (self.angle[0], 0.0f64);
        for (i, &a) in self.angle.iter().enumerate() {
            let d = a - extreme;
            if dir == 0.0 {
                if d.abs() > min {
                    dir = d.signum();
                    extreme = a;
                }
            } else if d * dir > 0.0 {
                extreme = a;
            } else if d.abs() > min {
                count += 1;
                last = i as f64 * 0.001;
                dir = -dir;
                extreme = a;
            }
        }
        let n = self.angle.len();
        let rms = (self.angle[n - 1001..]
            .windows(2)
            .map(|w| ((w[1] - w[0]) / 0.001).powi(2))
            .sum::<f64>()
            / 1000.0)
            .sqrt();
        (count, last, rms)
    }
}

/// Let go of the rim at `offset_deg` on a straight at `speed` m/s, the
/// throttle holding the speed; `ms` of trace from the release.
fn release(base: Base, preset: &str, car: &str, speed: f64, offset_deg: f64, ms: usize) -> Trace {
    let mut s = flat_session(
        car,
        Assists {
            auto_clutch: true,
            auto_shift: true,
            traction_control: true,
            engine_damage: false,
        },
    );
    s.car_mut().set_forward_speed(speed);
    let lock = s.car().params().steering.max_wheel_angle_rad;
    let (cfg, mut pipeline, rotation) = pipeline_for(preset, &s);
    let peak = cfg.device_max_torque_nm;
    let mut rim = Rim::new(base, offset_deg.to_radians());
    let mut throttle: f64 = 0.3;
    // Held at the offset for 0.3 s so the car and the filters settle.
    for _ in 0..300 {
        throttle = (throttle + 0.002 * (speed - s.car().output().speed)).clamp(0.0, 1.0);
        let read = rim.read(rotation);
        s.step(&frame(
            matched_steer(read / (0.5 * rotation), rotation, lock),
            throttle,
            None,
        ));
        pipeline.step(&ffb_input(&s, Some(read)));
    }
    let mut angle = Vec::with_capacity(ms);
    let mut track = Vec::with_capacity(ms);
    for _ in 0..ms {
        throttle = (throttle + 0.002 * (speed - s.car().output().speed)).clamp(0.0, 1.0);
        let read = rim.read(rotation);
        s.step(&frame(
            matched_steer(read / (0.5 * rotation), rotation, lock),
            throttle,
            None,
        ));
        let sample = pipeline.step(&ffb_input(&s, Some(read)));
        rim.step(f64::from(sample.device_command(&cfg)) * peak);
        angle.push(rim.angle);
        track.push(speed_slip(&s));
    }
    Trace { angle, car: track }
}

/// The caught slide, on the drift preset: trace from the lift.
fn caught_slide(base: Base, ms_after_lift: usize) -> Trace {
    let mut s = flat_session(
        "coupe_kestrel_rc",
        Assists {
            auto_clutch: true,
            auto_shift: false,
            traction_control: false,
            engine_damage: false,
        },
    );
    s.car_mut().set_forward_speed(14.0);
    let lock = s.car().params().steering.max_wheel_angle_rad;
    let ratio = s.car().params().steering.ratio;
    let (cfg, mut pipeline, rotation) = pipeline_for("fanatec_csl_elite_drift", &s);
    let peak = cfg.device_max_torque_nm;
    for _ in 0..800 {
        s.step(&frame(0.0, 0.2, Some(2)));
    }
    // Turn in left at 15 degrees of road wheel and floor it.
    let turn_in = 15_f64.to_radians() * ratio;
    for _ in 0..500 {
        s.step(&frame(turn_in / lock, 1.0, Some(2)));
        pipeline.step(&ffb_input(&s, Some(turn_in)));
    }
    let mut rim = Rim::new(base, turn_in);
    let mut angle = Vec::with_capacity(ms_after_lift);
    let mut track = Vec::with_capacity(ms_after_lift);
    for t in 0..(2000 + ms_after_lift) {
        let read = rim.read(rotation);
        let v = s.car().output().vel_body;
        let slip = v[1].atan2(v[0].abs().max(0.5)).to_degrees();
        let throttle = if t < 2000 {
            (0.6 + 0.03 * (25.0 - slip.abs())).clamp(0.1, 1.0)
        } else {
            0.0
        };
        s.step(&frame(
            matched_steer(read / (0.5 * rotation), rotation, lock),
            throttle,
            Some(2),
        ));
        let sample = pipeline.step(&ffb_input(&s, Some(read)));
        rim.step(f64::from(sample.device_command(&cfg)) * peak);
        if t >= 2000 {
            angle.push(rim.angle);
            track.push(speed_slip(&s));
        }
    }
    Trace { angle, car: track }
}

#[test]
fn let_go_on_a_straight_the_wheel_settles() {
    let mut worst = (0.0f64, String::new());
    let mut bad = Vec::new();
    // Heavy-rim cases, and how many settled within a second more.
    let mut heavy = (0usize, 0usize);
    for preset in ["fanatec_csl_elite", "fanatec_csl_elite_drift"] {
        for car in ["coupe_kestrel_rc", "hatch_tern_gt", "sedan_halden_e4"] {
            for speed in [15.0, 25.0, 35.0] {
                for base in BASES {
                    let tr = release(base, preset, car, speed, 30.0, 6000);
                    let (t, rest) = tr.settle(3.0);
                    let what = format!(
                        "{preset} {car} {speed} m/s rim {} kg.m2 friction {} N.m",
                        base.inertia, base.coulomb
                    );
                    eprintln!("{what}: within 3 deg after {t:.2} s, rests at {rest:+.1} deg");
                    if base.inertia > JUDGED_RIM {
                        heavy.0 += 1;
                        heavy.1 += usize::from(t <= RELEASE_SETTLE_S + 1.0);
                        continue;
                    }
                    if t > worst.0 {
                        worst = (t, what.clone());
                    }
                    if t > RELEASE_SETTLE_S || rest.abs() > 5.0 {
                        bad.push(format!("{what}: {t:.2} s, rests at {rest:+.1} deg"));
                    }
                }
            }
        }
    }
    eprintln!("slowest light rim: {:.2} s ({})", worst.0, worst.1);
    eprintln!(
        "heavy rim, not judged: {} of {} within {:.0} s",
        heavy.1,
        heavy.0,
        RELEASE_SETTLE_S + 1.0
    );
    assert!(bad.is_empty(), "not settled:\n{}", bad.join("\n"));
}

#[test]
fn let_go_after_a_caught_slide_the_wheel_settles() {
    let mut bad = Vec::new();
    for base in BASES {
        let tr = caught_slide(base, 6000);
        let backwards = tr.car.iter().any(|c| c.0 < -0.2);
        let (count, last, rms) = tr.swings(20.0);
        let (_, rest) = tr.settle(5.0);
        eprintln!(
            "rim {} kg.m2 friction {} N.m: {count} swing(s) after the lift, the last {last:.2} s after it; last second rate RMS {rms:.3} rad/s; rests at {rest:+.0} deg{}",
            base.inertia,
            base.coulomb,
            if backwards { "; the car spun and rolled backwards, not judged" } else { "" }
        );
        if backwards {
            if base.inertia < 0.03 {
                bad.push(format!(
                    "rim {} friction {}: the car spun",
                    base.inertia, base.coulomb
                ));
            }
            continue;
        }
        if count > CATCH_MAX_SWINGS || rms > 0.3 {
            bad.push(format!(
                "rim {} friction {}: {count} swings, still moving {rms:.2} rad/s",
                base.inertia, base.coulomb
            ));
        }
    }
    assert!(bad.is_empty(), "not settled:\n{}", bad.join("\n"));
}

#[test]
#[ignore]
fn trace_caught_slide() {
    for base in [CSL, BASES[1]] {
        let tr = caught_slide(base, 6000);
        for i in (0..tr.angle.len()).step_by(250) {
            eprintln!(
                "rim {} t+{:.2} {:+8.1} deg speed {:.1} slip {:+.0}",
                base.inertia,
                i as f64 * 0.001,
                tr.angle[i].to_degrees(),
                tr.car[i].0,
                tr.car[i].1
            );
        }
    }
}
