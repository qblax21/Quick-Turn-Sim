// SPDX-License-Identifier: Apache-2.0
//! Drift judging (D-114): the scoring on line, angle and style with its
//! penalties, the zones against the painted clipping points, and the live
//! judge on a lap of Harrow Drift Park.

mod common;

use common::*;
use qts_core::step::Simulation;
use qts_sim::drift::{path_point, score_zone, DriftJudge, Penalty, Sample};
use qts_sim::drivers::{Driver, PathFollower, PathFollowerConfig};
use qts_sim::track::{DriftZoneDef, MarkerDef};

const DT: f64 = 0.01;

/// A right-hander from 0 to 100 m: ICP on the right at 50 m, OCZ on the
/// left from 25 to 75 m.
fn zone() -> DriftZoneDef {
    DriftZoneDef {
        name: "T".into(),
        from_m: 0.0,
        to_m: 100.0,
        icp_at_m: 50.0,
        icp_offset_m: -7.6,
        ocz_from_m: 25.0,
        ocz_to_m: 75.0,
        ocz_offset_m: 6.0,
    }
}

/// Samples every 10 cm along the zone from a function of distance.
fn run(f: impl Fn(f64) -> Sample) -> Vec<Sample> {
    (0..=1000).map(|i| f(f64::from(i) * 0.1)).collect()
}

fn sample(s: f64, slip: f64, gap: f64, tail: f64) -> Sample {
    Sample {
        s,
        slip_deg: slip,
        icp_gap_m: gap,
        tail_offset_m: tail,
        tyres_off: 0,
        wrong_way: false,
        steer_lock: 0.5,
        throttle: 0.5,
        rear_slip_deg: slip,
        speed_m_s: 15.0,
    }
}

#[test]
fn a_committed_slide_on_both_clipping_points_scores_full_marks() {
    let z = zone();
    let r = score_zone(
        &z,
        &run(|s| sample(s, 40.0, 0.4 + (s - 50.0).abs() * 0.1, 6.2)),
        DT,
    );
    assert_eq!(r.penalty, None);
    assert!((r.total - 100.0).abs() < 1e-9, "{r:?}");
    assert!(r.ocz_short_m <= 0.0);
}

#[test]
fn driving_round_on_grip_scores_little() {
    let z = zone();
    let r = score_zone(&z, &run(|s| sample(s, 2.0, 3.0, 2.0)), DT);
    // The rulebook's angle has no floor: 2 of 35 degrees is 2/35 (D-119).
    assert!((r.angle - 2.0 / 35.0).abs() < 1e-9, "{r:?}");
    assert_eq!(r.style, 0.0);
    // 3 m from the ICP: 0.29 of its half; 4 m short of the OCZ: nothing.
    assert!((r.line - 0.5 * (1.0 - 2.5 / 3.5)).abs() < 1e-9, "{r:?}");
    assert!(r.total < 10.0, "{r:?}");
}

#[test]
fn angle_and_line_are_marked_on_a_sliding_scale() {
    let z = zone();
    let half_angle = score_zone(&z, &run(|s| sample(s, 17.5, 0.4, 6.2)), DT);
    assert!((half_angle.angle - 0.5).abs() < 1e-9, "{half_angle:?}");
    let short = score_zone(&z, &run(|s| sample(s, 40.0, 0.4, 4.0)), DT);
    assert!((short.ocz_short_m - 2.0).abs() < 1e-9);
    assert!((short.line - 0.5 * (1.0 + 0.5)).abs() < 1e-9, "{short:?}");
}

#[test]
fn straightening_mid_corner_costs_style() {
    let z = zone();
    let r = score_zone(
        &z,
        &run(|s| {
            sample(
                s,
                if (40.0..50.0).contains(&s) { 2.0 } else { 40.0 },
                0.4,
                6.2,
            )
        }),
        DT,
    );
    assert_eq!(r.straightened, 1);
    assert!((r.style - (0.9 - 0.3)).abs() < 0.01, "{r:?}");
}

