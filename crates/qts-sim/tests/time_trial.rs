// SPDX-License-Identifier: Apache-2.0
//! Verified time trial (D-167): a counted lap is kept as a compact record;
//! re-simulating it headless gives the same hashes and lap time, and a
//! record with one input or its time changed is rejected.

mod common;

use common::*;
use qts_core::input::InputFrame;
use qts_core::step::Simulation;
use qts_sim::ai::{AiConfig, AiDriver};
use qts_sim::drivers::Driver;
use qts_sim::session::Session;
use qts_sim::time_trial::{board, verify, TrialKeeper, TrialRecord};

/// The computer drives an out lap and a counted lap of Ridgeline; with
/// `ramp_ticks` > 1 its inputs arrive that often and are ramped between,
/// as a player's arrive at the frame rate and the host spreads them.
fn lap(ramp_ticks: u32, dir: &std::path::Path) -> TrialRecord {
    let _ = std::fs::remove_dir_all(dir);
    let mut s = Session::from_data(
        &data(),
        "hatch_tern_gt",
        "ridgeline_circuit",
        AiDriver::session_config(),
    )
    .unwrap();
    let mut ai = AiDriver::new(s.track(), AiConfig::grip(0.8)).unwrap();
    let mut keeper = TrialKeeper::new(&s, Some(dir));
    let (mut from, mut to) = (InputFrame::default(), InputFrame::default());
    let mix =
        |a: i16, b: i16, k: f64| (f64::from(a) + (f64::from(b) - f64::from(a)) * k).round() as i16;
    while s.timing().runs < 2 && s.tick() < 400_000 {
        let k = (s.tick() % u64::from(ramp_ticks)) as u32;
        if k == 0 {
            from = to;
            to = ai.frame(&s);
        }
        let f = if ramp_ticks <= 1 {
            to
        } else {
            let w = f64::from(k + 1) / f64::from(ramp_ticks);
            InputFrame {
                steer: mix(from.steer, to.steer, w),
                throttle: mix(from.throttle, to.throttle, w),
                brake: mix(from.brake, to.brake, w),
                clutch: mix(from.clutch, to.clutch, w),
                handbrake: mix(from.handbrake, to.handbrake, w),
                ..to
            }
        };
        s.step(&f);
        keeper.observe(&s, f, true);
    }
    let folder = dir.join("hatch_tern_gt__ridgeline_circuit");
    let entries = board(&folder);
    assert!(!entries.is_empty(), "no record saved");
    TrialRecord::from_bytes(&std::fs::read(&entries[0].path).unwrap()).unwrap()
}

#[test]
fn a_lap_record_verifies_and_tampering_is_rejected() {
    let root = data();
    let base = std::env::temp_dir().join("qts_time_trial");
    let rec = lap(16, &base.join("ramped"));
    let bytes = rec.to_bytes().len();
    let ok = verify(&root, &rec).expect("the record did not verify");
    eprintln!(
        "ramped inputs (60 Hz, ramped between): lap {:.3} s, {} ticks, {bytes} bytes, {} checkpoints",
        rec.lap_s(),
        rec.replay.frames.len(),
        ok.checkpoints
    );
    assert!(bytes < 50 * 1024, "{bytes} bytes");
    assert_eq!(TrialRecord::from_bytes(&rec.to_bytes()).unwrap(), rec);

    // One input changed, a little, half way: the hashes give it away.
    let mut edited = rec.clone();
    let mid = edited.replay.frames.len() / 2;
    edited.replay.frames[mid].steer = edited.replay.frames[mid].steer.saturating_add(200);
    let e = verify(&root, &edited).expect_err("an edited input was accepted");
    eprintln!("edited input: {e}");
    // A time typed in: the re-simulated lap is not that long.
    let mut faster = rec.clone();
    faster.lap_ticks -= 500;
    let e = verify(&root, &faster).expect_err("an edited time was accepted");
    eprintln!("edited time: {e}");

    // The computer's own inputs, different every tick: the worst case.
    let raw = lap(1, &base.join("raw"));
    eprintln!("inputs changing every tick: {} bytes", raw.to_bytes().len());
    let _ = std::fs::remove_dir_all(&base);
}
