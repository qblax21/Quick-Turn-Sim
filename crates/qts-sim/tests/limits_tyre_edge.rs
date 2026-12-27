// SPDX-License-Identifier: Apache-2.0
//! Track limits by the tyre's edge (D-204). A car parked straddling the
//! limit on Ridgeline, its four wheel centres just beyond it and the inner
//! tyres' edges still on the white line (start straight) or on the kerb
//! (the 500 m corner), keeps its lap under the new rule and loses it under
//! the old wheel-centre rule, which old replays and records keep. With the
//! whole tread beyond the limit, both rules break the lap.

mod common;

use common::*;
use qts_core::input::InputFrame;
use qts_core::replay::Replay;
use qts_core::step::Simulation;
use qts_sim::drivers::{Driver, PathFollower, PathFollowerConfig};
use qts_sim::session::{LimitsRule, Session};

/// Where the inner tread edge of the widest-track wheel sits, relative to
/// the limit: negative inside, positive beyond.
#[derive(Clone, Copy)]
enum Edge {
    /// The wheel centres all beyond the limit, the edge 0.07 m or so inside.
    Straddling,
    /// The whole tread of every wheel beyond the limit.
    AllOff,
}

/// Drives onto a timed lap, parks the car parallel to the path `along` m
/// round, on `side` (1 left, -1 right) with the wheels placed against
/// `limit_m` from the centre line as `edge` says, holds it there 3 s, and
/// says whether the lap was lost.
fn parked(rule: LimitsRule, along: f64, side: f64, limit_m: f64, edge: Edge) -> (bool, String) {
    let mut s = session("hatch_tern_gt", "ridgeline_circuit");
    s.set_limits_rule(rule);
    let path = s.track().path("circuit").unwrap().clone();
    let mut driver = PathFollower::through(
        path.points.clone(),
        PathFollowerConfig {
            max_speed: 15.0,
            closed: true,
            ..PathFollowerConfig::default()
        },
    );
    while !s.timing().running && s.tick() < 60_000 {
        let f = driver.frame(&s);
        s.step(&f);
    }
    assert!(s.timing().running, "never started a lap");
    // The track half-width and the tread half-width of each wheel.
    let wheels: Vec<(f64, f64)> = s
        .car()
        .output()
        .wheels
        .iter()
        .enumerate()
        .map(|(i, w)| {
            (
                w.center_body[1].abs(),
                0.5 * s.car().tire_params(i / 2).geometry.width_m,
            )
        })
        .collect();
    let track = wheels.iter().map(|w| w.0).fold(0.0, f64::max);
    let tread = wheels.iter().map(|w| w.1).fold(f64::INFINITY, f64::min);
    let offset = match edge {
        // The widest-track wheels' centres 0.03 m beyond, their inner tread
        // edges a tread half-width minus that inside.
        Edge::Straddling => limit_m + track + 0.03,
        Edge::AllOff => limit_m + track + 2.0 * tread + 0.05,
    };
    let (p, heading) = path.at(along);
    let left = [-heading.sin(), heading.cos()];
    let x = p[0] + left[0] * offset * side;
    let y = p[1] + left[1] * offset * side;
    let z = s.track().ground_height(x, y);
    s.car_mut().place(x, y, heading, z);
    let brake = InputFrame::from_analog(0.0, 0.0, 1.0, 0.0, 0.0);
    for _ in 0..3_000 {
        s.step(&brake);
    }
    let note = format!(
        "offset {offset:.3} m, limit {limit_m} m, track half {track:.3} m, tread half {tread:.3} m, inner edge {:+.3} m from the limit",
        offset - track - tread - limit_m
    );
    (s.timing().limits_broken, note)
}

#[test]
fn straddling_the_white_line_keeps_the_lap_by_the_tyre_edge() {
    // The start straight, left side: the limit is the road's 6 m edge, the
    // white line painted on its last 0.15 m.
    let (edge_broken, note) = parked(LimitsRule::TyreEdge, 200.0, 1.0, 6.0, Edge::Straddling);
    let (centre_broken, _) = parked(LimitsRule::WheelCentre, 200.0, 1.0, 6.0, Edge::Straddling);
    eprintln!(
        "white line: {note}; tyre edge broken {edge_broken}, wheel centre broken {centre_broken}"
    );
    assert!(
        !edge_broken,
        "a tyre on the white line should keep the lap ({note})"
    );
    assert!(centre_broken, "the old rule should lose it ({note})");

    let (edge_broken, note) = parked(LimitsRule::TyreEdge, 200.0, 1.0, 6.0, Edge::AllOff);
    assert!(
        edge_broken,
        "all four treads off should lose the lap ({note})"
    );
}