#[test]
fn a_spin_three_tyres_off_or_an_opposite_drift_is_incomplete() {
    // Formula DRIFT 2026 Judging Regulations v1.3, 3.2 (D-119).
    let z = zone();
    let spun = score_zone(
        &z,
        &run(|s| sample(s, if s > 60.0 { 160.0 } else { 40.0 }, 0.4, 6.2)),
        DT,
    );
    assert_eq!(spun.penalty, Some(Penalty::Spin));
    assert_eq!(spun.total, 0.0);
    // 130 degrees and caught: not a spin.
    let caught = score_zone(
        &z,
        &run(|s| {
            sample(
                s,
                if (60.0..62.0).contains(&s) {
                    130.0
                } else {
                    40.0
                },
                0.4,
                6.2,
            )
        }),
        DT,
    );
    assert_eq!(caught.penalty, None);
    // Three tyres off, even briefly: Incomplete. Two: not.
    let tyres = |n: u8| {
        score_zone(
            &z,
            &run(|s| Sample {
                tyres_off: if (60.0..60.5).contains(&s) { n } else { 0 },
                ..sample(s, 40.0, 0.4, 6.2)
            }),
            DT,
        )
    };
    assert_eq!(tyres(3).penalty, Some(Penalty::OffCourse));
    assert_eq!(tyres(2).penalty, None);
    // Sliding the wrong way for 0.6 s is an opposite drift; 0.2 s at a
    // transition is not.
    let wrong = |to: f64| {
        score_zone(
            &z,
            &run(|s| Sample {
                wrong_way: (10.0..to).contains(&s),
                ..sample(s, 40.0, 0.4, 6.2)
            }),
            DT,
        )
    };
    assert_eq!(wrong(16.0).penalty, Some(Penalty::Opposite));
    assert_eq!(wrong(12.0).penalty, None);
}

/// The lap is scored the rulebook's way: 40 line, 40 angle, 20 style over
/// the whole run, and an Incomplete anywhere scores nothing (D-119).
#[test]
fn the_lap_is_scored_over_the_run_and_an_incomplete_scores_nothing() {
    use qts_sim::drift::lap_total;
    let z = zone();
    let full = score_zone(&z, &run(|s| sample(s, 40.0, 0.4, 6.2)), DT);
    let half_angle = score_zone(&z, &run(|s| sample(s, 17.5, 0.4, 6.2)), DT);
    let total = lap_total(&[Some(full.clone()), Some(half_angle.clone())]);
    // Angle: mean of 40 and 17.5 over a 35 maximum is 0.82 of 40; line
    // full; style: both slide the whole zone.
    let expected = 40.0 + 40.0 * (28.75_f64 / 35.0).min(1.0) + 20.0;
    assert!(
        (total - expected).abs() < 0.05,
        "{total} against {expected}"
    );
    // The rulebook's own angle example: 25 of a 50 maximum is half.
    assert!((half_angle.angle - 0.5).abs() < 1e-9);
    let spun = score_zone(&z, &run(|s| sample(s, 170.0, 0.4, 6.2)), DT);
    assert_eq!(lap_total(&[Some(full.clone()), Some(spun)]), 0.0);
    // A corner not passed fills nothing and slides nothing.
    let missed = lap_total(&[Some(full), None]);
    assert!((missed - (20.0 + 40.0 + 10.0)).abs() < 0.05, "{missed}");
}

/// Past the outer zone's line the tail is in the No-Go area, deducted
/// from the fill (D-119).
#[test]
fn overfilling_into_the_no_go_area_is_deducted() {
    let z = zone();
    let on = score_zone(&z, &run(|s| sample(s, 40.0, 0.4, 6.3)), DT);
    assert!((on.line - 1.0).abs() < 1e-9, "{on:?}");
    let over = score_zone(&z, &run(|s| sample(s, 40.0, 0.4, 8.5)), DT);
    assert!((over.no_go_m - 2.5).abs() < 1e-9);
    assert!((over.line - 0.5 * (1.0 + 0.5)).abs() < 1e-9, "{over:?}");
}

#[test]
fn harrow_zones_match_the_painted_clipping_points() {
    let s = session("coupe_kestrel_rc", "harrow_drift_park");
    let def = s.track().def().drift.clone().expect("drift zones");
    let path = s.track().path(&def.path).unwrap();
    assert_eq!(def.zones.len(), 9);
    let circles: Vec<(f64, f64, String)> = s
        .track()
        .def()
        .markers
        .iter()
        .filter_map(|m| match m {
            MarkerDef::Circle {
                center_x,
                center_y,
                label,
                ..
            } => Some((*center_x, *center_y, label.clone())),
            MarkerDef::Line { .. } => None,
        })
        .collect();
    for (z, w) in def.zones.iter().zip(def.zones.iter().skip(1)) {
        assert!(
            z.to_m <= w.from_m + 1e-9,
            "zones overlap: {} and {}",
            z.name,
            w.name
        );
    }
    for z in &def.zones {
        let p = path_point(path, z.icp_at_m, z.icp_offset_m);
        let (x, y, _) = circles
            .iter()
            .find(|c| c.2 == format!("ICP {}", z.name))
            .unwrap_or_else(|| panic!("no painted ICP for {}", z.name));
        assert!(
            (p[0] - x).hypot(p[1] - y) < 0.05,
            "{}: judged ICP off the paint",
            z.name
        );
        assert!(z.from_m < z.icp_at_m && z.icp_at_m < z.to_m);
        assert!(z.ocz_from_m >= z.from_m && z.ocz_to_m <= z.to_m);
        // ICP on the inside, OCZ on the outside.
        assert!(z.icp_offset_m * z.ocz_offset_m < 0.0, "{}", z.name);
    }
}

