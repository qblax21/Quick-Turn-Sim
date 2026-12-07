// SPDX-License-Identifier: Apache-2.0
//! Light mechanical damage in drift mode (D-185): a hard hit on a barrier
//! near a wheel bends that corner's toe and camber; a tap costs nothing;
//! the switch turns it off; it is only on drift tracks; it is in the
//! snapshot, so replays reproduce it; and a bent front corner pulls the
//! steering.

mod common;

use common::*;
use qts_core::input::InputFrame;
use qts_core::replay::{Replay, ReplayRecorder};
use qts_core::snapshot::{restore_bytes, snapshot_bytes, state_hash};
use qts_core::step::Simulation;
use qts_sim::session::Session;

const CAR: &str = "coupe_kestrel_rc";
const DRIFT_TRACK: &str = "harrow_drift_park";

/// Puts the car beside the longest barrier piece, its left side toward it
/// and its nose turned 10 degrees in, the front left corner 5 cm short of
/// touching, moving sideways into it at `speed` m/s.
fn place_beside(s: &mut Session, speed: f64) {
    let wall = s
        .track()
        .walls()
        .iter()
        .copied()
        .max_by(|p, q| {
            let lp = (p.b[0] - p.a[0]).hypot(p.b[1] - p.a[1]);
            let lq = (q.b[0] - q.a[0]).hypot(q.b[1] - q.a[1]);
            lp.total_cmp(&lq)
        })
        .expect("the track has barriers");
    let (dx, dy) = (wall.b[0] - wall.a[0], wall.b[1] - wall.a[1]);
    let len = dx.hypot(dy);
    let along = [dx / len, dy / len];
    // Toward the barrier from the car: the car's left.
    let toward = [-along[1], along[0]];
    let mid = [(wall.a[0] + wall.b[0]) * 0.5, (wall.a[1] + wall.b[1]) * 0.5];
    let heading = along[1].atan2(along[0]) + 10f64.to_radians();
    let place = |s: &mut Session, back: f64| {
        let (x, y) = (mid[0] - toward[0] * back, mid[1] - toward[1] * back);
        let h = s.track().ground_height(x, y);
        s.car_mut().place(x, y, heading, h);
    };
    place(s, 2.0);
    // The front left corner's distance from the barrier's line.
    let [cx, cy, yaw, hl, hw] = s.outline();
    let corner = [
        cx + yaw.cos() * hl - yaw.sin() * hw,
        cy + yaw.sin() * hl + yaw.cos() * hw,
    ];
    let gap = (mid[0] - corner[0]) * toward[0] + (mid[1] - corner[1]) * toward[1];
    place(s, 2.0 - (gap - track_wall_radius() - 0.05));
    s.car_mut().state.vel.x = toward[0] * speed;
    s.car_mut().state.vel.y = toward[1] * speed;
}

fn track_wall_radius() -> f64 {
    qts_sim::track::WALL_RADIUS_M
}

/// [`place_beside`], then 0.6 s with the controls let go.
fn side_hit(s: &mut Session, speed: f64) {
    place_beside(s, speed);
    let idle = InputFrame::from_analog(0.0, 0.0, 0.0, 0.0, 0.0);
    for _ in 0..600 {
        s.step(&idle);
    }
}

fn damaged(on: bool, track: &str) -> Session {
    let mut s = session(CAR, track);
    s.set_alignment_damage(on);
    s
}

#[test]
fn a_tap_is_free_and_a_hard_hit_bends_the_corner_it_lands_on() {
    let mut tap = damaged(true, DRIFT_TRACK);
    side_hit(&mut tap, 2.0);
    assert!(tap.impact().0 > 0, "the tap reached the barrier");
    assert_eq!(tap.alignment_damage().1, 0, "a 2 m/s tap bends nothing");

    let mut hit = damaged(true, DRIFT_TRACK);
    side_hit(&mut hit, 7.0);
    let (a, hits) = hit.alignment_damage();
    assert!(hits > 0, "a 7 m/s hit bends something");
    eprintln!(
        "7 m/s: {hits} hit(s), toe and camber per corner, degrees: {:?}",
        a.map(|c| [c[0].to_degrees(), c[1].to_degrees()])
    );
    // The nose is turned toward the barrier: the front left takes it.
    assert!(
        a[0][1] > 0.005,
        "front left camber knocked toward positive: {:?}",
        a
    );
    assert!(a[0][0].abs() > 0.002, "and its toe moved: {:?}", a);
    assert_eq!(a[1], [0.0, 0.0], "the far front corner is untouched");
    assert_eq!(a[3], [0.0, 0.0], "the far rear corner is untouched");
    for c in a {
        assert!(c[0].abs() <= 0.035 + 1e-12 && c[1] <= 0.052 + 1e-12);
    }
    assert_eq!(hit.car().alignment_damage(), a, "the car runs with it");
}