#[test]
fn straddling_the_kerb_keeps_the_lap_by_the_tyre_edge() {
    // Ridgeline's first kerb: right of the path from 468.8 to 525.4 m, from
    // 6 m out to 7.2 m. The inner tyres ride its outer edge.
    let (edge_broken, note) = parked(LimitsRule::TyreEdge, 500.0, -1.0, 7.2, Edge::Straddling);
    let (centre_broken, _) = parked(LimitsRule::WheelCentre, 500.0, -1.0, 7.2, Edge::Straddling);
    eprintln!("kerb: {note}; tyre edge broken {edge_broken}, wheel centre broken {centre_broken}");
    assert!(
        !edge_broken,
        "a tyre on the kerb should keep the lap ({note})"
    );
    assert!(centre_broken, "the old rule should lose it ({note})");

    let (edge_broken, note) = parked(LimitsRule::TyreEdge, 500.0, -1.0, 7.2, Edge::AllOff);
    assert!(
        edge_broken,
        "all four treads off the kerb should lose the lap ({note})"
    );
}

#[test]
fn new_sessions_use_the_tyre_edge_and_old_recordings_the_wheel_centre() {
    let s = session("hatch_tern_gt", "ridgeline_circuit");
    assert_eq!(s.limits_rule(), LimitsRule::TyreEdge);
    let header = s.replay_header(100);
    assert_eq!(header.limits_rule, LimitsRule::TyreEdge.code());
    // A recording made before D-204 has no rule in its header and reads as
    // 0: rebuilt for playback or verification, it judges by wheel centres,
    // exactly as it did when it was made.
    let mut old = header.clone();
    old.limits_rule = 0;
    let rebuilt = Session::for_replay(&data(), &old).unwrap();
    assert_eq!(rebuilt.limits_rule(), LimitsRule::WheelCentre);
    let rebuilt = Session::for_replay(&data(), &header).unwrap();
    assert_eq!(rebuilt.limits_rule(), LimitsRule::TyreEdge);
}

/// An old-rule recording of the straddle replays exactly and still reports
/// the lap as lost; the same drive under the new rule keeps it.
#[test]
fn an_old_replay_reports_as_it_did() {
    for rule in [LimitsRule::WheelCentre, LimitsRule::TyreEdge] {
        let mut s = session("hatch_tern_gt", "ridgeline_circuit");
        s.set_limits_rule(rule);
        let path = s.track().path("circuit").unwrap().clone();
        let mut driver = PathFollower::through(
            path.points.clone(),
            PathFollowerConfig {
                max_speed: 15.0,
                closed: true,
                ..PathFollowerConfig::default()
            },
        );
        while !s.timing().running && s.tick() < 60_000 {
            let f = driver.frame(&s);
            s.step(&f);
        }
        // Park straddling the white line, as above, then record 3 s held.
        let track = s
            .car()
            .output()
            .wheels
            .iter()
            .map(|w| w.center_body[1].abs())
            .fold(0.0, f64::max);
        let (p, heading) = path.at(200.0);
        let offset = 6.0 + track + 0.03;
        let (x, y) = (p[0] - heading.sin() * offset, p[1] + heading.cos() * offset);
        let z = s.track().ground_height(x, y);
        s.car_mut().place(x, y, heading, z);
        let mut rec = qts_core::replay::ReplayRecorder::start(s.replay_header(100), &s);
        let brake = InputFrame::from_analog(0.0, 0.0, 1.0, 0.0, 0.0);
        for _ in 0..3_000 {
            s.step(&brake);
            rec.record(brake, &s);
        }
        let bytes = rec.finish().to_bytes();
        let replay = Replay::from_bytes(&bytes).unwrap();
        let mut again = Session::for_replay(&data(), &replay.header).unwrap();
        let report = replay.verify(&mut again).unwrap();
        assert!(report.is_exact(), "{rule:?}: {report:?}");
        assert_eq!(
            again.timing().limits_broken,
            rule == LimitsRule::WheelCentre,
            "{rule:?}"
        );
    }
}
