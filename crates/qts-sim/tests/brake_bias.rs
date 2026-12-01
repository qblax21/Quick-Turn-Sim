// SPDX-License-Identifier: Apache-2.0
//! Brake bias from the cockpit (D-151): wheel-button presses move real brake
//! torque between the axles, within the garage's range, and a replay with
//! presses in it reproduces exactly.

mod common;

use common::*;
use qts_core::input::{buttons, InputFrame};
use qts_core::replay::{Replay, ReplayRecorder};
use qts_core::snapshot::{restore_bytes, snapshot_bytes, state_hash};
use qts_core::step::Simulation;
use qts_sim::session::BIAS_STEP;

fn press(s: &mut qts_sim::session::Session, button: u16, times: usize) {
    for _ in 0..times {
        let f = InputFrame {
            buttons: button,
            ..InputFrame::default()
        };
        s.step(&f);
        s.step(&InputFrame::default());
    }
}

/// Up to speed on the straight, then full brake for a second: the front
/// and rear brake torque at the end, and the distance covered braking.
fn brake_test(forward: usize, rearward: usize) -> (f64, f64, f64, f64) {
    let mut s = session("hatch_tern_gt", "test_track");
    press(&mut s, buttons::BIAS_FORWARD, forward);
    press(&mut s, buttons::BIAS_REARWARD, rearward);
    let bias = s.brake_bias_front_pct();
    while s.car().output().speed < 25.0 {
        s.step(&InputFrame::from_analog(0.0, 1.0, 0.0, 0.0, 0.0));
    }
    let x0 = s.car().state.pos.x;
    for _ in 0..100 {
        s.step(&InputFrame::from_analog(0.0, 0.0, 0.15, 0.0, 0.0));
    }
    let w = &s.car().output().wheels;
    let front = w[0].brake_torque + w[1].brake_torque;
    let rear = w[2].brake_torque + w[3].brake_torque;
    (bias, front, rear, s.car().state.pos.x - x0)
}

#[test]
fn presses_move_brake_torque_between_the_axles() {
    let (base, f0, r0, _) = brake_test(0, 0);
    let (fwd, f1, r1, _) = brake_test(10, 0);
    let (back, f2, r2, _) = brake_test(0, 10);
    eprintln!("bias {base:.1} -> front {f0:.0} rear {r0:.0} N m");
    eprintln!("bias {fwd:.1} -> front {f1:.0} rear {r1:.0} N m");
    eprintln!("bias {back:.1} -> front {f2:.0} rear {r2:.0} N m");
    assert!(
        (fwd - base - 1000.0 * BIAS_STEP).abs() < 1e-6,
        "{base} -> {fwd}"
    );
    assert!(
        (base - back - 1000.0 * BIAS_STEP).abs() < 1e-6,
        "{base} -> {back}"
    );
    // The split of the torque actually applied follows the bias (a light
    // pedal, so ABS does not act).
    let share = |f: f64, r: f64| 100.0 * f / (f + r);
    assert!((share(f0, r0) - base).abs() < 0.5, "{}", share(f0, r0));
    assert!((share(f1, r1) - fwd).abs() < 0.5, "{}", share(f1, r1));
    assert!((share(f2, r2) - back).abs() < 0.5, "{}", share(f2, r2));
}

#[test]
fn bias_stays_inside_the_garage_range() {
    let mut s = session("hatch_tern_gt", "test_track");
    press(&mut s, buttons::BIAS_REARWARD, 200);
    let lo = s.brake_bias_front_pct();
    press(&mut s, buttons::BIAS_FORWARD, 400);
    let hi = s.brake_bias_front_pct();
    // Steps count from the car's own split, so the end is within a step.
    assert!((50.0..50.0 + 100.0 * BIAS_STEP).contains(&lo), "{lo}");
    assert!(hi <= 85.0 + 1e-6 && hi > 85.0 - 100.0 * BIAS_STEP, "{hi}");
    // A held button is one press.
    let before = s.brake_bias_front_pct();
    let f = InputFrame {
        buttons: buttons::BIAS_REARWARD,
        ..InputFrame::default()
    };
    for _ in 0..500 {
        s.step(&f);
    }
    assert!((before - s.brake_bias_front_pct() - 100.0 * BIAS_STEP).abs() < 1e-6);
}

#[test]
fn bias_is_in_the_snapshot_and_replays_reproduce() {
    let mut s = session("hatch_tern_gt", "test_track");
    // Untouched, the snapshot is as before the bias existed.
    let plain = snapshot_bytes(&s);
    press(&mut s, buttons::BIAS_FORWARD, 3);
    let moved = snapshot_bytes(&s);
    assert_eq!(moved.len(), plain.len() + 4);
    let mut fresh = session("hatch_tern_gt", "test_track");
    restore_bytes(&mut fresh, &moved).unwrap();
    assert_eq!(fresh.brake_bias_front_pct(), s.brake_bias_front_pct());
    assert_eq!(state_hash(&fresh), state_hash(&s));

    // Record a run with presses in it, mid-braking too.
    let mut recorder = ReplayRecorder::start(s.replay_header(50), &s);
    for tick in 0..8000u32 {
        let mut f = if tick < 4000 {
            InputFrame::from_analog(0.0, 1.0, 0.0, 0.0, 0.0)
        } else {
            InputFrame::from_analog(0.0, 0.0, 0.8, 0.0, 0.0)
        };
        if tick % 700 == 100 {
            f.buttons = if tick < 5000 {
                buttons::BIAS_REARWARD
            } else {
                buttons::BIAS_FORWARD
            };
        }
        s.step(&f);
        recorder.record(f, &s);
    }
    let replay = Replay::from_bytes(&recorder.finish().to_bytes()).unwrap();
    let mut again = session("hatch_tern_gt", "test_track");
    let report = replay.verify(&mut again).unwrap();
    assert!(report.is_exact(), "{:?}", report.first_mismatch);
    assert_eq!(again.brake_bias_front_pct(), s.brake_bias_front_pct());
}