#[test]
fn the_live_judge_scores_every_corner_of_a_lap() {
    // The path follower drives the centre line on grip: the judge must see
    // every corner, place the car about 6.8 m from each inner clipping
    // point (7.6 m less half the car's width), and give no angle marks.
    let mut s = session("coupe_kestrel_rc", "harrow_drift_park");
    let path = s.track().path("circuit").unwrap().clone();
    let mut driver = PathFollower::new(
        &path,
        PathFollowerConfig {
            closed: true,
            ..PathFollowerConfig::default()
        },
    );
    let mut judge = DriftJudge::new(&s);
    let slot = judge.slot();
    for _ in 0..400_000 {
        let frame = driver.frame(&s);
        s.step(&frame);
        judge.observe(&s);
        if s.timing().runs >= 1 {
            break;
        }
    }
    let got = slot.lock().unwrap().clone();
    assert!(got.active);
    assert_eq!(got.serial, 1);
    let lap = got.last_lap.expect("a judged lap");
    assert!(lap.counted);
    assert_eq!(lap.zones.len(), 9);
    for z in &lap.zones {
        let z = z.as_ref().expect("a corner was not judged");
        eprintln!("{} {:5.1}  {}", z.name, z.total, z.describe());
        assert_eq!(z.penalty, None, "{}", z.name);
        assert!(
            (5.5..8.0).contains(&z.icp_gap_m),
            "{}: ICP gap {:.2} m",
            z.name,
            z.icp_gap_m
        );
        assert!(z.angle < 0.2, "{}: angle marks on grip", z.name);
        assert!(z.total < 30.0, "{}: {:.1}", z.name, z.total);
    }
    eprintln!("lap {:.1}", lap.total);
    // On a track without zones the judge does nothing.
    let plain = DriftJudge::new(&session("coupe_kestrel_rc", "test_track"));
    assert!(!plain.slot().lock().unwrap().active);
}

#[test]
fn the_judge_reads_a_real_slide() {
    // A power slide on Harrow's start straight, past the start gate: the
    // judge's live angle follows the car's body slip.
    use qts_core::input::InputFrame;
    let mut s = session("coupe_kestrel_rc", "harrow_drift_park");
    let (x, y, h) = s.track().spawn();
    s.car_mut().place(x, y, h, 0.0);
    s.car_mut().set_forward_speed(14.0);
    let mut judge = DriftJudge::new(&s);
    let slot = judge.slot();
    let p = s.car().params().steering.clone();
    let turn = 15_f64.to_radians() * p.ratio / p.max_wheel_angle_rad;
    let mut peak: f64 = 0.0;
    for t in 0..3500 {
        let (steer, throttle) = if t < 2500 { (0.0, 0.3) } else { (turn, 1.0) };
        let mut f = InputFrame::from_analog(steer, throttle, 0.0, 0.0, 0.0);
        f.gear_request = 2;
        s.step(&f);
        judge.observe(&s);
        let v = s.car().output().vel_body;
        let slip = v[1].atan2(v[0]).to_degrees().abs();
        if t % 10 == 9 && s.timing().running {
            let read = slot.lock().unwrap().angle_deg;
            assert!(
                (read - slip).abs() < 3.0,
                "judge reads {read:.1}, car at {slip:.1}"
            );
            peak = peak.max(read);
        }
    }
    assert!(peak > 15.0, "the slide never showed: {peak:.1} deg");
}

/// The coach (D-118) names the corner that lost the most points and the
/// part of its score that lost most.
#[test]
fn the_coach_names_the_costliest_corner_and_why() {
    use qts_sim::drift::{coach_note, LapScore};
    use qts_sim::track::DriftDef;
    let names = ["T1", "T2", "T3"];
    let def = DriftDef {
        path: "course".into(),
        zones: names
            .iter()
            .map(|n| DriftZoneDef {
                name: (*n).into(),
                ..zone()
            })
            .collect(),
    };
    let z = zone();
    let good = score_zone(&z, &run(|s| sample(s, 40.0, 0.4, 6.2)), DT);
    let wide = score_zone(&z, &run(|s| sample(s, 40.0, 2.6, 6.2)), DT);
    let shallow = score_zone(&z, &run(|s| sample(s, 14.0, 0.4, 6.2)), DT);
    let jerky = score_zone(
        &z,
        &run(|s| {
            let straight = (30.0..36.0).contains(&s) || (60.0..66.0).contains(&s);
            sample(s, if straight { 2.0 } else { 40.0 }, 0.4, 6.2)
        }),
        DT,
    );
    let lap = |zones: Vec<Option<qts_sim::drift::ZoneScore>>| LapScore {
        total: 0.0,
        counted: true,
        zones,
    };
    let note = |zones| coach_note(&lap(zones), &def).unwrap();
    let n = note(vec![Some(good.clone()), Some(wide), Some(good.clone())]);
    eprintln!("{n}");
    assert!(
        n.contains("T2") && n.contains("missed the inner clipping point by 2.1 m"),
        "{n}"
    );
    let n = note(vec![Some(good.clone()), Some(good.clone()), Some(shallow)]);
    eprintln!("{n}");
    assert!(
        n.contains("T3") && n.contains("angle under target: 14 deg"),
        "{n}"
    );
    let n = note(vec![Some(jerky), Some(good.clone()), Some(good.clone())]);
    eprintln!("{n}");
    assert!(
        n.contains("T1") && n.contains("straightened 2 time(s)"),
        "{n}"
    );
    let n = note(vec![Some(good.clone()), None, Some(good.clone())]);
    assert!(n.contains("T2 (-100)") && n.contains("not passed"), "{n}");
    assert_eq!(
        coach_note(&lap(vec![Some(good.clone()); 3]), &def),
        None,
        "nothing to say about a perfect lap"
    );
}

