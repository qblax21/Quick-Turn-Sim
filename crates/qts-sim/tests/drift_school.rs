// SPDX-License-Identifier: Apache-2.0
//! Drift school (D-169): each drill passes when its mark is met and not
//! before, and the hints follow the car's state.

mod common;

use common::*;
use qts_core::step::Simulation;
use qts_sim::ai::{AiConfig, AiDriver};
use qts_sim::drift_school::{Drill, DrillJudge, DrillSample};
use qts_sim::drivers::Driver;
use qts_sim::session::Session;

fn sample(slip: f64, throttle: f64, steer: f64, clutch: f64, speed: f64) -> DrillSample {
    DrillSample {
        slip_deg: slip,
        yaw_rate: 0.5,
        throttle,
        steer,
        clutch,
        speed,
    }
}

#[test]
fn the_donut_wants_ten_seconds_held() {
    let mut j = DrillJudge::new(Drill::Donut, 1000);
    // Too little angle: the hint asks for throttle.
    j.observe(&sample(8.0, 0.3, 0.2, 0.0, 10.0));
    assert!(
        j.state().hint.contains("More throttle"),
        "{}",
        j.state().hint
    );
    // Too much angle without counter-steer: the hint asks for it.
    j.observe(&sample(55.0, 0.8, -0.3, 0.0, 10.0));
    assert!(
        j.state().hint.contains("Counter-steer earlier"),
        "{}",
        j.state().hint
    );
    // 9 s held, a break, then 10 s held: passes only after the 10.
    for _ in 0..9000 {
        j.observe(&sample(30.0, 0.7, 0.4, 0.0, 10.0));
    }
    j.observe(&sample(5.0, 0.7, 0.4, 0.0, 10.0));
    assert!(!j.state().passed);
    for _ in 0..9999 {
        j.observe(&sample(30.0, 0.7, 0.4, 0.0, 10.0));
    }
    assert!(!j.state().passed, "passed before 10 s");
    j.observe(&sample(30.0, 0.7, 0.4, 0.0, 10.0));
    j.observe(&sample(30.0, 0.7, 0.4, 0.0, 10.0));
    assert!(j.state().passed);
}

#[test]
fn the_clutch_kick_wants_three_kicks_from_grip() {
    let mut j = DrillJudge::new(Drill::ClutchKick, 1000);
    let kick = |j: &mut DrillJudge| {
        for _ in 0..500 {
            j.observe(&sample(2.0, 0.9, 0.1, 0.0, 12.0));
        }
        for _ in 0..150 {
            j.observe(&sample(2.0, 0.9, 0.1, 1.0, 12.0));
        }
        for k in 0..500 {
            let slip = (2.0 + f64::from(k) * 0.08).min(30.0);
            j.observe(&sample(slip, 0.9, 0.3, 0.0, 12.0));
        }
    };
    kick(&mut j);
    kick(&mut j);
    assert!(
        !j.state().passed && j.state().status.starts_with("2 of 3"),
        "{}",
        j.state().status
    );
    // A kick from a slide does not count.
    for _ in 0..150 {
        j.observe(&sample(25.0, 0.9, 0.3, 1.0, 12.0));
    }
    for _ in 0..500 {
        j.observe(&sample(25.0, 0.9, 0.3, 0.0, 12.0));
    }
    assert!(!j.state().passed);
    kick(&mut j);
    assert!(j.state().passed);
}

/// The figure-8 judged on the computer's own drift laps of Harrow, whose
/// linked corners swing the slide from side to side.
#[test]
fn the_figure_eight_counts_real_switches() {
    let mut s = Session::from_data(
        &data(),
        "coupe_kestrel_rc",
        "harrow_drift_park",
        AiDriver::session_config(),
    )
    .unwrap();
    let mut ai = AiDriver::new(s.track(), AiConfig::drift(0.85)).unwrap();
    let mut j = DrillJudge::new(Drill::FigureEight, s.tick_rate_hz());
    let mut ticks = 0u32;
    while !j.state().passed && ticks < 300_000 {
        let f = ai.frame(&s);
        s.step(&f);
        j.observe(&DrillSample::of(&s));
        ticks += 1;
    }
    eprintln!(
        "figure-8 passed after {:.1} s: {}",
        f64::from(ticks) / 1000.0,
        j.state().status
    );
    assert!(j.state().passed, "{}", j.state().status);
}
