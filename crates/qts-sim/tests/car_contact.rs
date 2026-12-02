// SPDX-License-Identifier: Apache-2.0
//! Contact between two cars and clean racing (D-144): side by side into
//! Ridgeline's corners, the computer leaves the other car room, and the
//! contacts that happen go through the bodies' springs and tyres and still
//! replay exactly.

mod common;

use common::*;
use qts_core::replay::{ReplayHeader, ReplayRecorder};
use qts_core::step::Simulation;
use qts_sim::ai::{AiConfig, AiDriver, Rival};
use qts_sim::contact::{self, ContactCounter};
use qts_sim::drivers::Driver;
use qts_sim::session::Session;

const CAR: &str = "hatch_tern_gt";
const TRACK: &str = "ridgeline_circuit";
/// Ticks without contact that separate two touches: 0.3 s.
const TOUCH_GAP_TICKS: u64 = 300;

/// Line indices about 140 m before each corner of the computer's line: a
/// corner is where the line turns more than 25 degrees over 30 m.
fn corner_starts(ai: &AiDriver) -> Vec<usize> {
    let line = ai.line();
    let n = line.len();
    let heading = |i: usize| {
        let (a, b) = (line[i % n], line[(i + 1) % n]);
        (b[1] - a[1]).atan2(b[0] - a[0])
    };
    let turn = |i: usize| {
        let d = heading(i + 30) - heading(i);
        d.sin().atan2(d.cos()).abs().to_degrees()
    };
    let mut starts = Vec::new();
    let mut i = 0;
    while i < n {
        if turn(i) > 25.0 {
            starts.push((i + n - 140) % n);
            i += 80;
        } else {
            i += 1;
        }
    }
    starts
}

/// Puts the car of `s` at rest on line point `i`, `left_m` to the left of
/// the line and `ahead_m` along it.
fn place(s: &mut Session, ai: &mut AiDriver, i: usize, left_m: f64, ahead_m: f64) {
    let line = ai.line().to_vec();
    let n = line.len();
    let i = (i as isize + ahead_m.round() as isize).rem_euclid(n as isize) as usize;
    let (a, b) = (line[i], line[(i + 1) % n]);
    let h = (b[1] - a[1]).atan2(b[0] - a[0]);
    let (x, y) = (a[0] - h.sin() * left_m, a[1] + h.cos() * left_m);
    let ground = s.track().ground_height(x, y);
    s.car_mut().place(x, y, h, ground);
    ai.sync(s);
}

struct Corner {
    touches: u32,
    peak_n: f64,
    /// Largest roll angle of either body while in contact, degrees.
    roll_deg: f64,
    /// Seconds from the start to the first touch, and the speed then.
    first: Option<(f64, f64)>,
    /// Time overlapping the player lengthwise above 8 m/s, s.
    alongside_s: f64,
}

