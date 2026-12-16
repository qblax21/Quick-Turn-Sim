// SPDX-License-Identifier: Apache-2.0
//! The Kestrel RC's drift setup sheet (D-197): every range sits inside the
//! garage's and carries a source, and each preset moves the steady drift
//! angle the way the sheet says it does.
//!
//! The steady drift: a flat tarmac circle of 20 m radius, held by a test
//! driver that steers like the computer drift driver (front wheels along
//! the front axle's own travel, plus the front slip angle the circle's
//! yaw rate asks for) at a fixed throttle. With the throttle fixed the
//! slide settles where the setup puts it; its body slip angle, averaged
//! over the last 8 s of 20 s sliding, is the steady drift angle.

mod common;

use common::*;
use qts_core::input::InputFrame;
use qts_core::math::fm;
use qts_core::step::Simulation;
use qts_sim::drift_sheet::{DriftSheet, Expect};
use qts_sim::session::{Session, SessionAssets, SessionConfig};
use qts_sim::setup::{safe_drift_baseline, Setup};
use qts_sim::track::Track;
use qts_tire::params::SurfaceParams;

const CAR: &str = "coupe_kestrel_rc";
const RADIUS: f64 = 20.0;
/// Speed held on the circle, m/s (36 km/h, second gear).
const SPEED: f64 = 36.0 / 3.6;
const GEAR: i8 = 2;
/// A change of steady angle smaller than this counts as none, degrees.
/// The run is deterministic, so this is not noise: half the smallest
/// effect of a preset that should move the angle (D-197).
const MOVE_DEG: f64 = 0.05;
const KP: f64 = 0.025;
const KI: f64 = 0.04;
const KD: f64 = 0.006;

fn sheet() -> DriftSheet {
    DriftSheet::load(data().path(), CAR)
        .unwrap()
        .expect("no drift sheet")
}

#[test]
fn the_sheet_sits_inside_the_garage_and_cites_every_range() {
    let root = data();
    let assets = SessionAssets::load(&root, CAR, "test_track").unwrap();
    let sheet = sheet();
    sheet
        .check(&assets.car, &assets.tire_front, &assets.tire_rear)
        .unwrap();
    // Everything the request names is on the sheet.
    for key in [
        "front.camber_deg",
        "front.caster_deg",
        "front.toe_deg",
        "steering.ackermann_pct",
        "diff.preload_nm",
        "diff.mode",
        "front.pressure_kpa",
        "rear.pressure_kpa",
        "front.spring_n_per_mm",
        "rear.spring_n_per_mm",
        "front.bump_n_s_per_m",
    ] {
        assert!(sheet.items.iter().any(|i| i.key == key), "{key} missing");
    }
    // Each preset applies cleanly over the baseline.
    let base = safe_drift_baseline(root.path(), CAR).unwrap().unwrap();
    for p in &sheet.presets {
        let s = sheet.preset_setup(&base, p);
        let (mut car, mut tf, mut tr) = (
            assets.car.clone(),
            assets.tire_front.clone(),
            assets.tire_rear.clone(),
        );
        s.apply(&mut car, &mut tf, &mut tr)
            .unwrap_or_else(|e| panic!("{}: {e}", p.name));
    }
}

/// Caster and Ackermann reach the car: trail follows the caster.
#[test]
fn caster_and_ackermann_reach_the_steering() {
    let root = data();
    let assets = SessionAssets::load(&root, CAR, "test_track").unwrap();
    let mut s = Setup::default();
    s.values.insert("front.caster_deg".into(), 4.0);
    s.values.insert("steering.ackermann_pct".into(), 60.0);
    let (mut car, mut tf, mut tr) = (
        assets.car.clone(),
        assets.tire_front.clone(),
        assets.tire_rear.clone(),
    );
    s.apply(&mut car, &mut tf, &mut tr).unwrap();
    assert!((car.steering.caster_rad.to_degrees() - 4.0).abs() < 1e-9);
    assert!((car.steering.ackermann_fraction - 0.6).abs() < 1e-9);
    let ratio = fm::tan(4f64.to_radians()) / fm::tan(assets.car.steering.caster_rad);
    assert!(
        (car.steering.mechanical_trail_m - assets.car.steering.mechanical_trail_m * ratio).abs()
            < 1e-9
    );
}

