// SPDX-License-Identifier: Apache-2.0
//! The offline championship (D-139): the race judge times two cars from
//! the start, and the measured pace table gives the computer a pace that
//! drives the lap time asked for.

mod common;

use common::*;
use qts_core::step::Simulation;
use qts_sim::ai::{AiConfig, AiDriver};
use qts_sim::championship::{measure_lap, PaceTable, RaceJudge, Winner};
use qts_sim::drivers::Driver;
use qts_sim::session::Session;

/// Two computer cars race two laps of Harrow side by side, the way the
/// game's race opponent runs: the faster pace wins, both get two laps and
/// race times, and the judge ends the race once both are home.
#[test]
fn the_faster_car_wins_a_two_lap_race() {
    let root = data();
    let mk = |pace: f64| {
        let s = Session::from_data(
            &root,
            "hatch_tern_gt",
            "harrow_drift_park",
            AiDriver::session_config(),
        )
        .unwrap();
        let ai = AiDriver::new(s.track(), AiConfig::grip(pace)).unwrap();
        (s, ai)
    };
    let (mut fast, mut fast_ai) = mk(0.9);
    let (mut slow, mut slow_ai) = mk(0.6);
    // The "player" is the slow car here.
    let mut judge = RaceJudge::new(2);
    let rate = f64::from(fast.tick_rate_hz());
    let mut t = 0.0;
    while !judge.state().finished && t < 400.0 {
        let f = slow_ai.frame(&slow);
        slow.step(&f);
        let f = fast_ai.frame(&fast);
        fast.step(&f);
        judge.observe(&slow, &fast);
        t += 1.0 / rate;
    }
    let st = judge.state();
    eprintln!("{st:?}");
    assert!(st.finished, "not finished after {t:.0} s");
    assert_eq!(st.winner, Some(Winner::Computer));
    assert_eq!(st.player_laps.len(), 2);
    assert_eq!(st.computer_laps.len(), 2);
    let (p, c) = (st.player_time.unwrap(), st.computer_time.unwrap());
    assert!(c < p, "computer {c:.1} s, player {p:.1} s");
    // Race time is the sum of the laps when no lap broke the limits.
    if st.computer_invalid == 0 {
        assert!((st.computer_laps.iter().sum::<f64>() - c).abs() < 0.01);
    }
}

/// A target lap time between two measured points of the committed table:
/// the computer, driven at the pace the table gives, laps within 1.5 s of
/// the target. (The full report is `qts-sim pace-check`.)
#[test]
fn the_pace_table_drives_the_lap_asked_for() {
    let root = data();
    let table = PaceTable::load(&root).unwrap();
    let (car, track) = ("hatch_tern_gt", "ridgeline_circuit");
    let a = table.lap_at(car, track, 0.70).unwrap();
    let b = table.lap_at(car, track, 0.75).unwrap();
    let target = 0.5 * (a + b);
    let fit = table.pace_for(car, track, target).unwrap();
    assert!(!fit.clamped);
    let lap = measure_lap(&root, car, track, fit.pace)
        .unwrap()
        .expect("no clean lap");
    eprintln!(
        "target {target:.3} s, pace {:.3}, drove {lap:.3} s",
        fit.pace
    );
    assert!(
        (lap - target).abs() < 1.5,
        "target {target:.3} s, drove {lap:.3} s"
    );
}