/// One corner from a standing start 140 m before it: the "player" (the
/// computer on its line, taking no notice of the other car, as a player
/// holding their line) and the computer racing it, `left_m` to the side
/// and `ahead_m` along. `aware` turns the computer's racing sense on.
fn run_corner(
    car: &str,
    track: &str,
    start: usize,
    left_m: f64,
    ahead_m: f64,
    aware: bool,
) -> Corner {
    let mut player = Session::from_data(&data(), car, track, AiDriver::session_config()).unwrap();
    let mut other = Session::from_data(&data(), car, track, AiDriver::session_config()).unwrap();
    let mut pa = AiDriver::new(player.track(), AiConfig::grip(0.85)).unwrap();
    let mut oa = AiDriver::new(other.track(), AiConfig::grip(0.85)).unwrap();
    place(&mut player, &mut pa, start, 0.0, 0.0);
    place(&mut other, &mut oa, start, left_m, ahead_m);
    let mut count = ContactCounter::default();
    let mut roll = 0.0f64;
    let mut first = None;
    let mut alongside = 0u32;
    for _ in 0..22_000 {
        let c = contact::apply(&mut player, &mut other);
        if c.is_some() {
            if first.is_none() {
                let v = player.car().state.vel;
                first = Some((player.tick() as f64 / 1000.0, v.x.hypot(v.y)));
            }
            for s in [&player, &other] {
                let r = s.car().state.rot;
                let up = r.rotate(qts_core::math::Vec3::new(0.0, 1.0, 0.0));
                roll = roll.max(up.z.abs().asin().to_degrees());
            }
        }
        count.observe(c.as_ref(), TOUCH_GAP_TICKS);
        let (po, oo) = (player.outline(), other.outline());
        let (dx, dy) = (oo[0] - po[0], oo[1] - po[1]);
        let along = dx * po[2].cos() + dy * po[2].sin();
        if along.abs() < 2.0 * po[3]
            && player.car().state.vel.x.hypot(player.car().state.vel.y) > 8.0
        {
            alongside += 1;
        }
        let f = pa.frame(&player);
        player.step(&f);
        if aware {
            oa.rival = Some(Rival::of(&player));
        }
        let f = oa.frame(&other);
        other.step(&f);
        assert!(player.is_finite() && other.is_finite());
    }
    Corner {
        touches: count.touches,
        peak_n: count.peak_n,
        roll_deg: roll,
        first,
        alongside_s: f64::from(alongside) / 1000.0,
    }
}

/// Twenty corners side by side on `track` in `car`: the track's corners
/// with the computer beside the player on whichever side has the road,
/// level, a metre behind and a metre ahead. Returns the touches with its
/// racing sense on, the corners they were in, and the touches with it off.
fn twenty_side_by_side(car: &str, track: &str) -> (u32, u32, u32) {
    let probe = session(car, track);
    let ai = AiDriver::new(probe.track(), AiConfig::grip(0.85)).unwrap();
    let starts = corner_starts(&ai);
    eprintln!("{car} on {track}: {} corners on the line", starts.len());
    assert!(starts.len() >= 5, "found {} corners", starts.len());
    let mut setups = Vec::new();
    'all: for ahead in [0.0, -1.0, 1.0] {
        for &s in &starts {
            let left = if ai.road_offset(s) < 0.0 { 2.8 } else { -2.8 };
            setups.push((s, left, ahead));
            if setups.len() == 20 {
                break 'all;
            }
        }
    }
    assert_eq!(setups.len(), 20);
    let (mut aware_touches, mut blind_touches, mut aware_corners) = (0, 0, 0);
    for (k, &(s, left, ahead)) in setups.iter().enumerate() {
        let a = run_corner(car, track, s, left, ahead, true);
        let b = run_corner(car, track, s, left, ahead, false);
        eprintln!(
            "corner {k:2} at {s:4} left {left:+.1} ahead {ahead:+.1}: aware {} touch(es) peak {:.0} N roll {:.1} deg first {:?} alongside {:.1} s, blind {} peak {:.0} N",
            a.touches, a.peak_n, a.roll_deg, a.first, a.alongside_s, b.touches, b.peak_n
        );
        aware_touches += a.touches;
        blind_touches += b.touches;
        aware_corners += u32::from(a.touches > 0);
    }
    eprintln!("{car} on {track}: touches aware {aware_touches} in {aware_corners} corners, blind {blind_touches}");
    (aware_touches, aware_corners, blind_touches)
}

/// The championship's race tracks in each car it races (D-144, D-153):
/// with its racing sense on the computer leaves a car's width, does not
/// turn in on the player and drops back from a corner it has lost, and
/// touches the player in none of the twenty corners; with it off, on the
/// same line, it runs into them.
#[test]
fn twenty_side_by_side_corners_on_ridgeline() {
    let (aware, _, blind) = twenty_side_by_side(CAR, TRACK);
    assert_eq!(aware, 0, "the computer touched the player {aware} times");
    assert!(
        blind > aware,
        "without its racing sense it touched {blind} times"
    );
}