/// A session on flat tarmac with `setup`.
fn flat(setup: &Setup) -> Session {
    let root = data();
    let mut assets = SessionAssets::load(&root, CAR, "test_track")
        .unwrap()
        .with_setup(setup)
        .unwrap();
    let (mut def, _) = root.load_track("test_track").unwrap();
    def.default_surface = "tarmac".into();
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
        assists: qts_vehicle::Assists {
            auto_clutch: true,
            auto_shift: false,
            traction_control: false,
            engine_damage: false,
        },
        ..Default::default()
    };
    let mut s = Session::new(assets, config).unwrap();
    s.car_mut().place(0.0, 0.0, 0.0, 0.0);
    s.car_mut().set_forward_speed(9.0);
    s
}

#[derive(Debug, Clone, Copy)]
struct Hold {
    /// Body slip held, degrees (should sit at the target).
    angle_deg: f64,
    /// Throttle it took, 0 to 1 (printed for D-197).
    #[allow(dead_code)]
    throttle: f64,
    /// Brake that held the speed, 0 to 1 (printed for D-197).
    #[allow(dead_code)]
    brake: f64,
    /// Mean rear slip ratio: how fast the rears spin over the road.
    kappa: f64,
    speed_kmh: f64,
    radius_m: f64,
}

/// Holds a drift of `target` degrees on the circle with `setup`, using the
/// computer drift driver's control law (D-126): steering puts the front
/// wheels along the front axle's travel plus the front slip the yaw rate
/// needs, the yaw rate being the circle's plus a turn toward the angle;
/// throttle sets the slide, with an integral. Averages over the last 8 s
/// of 20 s sliding.
fn hold(setup: &Setup, target: f64) -> Hold {
    let mut s = flat(setup);
    let p = s.car().params().clone();
    let max_road = p.steering.max_wheel_angle_rad / p.steering.ratio;
    let a = p.body.cg_to_front_axle_m;
    let rate = f64::from(s.tick_rate_hz());
    let center = [0.0, RADIUS];
    let (grip_s, kick_s, slide_s, avg_s) = (3.0, 0.35, 40.0, 12.0);
    let total = ((grip_s + slide_s) * rate) as u64;
    let (mut sum_slip, mut sum_thr, mut sum_v, mut sum_r, mut n) = (0.0, 0.0, 0.0, 0.0, 0.0);
    let (mut hold_i, mut prev_bs, mut bs_rate) = (0.0f64, 0.0f64, 0.0f64);
    let (mut brake_i, mut sum_brake, mut sum_kappa) = (0.0f64, 0.0, 0.0);
    for i in 0..total {
        let t = i as f64 / rate;
        let st = &s.car().state;
        let o = s.car().output();
        let heading = st.rot.yaw();
        let (dx, dy) = (st.pos.x - center[0], st.pos.y - center[1]);
        let v = o.vel_body;
        let speed = o.speed;
        let slip = fm::atan2(v[1], v[0].abs().max(0.5));
        // The right way round for this left-hand circle: positive.
        let bs = -slip.to_degrees();
        bs_rate += 0.02 * ((bs - prev_bs) * rate - bs_rate);
        prev_bs = bs;
        let dist = dx.hypot(dy);
        let tangent = fm::atan2(dy, dx) + std::f64::consts::FRAC_PI_2;
        let mut err = tangent - (heading + slip);
        while err > std::f64::consts::PI {
            err -= std::f64::consts::TAU;
        }
        while err < -std::f64::consts::PI {
            err += std::f64::consts::TAU;
        }
        err += (0.15 * (dist - RADIUS)).atan();
        let sliding = t >= grip_s;
        let want_yaw = speed / RADIUS
            + 1.0 * err
            + if sliding {
                (target - bs).clamp(-15.0, 15.0).to_radians()
            } else {
                0.0
            };
        let beta_f = fm::atan2(v[1] + a * o.yaw_rate, v[0].abs().max(0.5));
        let alpha = (0.35 * (want_yaw - o.yaw_rate)).clamp(-0.2, 0.2);
        let steer = ((beta_f + alpha) / max_road).clamp(-1.0, 1.0);
        let (throttle, handbrake, clutch) = if !sliding {
            ((0.3 + 0.2 * (SPEED - speed)).clamp(0.0, 1.0), 0.0, 0.0)
        } else if t < grip_s + kick_s {
            (0.35, 1.0, 1.0)
        } else {
            let e = target - bs;
            hold_i = (hold_i + KI * e / rate).clamp(-0.3, 0.3);
            let thr = (0.45 + KP * e + hold_i - KD * bs_rate.clamp(-80.0, 80.0)).clamp(0.0, 1.0);
            let thr = if e < -10.0 { thr.min(0.15) } else { thr };
            (thr, 0.0, 0.0)
        };
        // Left foot on the brake when well over the speed, as the drift AI.
        let brake = if sliding && t > grip_s + 1.2 {
            let over = speed - SPEED;
            brake_i = (brake_i + 0.05 * over / rate).clamp(0.0, 0.3);
            (0.1 * over + brake_i).clamp(0.0, 0.4)
        } else {
            0.0
        };
        let kappa = 0.5 * (o.wheels[2].slip_ratio + o.wheels[3].slip_ratio);
        let mut frame = InputFrame::from_analog(steer, throttle, brake, clutch, handbrake);
        frame.gear_request = GEAR;
        s.step(&frame);
        if t > grip_s + slide_s - avg_s {
            sum_slip += bs;
            sum_thr += throttle;
            sum_brake += brake;
            sum_kappa += kappa;
            sum_v += speed;
            sum_r += dist;
            n += 1.0;
        }
    }
    Hold {
        angle_deg: sum_slip / n,
        throttle: sum_thr / n,
        brake: sum_brake / n,
        kappa: sum_kappa / n,
        speed_kmh: 3.6 * sum_v / n,
        radius_m: sum_r / n,
    }
}