#[test]
fn off_and_off_drift_tracks_nothing_bends() {
    let mut off = damaged(false, DRIFT_TRACK);
    side_hit(&mut off, 7.0);
    assert!(off.impact().0 > 0);
    assert_eq!(off.alignment_damage().1, 0, "switched off");

    let mut circuit = damaged(true, "ridgeline_circuit");
    side_hit(&mut circuit, 7.0);
    assert!(circuit.impact().0 > 0);
    assert_eq!(circuit.alignment_damage().1, 0, "not a drift track");
}

#[test]
fn damage_is_in_the_snapshot_and_replays_reproduce_it() {
    // Off and never bent, the snapshot is as before damage existed.
    let plain = session(CAR, DRIFT_TRACK);
    let mut on = damaged(true, DRIFT_TRACK);
    assert_eq!(
        snapshot_bytes(&on).len(),
        snapshot_bytes(&plain).len() + 4 + 1 + 4 + 64
    );
    side_hit(&mut on, 7.0);
    let bytes = snapshot_bytes(&on);
    let mut fresh = session(CAR, DRIFT_TRACK);
    restore_bytes(&mut fresh, &bytes).unwrap();
    assert!(fresh.alignment_damage_on());
    assert_eq!(fresh.alignment_damage(), on.alignment_damage());
    assert_eq!(fresh.car().alignment_damage(), on.car().alignment_damage());
    assert_eq!(state_hash(&fresh), state_hash(&on));

    // A recording that starts clean and hits the barrier.
    let mut s = damaged(true, DRIFT_TRACK);
    place_beside(&mut s, 7.0);
    let mut recorder = ReplayRecorder::start(s.replay_header(50), &s);
    let idle = InputFrame::from_analog(0.0, 0.0, 0.0, 0.0, 0.0);
    for _ in 0..600 {
        s.step(&idle);
        recorder.record(idle, &s);
    }
    assert!(s.alignment_damage().1 > 0, "the recorded hit bent a corner");
    let replay = Replay::from_bytes(&recorder.finish().to_bytes()).unwrap();
    let mut again = session(CAR, DRIFT_TRACK);
    let report = replay.verify(&mut again).unwrap();
    assert!(report.is_exact(), "{:?}", report.first_mismatch);
    assert_eq!(again.alignment_damage(), s.alignment_damage());
}

#[test]
fn a_bent_front_corner_pulls_the_steering() {
    // The same straight run with the wheel held at centre, with and
    // without 1 degree of toe-out knocked into the front left.
    let pull = |toe: f64| {
        let mut s = session(CAR, DRIFT_TRACK);
        let mut a = [[0.0; 2]; 4];
        a[0][0] = toe;
        s.car_mut().set_alignment_damage(a);
        let cruise = InputFrame::from_analog(0.0, 0.25, 0.0, 0.0, 0.0);
        let mut sum = 0.0;
        let mut n = 0.0;
        for tick in 0..4000 {
            s.step(&cruise);
            if tick >= 2000 {
                sum += s.car().output().steering_torque_nm;
                n += 1.0;
            }
        }
        sum / n
    };
    let straight = pull(0.0);
    let bent = pull(-1f64.to_radians());
    eprintln!("steering torque, wheel at centre: {straight:.2} N·m straight, {bent:.2} N·m with the front left 1 degree out");
    assert!(
        (bent - straight).abs() > 0.2,
        "1 degree of toe-out at the front left pulls the wheel: {straight:.2} N·m straight, {bent:.2} bent"
    );
}
