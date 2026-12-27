// SPDX-License-Identifier: Apache-2.0
//! Practice save points (D-202): restoring puts the car back exactly,
//! tyre temperatures and wear included; the clock and the session's tallies
//! run on; the run in progress does not count; a replay recorded from the
//! restored state verifies; and once restored, a session keeps no
//! time-trial record or ghost.

mod common;

use common::*;
use qts_core::input::InputFrame;
use qts_core::replay::ReplayRecorder;
use qts_core::snapshot::state_hash;
use qts_core::step::Simulation;
use qts_sim::ai::{AiConfig, AiDriver};
use qts_sim::drivers::Driver;
use qts_sim::host::{HostCommand, HostOptions, SteppedHost};
use qts_sim::session::Session;

fn ridgeline() -> Session {
    Session::from_data(
        &data(),
        "hatch_tern_gt",
        "ridgeline_circuit",
        AiDriver::session_config(),
    )
    .unwrap()
}

/// Tyre surface temperature and wear, all four corners.
fn tyres(s: &Session) -> [(f64, f64); 4] {
    std::array::from_fn(|i| {
        let t = &s.car().state.tires[i];
        (t.thermal.surface_c, t.wear)
    })
}

fn drive(s: &mut Session, ai: &mut AiDriver, ticks: u64) {
    for _ in 0..ticks {
        let f = ai.frame(s);
        s.step(&f);
    }
}

#[test]
fn restore_puts_the_car_back_and_the_clock_runs_on() {
    let mut s = ridgeline();
    let mut ai = AiDriver::new(s.track(), AiConfig::grip(0.8)).unwrap();
    // Into the first timed lap, tyres warming.
    while !s.timing().running && s.tick() < 60_000 {
        drive(&mut s, &mut ai, 1);
    }
    drive(&mut s, &mut ai, 20_000);
    assert!(s.timing().running, "not on a timed lap");
    let point = s.save_point();
    let at_point = (
        s.car().state.pos,
        tyres(&s),
        s.tick() - s.timing().start_tick,
    );
    let hash_at_point = state_hash(&s);

    // Further on: the tyres heat and wear more.
    drive(&mut s, &mut ai, 15_000);
    let later = tyres(&s);
    let tick_before = s.tick();
    let runs_before = (
        s.timing().runs,
        s.timing().invalid_runs,
        s.timing().best_ticks,
    );
    assert!(
        (0..4).any(|i| later[i].1 > at_point.1[i].1),
        "wear did not move: {later:?} vs {:?}",
        at_point.1
    );

    s.restore_point(&point).unwrap();
    // The car and its tyres exactly as they were.
    assert_eq!(s.car().state.pos, at_point.0);
    assert_eq!(tyres(&s), at_point.1);
    eprintln!(
        "tyres at the point {:?}, later {:?}, restored {:?}",
        at_point.1,
        later,
        tyres(&s)
    );
    // The clock runs on; the run keeps the time it had at the point.
    assert_eq!(s.tick(), tick_before);
    assert_eq!(s.tick() - s.timing().start_tick, at_point.2);
    // The tallies stay; the restored run will not count.
    let t = s.timing();
    assert_eq!((t.runs, t.invalid_runs, t.best_ticks), runs_before);
    assert!(t.limits_broken, "the restored run should not count");
    assert_ne!(
        state_hash(&s),
        hash_at_point,
        "the clock and the flag differ"
    );

    // The rest of that run finishes as invalid, and adds no time.
    let invalid = t.invalid_runs;
    let runs = t.runs;
    while s.timing().running && s.tick() < tick_before + 200_000 {
        drive(&mut s, &mut ai, 1);
    }
    assert_eq!(s.timing().invalid_runs, invalid + 1);
    assert_eq!(s.timing().runs, runs);

    // A point from later in the session than now (another session's)
    // and a damaged one are refused, leaving the session as it was.
    let now = state_hash(&s);
    let mut future = ridgeline();
    for _ in 0..(s.tick() + 10) {
        future.step(&InputFrame::default());
    }
    assert!(s.restore_point(&future.save_point()).is_err());
    assert!(s.restore_point(&point[..point.len() / 2]).is_err());
    assert_eq!(state_hash(&s), now);
}