/// In a steady drift on a given circle at a given speed, the rear wheels'
/// spin over the road (their slip ratio) is what sets the angle: it is the
/// driver's input in the steady-drift equations (Hindiyeh and Gerdes 2014,
/// "A controller framework for autonomous drifting", ASME JDSMC 136(5)),
/// and it grows with the angle. So each preset holds 25 degrees on the
/// same 20 m circle at the same 36 km/h, and the rear spin it takes is
/// compared with the baseline's: a preset that holds 25 degrees on less
/// spin would sit at more angle on the baseline's spin. The baseline held
/// at 20 and 30 degrees turns the difference into degrees.
#[test]
fn each_preset_moves_the_steady_drift_angle_the_way_it_says() {
    let root = data();
    let sheet = sheet();
    let base = safe_drift_baseline(root.path(), CAR).unwrap().unwrap();
    let [lo, mid, hi] = [20.0, 25.0, 30.0].map(|a| hold(&base, a));
    for (target, h) in [(20.0, lo), (25.0, mid), (30.0, hi)] {
        println!("baseline at {target} deg: {h:?}");
        assert!(
            (h.angle_deg - target).abs() < 2.0
                && (h.radius_m - RADIUS).abs() < 2.0
                && (h.speed_kmh - 3.6 * SPEED).abs() < 1.0,
            "the test driver did not hold the drift: {h:?}"
        );
    }
    // Rear slip ratio per degree of steady angle, about 25 degrees.
    let slope = (hi.kappa - lo.kappa) / (hi.angle_deg - lo.angle_deg);
    println!("rear slip per degree: {slope:.4}");
    assert!(
        slope > 0.01,
        "more angle should take more rear spin: {slope}"
    );
    let mut wrong = Vec::new();
    for p in &sheet.presets {
        let h = hold(&sheet.preset_setup(&base, p), 25.0);
        assert!(
            (h.angle_deg - 25.0).abs() < 2.0
                && (h.radius_m - RADIUS).abs() < 2.0
                && (h.speed_kmh - 3.6 * SPEED).abs() < 1.0,
            "{}: the test driver did not hold the drift: {h:?}",
            p.name
        );
        // Degrees more (or less) on the baseline's rear spin.
        let delta = (mid.kappa - h.kappa) / slope + (h.angle_deg - mid.angle_deg);
        println!(
            "{}: {h:?}; steady angle on the baseline's rear spin {delta:+.2} deg",
            p.name
        );
        let ok = match p.expect {
            Expect::More => delta > MOVE_DEG,
            Expect::Less => delta < -MOVE_DEG,
            Expect::Same => delta.abs() < MOVE_DEG,
        };
        if !ok {
            wrong.push(format!("{} ({:?}): {delta:+.2} deg", p.name, p.expect));
        }
    }
    assert!(wrong.is_empty(), "wrong direction:\n{}", wrong.join("\n"));
}
