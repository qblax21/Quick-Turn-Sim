// SPDX-License-Identifier: Apache-2.0
//! Force feedback at big slip angles (D-189).
//!
//! 1. The tyres' pneumatic trail against the published shape: largest at
//!    zero slip, falling to about zero near the slip angle of peak side
//!    force, and at most slightly negative beyond (Pacejka, Tire and
//!    Vehicle Dynamics, 3rd ed., sections 1.2 and 3.2; Milliken & Milliken,
//!    Race Car Vehicle Dynamics, chapter 2). The numbers that bound "about"
//!    and "slightly" are this project's GUESSES.
//! 2. The drift school's figure-8 (the computer's switches on Harrow, as
//!    the drill test drives it) on the CSL Elite Drift preset: the torque at
//!    the wheel by rear slip angle, which way it points, and how much of the
//!    time the output clips.
//! 3. Let go of the wheel in a slide on that preset: it snaps toward
//!    opposite lock without the output clipping. Settling after the catch
//!    is an open issue (the ignored test at the end).

mod common;

use common::*;
use qts_core::input::{InputFrame, AXIS_MAX};
use qts_core::step::Simulation;
use qts_ffb::{matched_steer, FfbPipeline};
use qts_sim::ai::{AiConfig, AiDriver};
use qts_sim::drift_school::{Drill, DrillJudge, DrillSample};
use qts_sim::drivers::Driver;
use qts_sim::host::{ffb_input, rear_axle_slip};
use qts_sim::session::{Session, SessionConfig};
use qts_tire::magic::{steady_state, Operating};
use qts_vehicle::Assists;

const PRESET: &str = "fanatec_csl_elite_drift";
/// The F4 meter's clipping test: the soft clip removed more than 2 % of
/// full scale.
const CLIP: f64 = 0.02;

#[test]
fn pneumatic_trail_falls_to_about_zero_past_the_side_force_peak() {
    let tarmac = data().load_surface("tarmac").unwrap().value;
    for id in [
        "summer_205_55r16",
        "summer_195_55r16",
        "performance_235_40r19",
    ] {
        let t = data().load_tire(id).unwrap().value;
        let fz = t.vertical.nominal_load_n;
        let at =
            |deg: f64| steady_state(&t, &tarmac, &Operating::simple(fz, 0.0, deg.to_radians()));
        let t0 = at(0.05).pneumatic_trail;
        let (mut fy_peak, mut a_peak) = (0.0f64, 0.0);
        let (mut mz_peak, mut a_mz) = (0.0f64, 0.0);
        let mut a_zero = f64::NAN;
        let mut most_negative = 0.0f64;
        let mut line = String::new();
        for i in 1..=450 {
            let deg = i as f64 * 0.1;
            let f = at(deg);
            if f.fy.abs() > fy_peak {
                (fy_peak, a_peak) = (f.fy.abs(), deg);
            }
            if f.mz.abs() > mz_peak {
                (mz_peak, a_mz) = (f.mz.abs(), deg);
            }
            if a_zero.is_nan() && f.pneumatic_trail <= 0.0 {
                a_zero = deg;
            }
            most_negative = most_negative.min(f.pneumatic_trail);
            if i % 50 == 0 {
                line += &format!(
                    " {deg:.0}°: {:.1} mm/{:.0} N·m;",
                    1000.0 * f.pneumatic_trail,
                    f.mz
                );
            }
        }
        eprintln!(
            "{id}: trail {:.1} mm at 0°, aligning moment peaks at {a_mz:.1}°, side force at {a_peak:.1}°, trail zero at {a_zero:.1}°, lowest {:.1} mm ({:.0} % of the start);{line}",
            1000.0 * t0,
            1000.0 * most_negative,
            100.0 * most_negative / t0
        );
        // Published shape: the moment peaks well before the side force.
        assert!(
            a_mz < a_peak,
            "{id}: Mz peaks at {a_mz}° after Fy at {a_peak}°"
        );
        // GUESS: the trail reaches zero between 0.8 and 3 times the peak's
        // slip angle, and stays above -30 % of its start past it.
        assert!(
            a_zero > 0.8 * a_peak && a_zero < 3.0 * a_peak,
            "{id}: trail zero at {a_zero}°, side-force peak at {a_peak}°"
        );
        assert!(
            most_negative > -0.3 * t0,
            "{id}: trail down to {most_negative} m"
        );
    }
}