#[test]
fn restoring_is_exact_and_a_replay_from_it_verifies() {
    let mut s = ridgeline();
    let mut ai = AiDriver::new(s.track(), AiConfig::grip(0.8)).unwrap();
    drive(&mut s, &mut ai, 25_000);
    let point = s.save_point();
    // The same inputs from the same restored point give the same states.
    let frames: Vec<InputFrame> = {
        // A session younger than the point refuses it: age it first.
        let mut probe = ridgeline();
        for _ in 0..30_000 {
            probe.step(&InputFrame::default());
        }
        probe.restore_point(&point).unwrap();
        let mut ai2 = AiDriver::new(probe.track(), AiConfig::grip(0.8)).unwrap();
        (0..5_000)
            .map(|_| {
                let f = ai2.frame(&probe);
                probe.step(&f);
                f
            })
            .collect()
    };
    drive(&mut s, &mut ai, 3_000);
    let mut ends = Vec::new();
    for _ in 0..2 {
        s.restore_point(&point).unwrap();
        let mut rec = ReplayRecorder::start(s.replay_header(100), &s);
        for f in &frames {
            s.step(f);
            rec.record(*f, &s);
        }
        ends.push((s.car().state.pos, tyres(&s)));
        // The recording from the restored state re-simulates exactly.
        let replay = rec.finish();
        let mut fresh = ridgeline();
        let report = replay.verify(&mut fresh).unwrap();
        assert!(
            report.is_exact(),
            "replay from a restore diverged: {report:?}"
        );
    }
    // The same car after the same inputs from the same point (the clock,
    // which runs on, differs between the two).
    assert_eq!(ends[0], ends[1]);
}

#[test]
fn a_restored_session_keeps_no_records_or_ghosts() {
    let base = std::env::temp_dir().join(format!("qts_practice_restore_{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&base);
    // Records go beside the ghost folder, as in the game.
    let ghost_dir = base.join("ghosts");
    std::fs::create_dir_all(&ghost_dir).unwrap();
    let ghost_path = ghost_dir.join("hatch_tern_gt__ridgeline_circuit.ghost");
    let options = HostOptions {
        ffb: data().load_ffb("generic_wheel").unwrap().value,
        max_catch_up_ticks: 2_000,
        interpolate_inputs: false,
        ghost_path: Some(ghost_path.clone()),
    };
    let mut host = SteppedHost::new(ridgeline(), options).unwrap();
    let records = base
        .join("records")
        .join("hatch_tern_gt__ridgeline_circuit");
    let count = || std::fs::read_dir(&records).map_or(0, |d| d.count());

    // No point yet: refused.
    host.command(HostCommand::RestorePoint);
    assert_eq!(host.restores().0, 0);
    assert!(host
        .restores()
        .1
        .is_some_and(|e| e.contains("no save point")));

    // The player's inputs come from the computer, frame by frame, so the
    // laps count as the player's would.
    let mut ai = AiDriver::new(host.session().track(), AiConfig::grip(0.8)).unwrap();
    let step_until = |host: &mut SteppedHost, ai: &mut AiDriver, runs: u32| {
        let limit = host.session().tick() + 400_000;
        while host.session().timing().runs < runs && host.session().tick() < limit {
            let f = ai.frame(host.session());
            host.set_input(f);
            host.advance(0.001);
        }
    };
    step_until(&mut host, &mut ai, 1);
    assert_eq!(count(), 1, "the first counted lap should be kept");
    let ghost_before = std::fs::read(&ghost_path).unwrap();

    host.command(HostCommand::SavePoint);
    let runs = host.session().timing().runs;
    for _ in 0..3_000 {
        let f = ai.frame(host.session());
        host.set_input(f);
        host.advance(0.001);
    }
    host.command(HostCommand::RestorePoint);
    assert_eq!(host.restores(), (1, None));
    // Two more laps, likely faster than the out-lap-started first one.
    step_until(&mut host, &mut ai, runs + 2);
    assert!(
        host.session().timing().runs >= runs + 2,
        "laps not finished"
    );
    assert_eq!(count(), 1, "a lap after a restore was kept as a record");
    assert_eq!(
        std::fs::read(&ghost_path).unwrap(),
        ghost_before,
        "the ghost changed after a restore"
    );
    let _ = std::fs::remove_dir_all(&base);
}