#[test]
fn twenty_side_by_side_corners_on_harrow() {
    let (aware, _, blind) = twenty_side_by_side(CAR, "harrow_drift_park");
    assert_eq!(aware, 0, "the computer touched the player {aware} times");
    assert!(
        blind > aware,
        "without its racing sense it touched {blind} times"
    );
}

/// The same for the Kestrel RC, raced in the championship since D-154.
#[test]
fn twenty_side_by_side_corners_in_the_kestrel_on_ridgeline() {
    let (aware, _, _) = twenty_side_by_side("coupe_kestrel_rc", TRACK);
    assert_eq!(aware, 0, "the computer touched the player {aware} times");
}

#[test]
fn twenty_side_by_side_corners_in_the_kestrel_on_harrow() {
    let (aware, _, _) = twenty_side_by_side("coupe_kestrel_rc", "harrow_drift_park");
    assert_eq!(aware, 0, "the computer touched the player {aware} times");
}

/// A contact through the bodies' springs: a car rolled into the side of
/// one standing still pushes it sideways and rolls its body on its
/// springs, and the overlap stays small (no rigid stop, no passing
/// through). The pushed car's replay, with its pushes stored, reproduces
/// exactly.
#[test]
fn a_side_swipe_pushes_through_the_suspension_and_replays() {
    let mut hit = session(CAR, TRACK);
    let mut hitter = session(CAR, TRACK);
    let mut ha = AiDriver::new(hit.track(), AiConfig::grip(0.85)).unwrap();
    let mut ra = AiDriver::new(hitter.track(), AiConfig::grip(0.85)).unwrap();
    let start = corner_starts(&ha)[0];
    place(&mut hit, &mut ha, start, 0.0, 30.0);
    // Ten metres back and to the right, aimed 20 degrees across.
    place(&mut hitter, &mut ra, start, -3.0, 20.0);
    let p = hitter.car().state.pos;
    let h = hitter.car().state.rot.yaw() + 20f64.to_radians();
    let ground = hitter.track().ground_height(p.x, p.y);
    hitter.car_mut().place(p.x, p.y, h, ground);
    hitter.car_mut().set_forward_speed(6.0);
    let mut header = hit.replay_header(50);
    header.hash_interval = 50;
    let mut rec = ReplayRecorder::start::<Session>(ReplayHeader { ..header }, &hit);
    let still = qts_core::input::InputFrame::default();
    let (mut depth, mut roll, mut moved) = (0.0f64, 0.0f64, 0.0f64);
    let p0 = hit.car().state.pos;
    let mut pushes = 0;
    for _ in 0..3000 {
        if let Some(c) = contact::apply(&mut hit, &mut hitter) {
            depth = depth.max(c.depth_m);
            pushes += 1;
        }
        hit.step(&still);
        rec.record(still, &hit);
        hitter.step(&still);
        let up = hit
            .car()
            .state
            .rot
            .rotate(qts_core::math::Vec3::new(0.0, 1.0, 0.0));
        roll = roll.max(up.z.abs().asin().to_degrees());
        let q = hit.car().state.pos;
        moved = moved.max(((q.x - p0.x).powi(2) + (q.y - p0.y).powi(2)).sqrt());
    }
    eprintln!(
        "ticks in contact {pushes}, deepest {depth:.3} m, roll {roll:.2} deg, pushed {moved:.2} m"
    );
    assert!(pushes > 0, "the cars never touched");
    assert!(depth < 0.25, "overlap {depth:.3} m");
    assert!(
        roll > 0.2,
        "the body did not roll on its springs ({roll:.2} deg)"
    );
    assert!(moved > 0.05, "the struck car did not move ({moved:.2} m)");
    let replay = rec.finish();
    assert!(!replay.pushes.is_empty());
    let back = qts_core::replay::Replay::from_bytes(&replay.to_bytes()).unwrap();
    let mut fresh = session(CAR, TRACK);
    let report = back.verify(&mut fresh).unwrap();
    assert!(
        report.is_exact(),
        "replay diverged: {:?}",
        report.first_mismatch
    );
}