/// A spin in a zone samples 1 m apart at 100 Hz (DT): the slide grows from
/// 20 to 170 degrees over 150 m, passing the onset (60) at 40 m. `at`
/// shapes the steering and throttle along the way.
fn spin(at: impl Fn(f64) -> (f64, f64)) -> Vec<Sample> {
    (0..=150)
        .map(|i| {
            let s = f64::from(i);
            let (lock, throttle) = at(s);
            Sample {
                steer_lock: lock,
                throttle,
                ..sample(s, 20.0 + s, 3.0, 4.0)
            }
        })
        .collect()
}

/// Why a drift spun (D-127): full lock reached, a sudden throttle, or
/// neither (the rear slid past what can be caught).
#[test]
fn a_spin_gets_its_likely_cause() {
    use qts_sim::drift::{spin_cause, SpinCause};
    let z = zone();
    // Full lock 10 m (0.1 s) before the onset.
    let lock = spin(|s| (if s > 30.0 { 1.0 } else { 0.6 }, 0.5));
    let scored = score_zone(&z, &lock, DT);
    assert_eq!(scored.penalty, Some(Penalty::Spin));
    assert!(matches!(
        scored.spin_cause,
        Some(SpinCause::SteeringLock { .. })
    ));
    // Throttle from 30 % to 100 % at once, 0.3 s before the onset.
    let throttle = spin(|s| (0.6, if s > 10.0 { 1.0 } else { 0.3 }));
    assert!(matches!(
        spin_cause(&throttle, DT),
        Some(SpinCause::ThrottleSudden { .. })
    ));
    // Neither: steady part throttle and lock to spare.
    let neither = spin(|_| (0.6, 0.5));
    assert!(matches!(
        spin_cause(&neither, DT),
        Some(SpinCause::RearSlipPastLimit { .. })
    ));
    // A slide that never passes the onset has no cause to find.
    assert_eq!(spin_cause(&run(|s| sample(s, 40.0, 0.4, 6.2)), DT), None);
}

/// The coach compares the setup with the car's safe drift baseline (D-127):
/// on the baseline nothing is said; with more rear pressure, more rear
/// camber and an open differential each is named.
#[test]
fn the_setup_is_compared_with_the_safe_drift_baseline() {
    use qts_sim::session::{SessionAssets, SessionConfig};
    use qts_sim::setup::{safe_drift_baseline, Setup};
    let root = data();
    let base = safe_drift_baseline(root.path(), "coupe_kestrel_rc")
        .unwrap()
        .expect("the Kestrel RC has a safe drift baseline");
    let notes = |setup: &Setup| {
        let assets = SessionAssets::load(&root, "coupe_kestrel_rc", "harrow_drift_park")
            .unwrap()
            .with_setup(setup)
            .unwrap();
        qts_sim::session::Session::new(assets, SessionConfig::default())
            .unwrap()
            .setup_notes()
            .to_vec()
    };
    assert!(notes(&base).is_empty(), "{:?}", notes(&base));
    let mut loose = base.clone();
    loose.values.insert("rear.pressure_kpa".into(), 260.0);
    loose.values.insert("rear.camber_deg".into(), -2.5);
    loose.values.insert("diff.mode".into(), 0.0);
    let said = notes(&loose);
    eprintln!("{said:#?}");
    assert_eq!(said.len(), 3, "{said:?}");
    assert!(said[0].starts_with("rear pressure 260 kPa"));
    assert!(said[1].starts_with("rear camber -2.5"));
    assert!(said[2].starts_with("open differential"));
    // A car with no baseline says nothing either.
    assert!(safe_drift_baseline(root.path(), "hatch_tern_gt")
        .unwrap()
        .is_none());
}