#[test]
fn the_figure_eight_on_the_drift_preset_by_slip_angle() {
    let root = data();
    let preset = root.load_ffb(PRESET).unwrap().value;
    let mut s = Session::from_data(
        &root,
        "coupe_kestrel_rc",
        "harrow_drift_park",
        AiDriver::session_config(),
    )
    .unwrap();
    let mut ai = AiDriver::new(s.track(), AiConfig::drift(0.85)).unwrap();
    let mut p = FfbPipeline::new(preset.clone(), s.tick_rate_hz()).unwrap();
    let mut judge = DrillJudge::new(Drill::FigureEight, s.tick_rate_hz());
    // Bins of rear slip, degrees: ticks, toward counter-steer, clipped,
    // sum of |front slip| (deg), sum of |output|, sum of |column N·m|.
    let edges = [0.0, 10.0, 20.0, 30.0, 45.0, 180.0];
    let mut bins = vec![[0.0f64; 6]; edges.len() - 1];
    let (mut ticks, mut clipped, mut passed_at) = (0u32, 0u32, None);
    let mut peak_asked = 0.0f64;
    for tick in 0..180_000u32 {
        let f = ai.frame(&s);
        s.step(&f);
        let input = ffb_input(&s, None);
        let a = p.step(&input);
        judge.observe(&DrillSample::of(&s));
        judge.observe_ffb(a.clipped);
        if passed_at.is_none() && judge.state().passed {
            passed_at = Some(tick);
        }
        ticks += 1;
        clipped += u32::from(a.clipped > CLIP);
        peak_asked = peak_asked.max(a.requested.abs());
        let slip = rear_axle_slip(&s);
        let deg = slip.abs().to_degrees();
        let k = edges
            .windows(2)
            .position(|w| deg >= w[0] && deg < w[1])
            .unwrap();
        let b = &mut bins[k];
        b[0] += 1.0;
        // Toward counter-steer: the output turns the wheel the way the car
        // slides (D-166's sign: the pull agrees with the rear slip).
        b[1] += f64::from(u8::from(slip != 0.0 && a.output.signum() == slip.signum()));
        b[2] += f64::from(u8::from(a.clipped > CLIP));
        b[3] += input.front_slip_rad.abs().to_degrees();
        b[4] += a.output.abs();
        b[5] += a.filtered_nm.abs();
    }
    let share = 100.0 * f64::from(clipped) / f64::from(ticks);
    eprintln!(
        "figure-8 {} after {:.1} s; {:.0} s driven on {PRESET}: clipped {share:.2} % of the time (drill {:.2} %), peak asked {:.2} of full scale",
        if passed_at.is_some() { "passed" } else { "NOT passed" },
        f64::from(passed_at.unwrap_or(ticks)) / 1000.0,
        f64::from(ticks) / 1000.0,
        judge.state().ffb_clip_percent,
        peak_asked
    );
    for (w, b) in edges.windows(2).zip(&bins) {
        let n = b[0].max(1.0);
        eprintln!(
            "  rear slip {:>3.0}-{:<3.0}°: {:>6} ticks, toward counter-steer {:5.1} %, clipped {:5.2} %, front slip {:4.1}°, output {:.2} of full, column {:.1} N·m",
            w[0], w[1], b[0], 100.0 * b[1] / n, 100.0 * b[2] / n, b[3] / n, b[4] / n, b[5] / n
        );
    }
    assert!(passed_at.is_some(), "{}", judge.state().status);
    assert!((judge.state().ffb_clip_percent - share).abs() < 1e-9);
    // Past 20 degrees of rear slip the wheel is pushed toward counter-steer
    // nearly all the time.
    for (w, b) in edges.windows(2).zip(&bins).skip(2) {
        if b[0] > 500.0 {
            assert!(
                b[1] / b[0] > 0.9,
                "rear slip {}-{}°: toward counter-steer only {:.0} %",
                w[0],
                w[1],
                100.0 * b[1] / b[0]
            );
        }
    }
    // D-189: the CSL Elite Drift preset clips under 2 % of a figure-8.
    assert!(share < 2.0, "clipped {share:.2} % of the figure-8");
}

/// Let go of the rim in a slide, on the drift preset, the base at 1080°;
/// the throttle holds the slide for 2 s, then lifts.
/// Returns (seconds to a third of opposite lock, rim rate RMS over the last
/// second, rad/s, share of ticks clipped after letting go, final rim
/// angle as a fraction of the car's lock, body slip at the end, degrees).
const LIFT_MS: u32 = 2000;

fn let_go(rim_inertia: f64) -> (f64, f64, f64, f64, f64) {
    let_go_damped(rim_inertia, None, 0.0)
}

