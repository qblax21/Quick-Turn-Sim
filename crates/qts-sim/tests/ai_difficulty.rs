// SPDX-License-Identifier: Apache-2.0
//! AI difficulty with human mistakes (D-168): at three settings of the
//! slider (a share of the player's best lap), the computer's lap lands
//! within 1 % of the target, making more mistakes the easier it is set;
//! the same seed makes the same lap.

mod common;

use common::*;
use qts_sim::championship::{difficulty, measure_lap_with, PaceTable};

#[test]
fn the_computer_laps_within_one_percent_of_its_target() {
    let root = data();
    let table = PaceTable::load(&root).unwrap();
    let (car, track) = ("hatch_tern_gt", "ridgeline_circuit");
    // A player's best a little slower than the computer's fastest steady
    // lap, as a quick player might drive.
    let best = 106.0;
    let mut made = Vec::new();
    for percent in [100.0, 104.0, 108.0] {
        let d = difficulty(&table, car, track, best, percent).unwrap();
        let lap = measure_lap_with(&root, car, track, d.pace, d.mistakes, 7)
            .unwrap()
            .expect("no clean lap");
        let off = lap / d.target_s - 1.0;
        eprintln!(
            "{percent:.0} %: target {:.3} s, pace {:.3}, mistakes {:.2}: lap {lap:.3} s ({:+.2} %)",
            d.target_s,
            d.pace,
            d.mistakes,
            100.0 * off
        );
        assert!(off.abs() <= 0.01, "{percent} %: {:+.2} %", 100.0 * off);
        made.push(d.mistakes);
    }
    assert!(
        made[0] < made[1] && made[1] < made[2],
        "mistakes should grow as the setting eases: {made:?}"
    );
    // Deterministic: the same seed, the same lap.
    let d = difficulty(&table, car, track, best, 108.0).unwrap();
    let a = measure_lap_with(&root, car, track, d.pace, d.mistakes, 7).unwrap();
    let b = measure_lap_with(&root, car, track, d.pace, d.mistakes, 7).unwrap();
    assert_eq!(a, b);
}
