// SPDX-License-Identifier: Apache-2.0
//! Drift force feedback (D-166), through the linked left-right-left
//! transitions of Harrow (a figure-8's switches, driven by the computer in
//! the Kestrel RC with the Drift preset):
//!   - sign: the counter-steer pull points the way the driver counter-steers;
//!   - timing: at each switch the force at the wheel reverses within 150 ms,
//!     smoothed by the slew limit but not hidden;
//!   - the limit cue: past the front tyres' peak the steering torque is
//!     lighter by the preset's share;
//!   - off in every other preset.

mod common;

use common::*;
use qts_core::step::Simulation;
use qts_ffb::FfbPipeline;
use qts_sim::ai::{AiConfig, AiDriver};
use qts_sim::drivers::Driver;
use qts_sim::host::{ffb_input, rear_axle_slip};
use qts_sim::session::Session;

#[test]
fn the_drift_preset_pulls_toward_counter_steer_and_follows_switches() {
    let root = data();
    let preset = root.load_ffb("fanatec_csl_elite_drift").unwrap().value;
    let mut flat = preset.clone();
    flat.limit_lightening = 0.0;
    let mut s = Session::from_data(
        &root,
        "coupe_kestrel_rc",
        "harrow_drift_park",
        AiDriver::session_config(),
    )
    .unwrap();
    let mut ai = AiDriver::new(s.track(), AiConfig::drift(0.85)).unwrap();
    let mut p = FfbPipeline::new(preset.clone(), s.tick_rate_hz()).unwrap();
    let mut q = FfbPipeline::new(flat, s.tick_rate_hz()).unwrap();
    let dt = 1.0 / f64::from(s.tick_rate_hz());
    let (mut sliding, mut agree, mut steer_agree) = (0u32, 0u32, 0u32);
    let (mut light_n, mut light_ratio) = (0u32, 0.0f64);
    // Switches: from the moment the rear slip crosses zero to the moment the
    // force at the wheel takes the new side, counted when slides of more
    // than 15 degrees either side of the crossing make it a real switch.
    let mut last_slide: Option<f64> = None; // sign of the last big slide
    let mut prev_slip = 0.0f64;
    let mut crossing: Option<(f64, f64, Option<f64>)> = None; // (sign, time, lag)
    let mut lags: Vec<f64> = Vec::new();
    for tick in 0..240_000u32 {
        let t = f64::from(tick) * dt;
        let f = ai.frame(&s);
        s.step(&f);
        let input = ffb_input(&s, None);
        let a = p.step(&input);
        let b = q.step(&input);
        let slip = rear_axle_slip(&s);
        if slip != 0.0 && prev_slip != 0.0 && slip.signum() != prev_slip.signum() {
            crossing = Some((slip.signum(), t, None));
        }
        prev_slip = slip;
        if let Some((sign, at, lag)) = crossing.as_mut() {
            if lag.is_none() && a.output.signum() == *sign {
                *lag = Some(t - *at);
            }
        }
        if slip.abs() > 15f64.to_radians() {
            sliding += 1;
            agree += u32::from(a.drift_nm.signum() == slip.signum());
            steer_agree += u32::from(f.steer_f64().signum() == slip.signum());
            let sign = slip.signum();
            if let Some((csign, _, lag)) = crossing.take() {
                if last_slide == Some(-sign) && csign == sign {
                    lags.push(lag.unwrap_or(f64::INFINITY));
                }
            }
            last_slide = Some(sign);
        }
        if input.front_slip_rad > preset.limit_slip_start_rad + preset.limit_slip_range_rad
            && b.filtered_nm.abs() > 0.5
        {
            light_n += 1;
            light_ratio += a.filtered_nm / b.filtered_nm;
        }
    }
    let share = f64::from(agree) / f64::from(sliding.max(1));
    let steer_share = f64::from(steer_agree) / f64::from(sliding.max(1));
    lags.sort_by(f64::total_cmp);
    let worst = lags.last().copied().unwrap_or(f64::NAN);
    let median = lags.get(lags.len() / 2).copied().unwrap_or(f64::NAN);
    let light = light_ratio / f64::from(light_n.max(1));
    eprintln!(
        "sliding {sliding} ticks: pull agrees with the slip {:.1} %, the driver's steering {:.1} %; {} switches, wheel force followed in median {:.0} ms, worst {:.0} ms; past the fronts' peak ({light_n} ticks) steering torque x{light:.2}",
        100.0 * share,
        100.0 * steer_share,
        lags.len(),
        1000.0 * median,
        1000.0 * worst
    );
    assert!(sliding > 1000, "the computer hardly slid ({sliding} ticks)");
    assert!(
        share > 0.999,
        "the pull pointed the wrong way {:.2} % of the slide",
        100.0 * (1.0 - share)
    );
    // The driver counter-steers the way the pull points, most of the time.
    assert!(
        steer_share > 0.7,
        "the computer steered with the pull only {:.0} % of the slide",
        100.0 * steer_share
    );
    assert!(lags.len() >= 4, "only {} switches", lags.len());
    assert!(
        worst <= 0.15,
        "the wheel followed a switch in {worst:.3} s at worst"
    );
    assert!(
        light_n > 0 && (light - (1.0 - preset.limit_lightening)).abs() < 0.05,
        "lightening x{light:.2}"
    );
}

#[test]
fn drift_ffb_is_off_in_the_other_presets() {
    let root = data();
    for id in ["fanatec_csl_elite", "generic_wheel"] {
        let c = root.load_ffb(id).unwrap().value;
        assert_eq!(c.drift_counter_nm_per_rad, 0.0, "{id}");
        assert_eq!(c.limit_lightening, 0.0, "{id}");
    }
}