fn let_go_damped(
    rim_inertia: f64,
    damping: Option<f64>,
    base_friction_nm: f64,
) -> (f64, f64, f64, f64, f64) {
    let config = SessionConfig {
        assists: Assists {
            auto_clutch: true,
            auto_shift: false,
            traction_control: false,
            engine_damage: false,
        },
        ..SessionConfig::default()
    };
    let mut s = Session::from_data(&data(), "coupe_kestrel_rc", "test_track", config).unwrap();
    let (x, y, h) = s.track().spawn();
    s.car_mut().place(x, y, h, 0.0);
    s.car_mut().set_forward_speed(14.0);
    let lock = s.car().params().steering.max_wheel_angle_rad;
    let ratio = s.car().params().steering.ratio;
    let mut cfg = data().load_ffb(PRESET).unwrap().value;
    let rotation = 1080_f64.to_radians();
    cfg.device_rotation_rad = rotation;
    if let Some(d) = damping {
        cfg.damping_nm_s_per_rad = d;
    }
    let peak = cfg.device_max_torque_nm;
    let mut pipeline = FfbPipeline::new(cfg.clone(), s.tick_rate_hz()).unwrap();
    let frame = |steer: f64, throttle: f64| {
        let mut f = InputFrame::from_analog(0.0, throttle, 0.0, 0.0, 0.0);
        f.steer = (steer.clamp(-1.0, 1.0) * f64::from(AXIS_MAX)).round() as i16;
        f.gear_request = 2;
        f
    };
    for _ in 0..800 {
        s.step(&frame(0.0, 0.2));
    }
    let turn_in = 15_f64.to_radians() * ratio;
    for _ in 0..500 {
        s.step(&frame(turn_in / lock, 1.0));
        pipeline.step(&ffb_input(&s, Some(turn_in)));
    }
    let step = rotation / 65536.0;
    let (mut angle, mut rate) = (turn_in, 0.0f64);
    let mut late = std::collections::VecDeque::from(vec![0.0; 4]);
    let (mut to_counter, mut clipped, mut sq) = (f64::INFINITY, 0u32, 0.0f64);
    let ms = 6000u32;
    let mut slip = 0.0;
    for t in 0..ms {
        let read = (angle / step).round() * step;
        let v = s.car().output().vel_body;
        slip = v[1].atan2(v[0].abs().max(0.5)).to_degrees();
        // Throttle held to keep the slide for LIFT_MS, then lifted, as a
        // driver catching it would (the D-124 weave test does the same).
        let throttle = if t < LIFT_MS {
            (0.6 + 0.03 * (25.0 - slip.abs())).clamp(0.1, 1.0)
        } else {
            0.0
        };
        s.step(&frame(
            matched_steer(read / (0.5 * rotation), rotation, lock),
            throttle,
        ));
        let sample = pipeline.step(&ffb_input(&s, Some(read)));
        clipped += u32::from(sample.clipped > CLIP);
        late.push_back(f64::from(sample.device_command(&cfg)) * peak);
        let moved = rate + late.pop_front().unwrap() / rim_inertia * 0.001;
        let slow = base_friction_nm / rim_inertia * 0.001;
        rate = if moved.abs() <= slow {
            0.0
        } else {
            moved - slow * moved.signum()
        };
        angle += rate * 0.001;
        if to_counter.is_infinite() && angle / lock < -1.0 / 3.0 {
            to_counter = f64::from(t) * 0.001;
        }
        if t >= ms - 1000 {
            sq += rate * rate;
        }
    }
    (
        to_counter,
        (sq / 1000.0).sqrt(),
        f64::from(clipped) / f64::from(ms),
        angle / lock,
        slip,
    )
}

#[test]
fn let_go_on_the_drift_preset_the_wheel_snaps_to_counter_steer_without_clipping() {
    // Rim inertia as the D-116 test: 0.02 kg.m2 estimated, 0.05 heavier;
    // both unverified.
    for j in [0.02, 0.05] {
        let (to_counter, settle, clip, end, slip) = let_go(j);
        eprintln!(
            "rim {j} kg.m2 on {PRESET}: a third of opposite lock after {to_counter:.2} s; last second rim rate RMS {settle:.3} rad/s; ends at {end:+.2} of lock, body slip {slip:+.0}°; clipped {:.1} % of the 6 s",
            100.0 * clip
        );
        assert!(
            to_counter < 0.6,
            "rim {j}: opposite lock after {to_counter:.2} s"
        );
        // Settling: see the test below (D-191).
        let _ = settle;
        assert!(
            clip < 0.02,
            "rim {j}: clipped {:.1} % after letting go",
            100.0 * clip
        );
    }
}

/// After the snap and a lift the free rim settles (D-191; open at D-189).
/// Swept over FFB damping (the preset's 0.03, and 0.15) and base friction
/// (0, 0.1, 0.2 N.m, a guess: the base's friction is not published), both
/// rims. Asserted for the light rim at the preset's damping: rim rate RMS
/// over the last second under 0.5 rad/s at every friction (measured at
/// D-191: 0.015, 0.001, 0.005). Not asserted, and printed: the heavy rim
/// (0.7 to 4.8 rad/s) and FFB damping 0.15, which makes it worse (0.3 to
/// 3.7 rad/s with the light rim): damping in the force feedback acts a few
/// milliseconds late, on a filtered speed.
#[test]
fn hands_off_the_rim_settles_after_the_catch() {
    let mut worst = 0.0f64;
    for f in [0.0, 0.1, 0.2] {
        for d in [0.03, 0.15] {
            for j in [0.02, 0.05] {
                let (a, b, c, e, g) = let_go_damped(j, Some(d), f);
                eprintln!("friction {f} damping {d} rim {j}: counter {a:.2} s, settle {b:.3}, clip {:.1} %, end {e:+.2}, slip {g:+.0}", 100.0 * c);
                if j < 0.03 && d < 0.05 {
                    worst = worst.max(b);
                }
            }
        }
    }
    assert!(
        worst < 0.5,
        "the light rim still moves at up to {worst:.2} rad/s RMS"
    );
}
