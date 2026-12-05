// SPDX-License-Identifier: Apache-2.0
//! Drift run breakdown and zone ghosts (D-162): the computer drifts a lap
//! of each track with judged zones; every zone closed gets its breakdown
//! (entry speed, angles, transition), the best runs are kept as ghosts
//! under 50 KB each, and the same run makes the same ghosts byte for byte.

mod common;

use common::*;
use qts_core::step::Simulation;
use qts_sim::ai::{AiConfig, AiDriver};
use qts_sim::drift::DriftJudge;
use qts_sim::drivers::Driver;
use qts_sim::host::RenderPose;
use qts_sim::session::Session;
use qts_sim::zone_ghost::ZoneGhosts;

/// One drifted lap after the out lap; the zone ghost files' bytes, sorted
/// by name.
fn drive(track: &str, dir: &std::path::Path) -> Vec<(String, Vec<u8>)> {
    let _ = std::fs::remove_dir_all(dir);
    let mut s = Session::from_data(
        &data(),
        "coupe_kestrel_rc",
        track,
        AiDriver::session_config(),
    )
    .unwrap();
    let mut ai = AiDriver::new(s.track(), AiConfig::drift(0.85)).unwrap();
    let mut judge = DriftJudge::new(&s);
    let mut ghosts = ZoneGhosts::new(&s, Some(dir));
    let mut closed = 0;
    while s.timing().runs + s.timing().invalid_runs < 2 && s.tick() < 400_000 {
        let f = ai.frame(&s);
        s.step(&f);
        judge.observe(&s);
        if let Some((_, z)) = judge.just_closed() {
            closed += 1;
            assert!(
                z.entry_speed_m_s > 1.0,
                "{}: entry {:.1} m/s",
                z.name,
                z.entry_speed_m_s
            );
            assert!(z.max_angle_deg >= z.mean_angle_deg - 1e-9);
            assert!((0.0..=1.0).contains(&z.transition));
            eprintln!(
                "{track} {}: {:.0} pts, in {:.0} km/h, angle {:.0} mean {:.0} max, transition {:.0} %",
                z.name, z.total, z.entry_speed_m_s * 3.6, z.mean_angle_deg, z.max_angle_deg, 100.0 * z.transition
            );
        }
        ghosts.observe(&s, &judge, &RenderPose::of(&s));
    }
    assert!(closed > 0, "no zone was judged on {track}");
    let mut files: Vec<(String, Vec<u8>)> = std::fs::read_dir(dir)
        .map(|r| {
            r.flatten()
                .map(|e| {
                    (
                        e.file_name().to_string_lossy().into_owned(),
                        std::fs::read(e.path()).unwrap(),
                    )
                })
                .collect()
        })
        .unwrap_or_default();
    files.sort();
    files
}

fn check(track: &str) {
    let base = std::env::temp_dir().join(format!("qts_zone_ghost_{track}"));
    let a = drive(track, &base.join("a"));
    let b = drive(track, &base.join("b"));
    assert!(!a.is_empty(), "no zone ghost saved on {track}");
    for (name, bytes) in &a {
        eprintln!("{name}: {} bytes", bytes.len());
        assert!(bytes.len() < 50 * 1024, "{name} is {} bytes", bytes.len());
    }
    assert_eq!(a, b, "the same run made different ghosts on {track}");
    let _ = std::fs::remove_dir_all(&base);
}

#[test]
fn harrow_zone_breakdown_and_ghosts() {
    check("harrow_drift_park");
}

#[test]
fn brackenfold_zone_breakdown_and_ghosts() {
    check("brackenfold_hill");
}
