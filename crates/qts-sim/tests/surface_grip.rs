// SPDX-License-Identifier: Apache-2.0
//! Surface grip sanity (D-188). Two checks:
//!
//! 1. Tyre level: for every tyre file and every surface file, the peak
//!    friction coefficient (lateral and longitudinal, nominal load,
//!    nominal pressure, tread at its neutral temperature) stays in a dry-
//!    weather range for that surface. The ranges and their sources are in
//!    `RANGES`; anything not backed by a published figure says GUESS.
//! 2. Car level: every car, on a flat world made of one surface, can
//!    never beat the same car on clean tarmac on a skidpad (steady
//!    lateral g), under braking from 80 km/h or pulling away to 60 km/h;
//!    and on loose ground it never brakes harder than 0.68 g.
//!
//! The rubbered-in racing line has no surface of its own: it is drawn by
//! the front end over tarmac and grips as tarmac (D-061). That is checked
//! below too, so a rubber surface added later must come with a range.

mod common;

use common::*;
use qts_core::input::InputFrame;
use qts_core::step::Simulation;
use qts_sim::session::{Session, SessionAssets};
use qts_sim::track::Track;
use qts_tire::magic::{steady_state, Operating};
use qts_tire::params::{SurfaceParams, TireParams};

const G: f64 = 9.80665;

/// Allowed peak friction coefficient (absolute) and share of the same
/// tyre's tarmac peak, per surface, dry. Each with where it comes from.
struct Range {
    surface: &'static str,
    mu: (f64, f64),
    share: (f64, f64),
    source: &'static str,
}

const RANGES: &[Range] = &[
    Range {
        surface: "tarmac",
        mu: (0.85, 1.35),
        share: (1.0, 1.0),
        source: "dry asphalt peak 0.8 to 0.9 for a generic tyre (hpwizard.com friction table); \
                 road-legal summer and performance tyres reach about 0.9 to 1.15 g on a \
                 magazine skidpad with load transfer losses, so the tyre itself a little more. \
                 Upper bound 1.35 is a GUESS for a sticky street tyre",
    },
    Range {
        surface: "kerb",
        mu: (0.65, 1.2),
        share: (0.75, 0.95),
        source: "GUESS: painted concrete kerbs, dry, 0.8 to 0.9 of tarmac is the usual sim \
                 assumption; no published tyre figure found",
    },
    Range {
        surface: "painted_line",
        mu: (0.5, 1.2),
        share: (0.55, 1.0),
        source: "pendulum tests: road paint 45 against 80 BPN for asphalt (Alaska DOT 2018), \
                 40 to 45 PTV against 42 to 64 (SWARCO), a ratio of about 0.56 to 1.0; a \
                 pendulum is not a tyre, so only a guide",
    },
    Range {
        surface: "gravel",
        mu: (0.35, 0.75),
        share: (0.35, 0.75),
        source: "loose gravel braking 0.37 to 0.66 g with and without ABS (SAE 1999-01-1287); \
                 the tyre's own peak is taken from the same band, the plough adds on top",
    },
    Range {
        surface: "dirt",
        mu: (0.3, 0.8),
        share: (0.3, 0.8),
        source: "dry earth road about 0.68 against 0.8 to 0.9 for dry asphalt (hpwizard.com); \
                 a soft verge less. Lower bound is a GUESS",
    },
    Range {
        surface: "grass",
        mu: (0.2, 0.65),
        share: (0.2, 0.65),
        source: "GUESS: no published dry-grass figure for car tyres found; below bare earth \
                 (0.68), and clover gives about 60 % of rye-grass's braking friction (TRID \
                 783691), so the band is wide",
    },
];

fn tyres() -> Vec<TireParams> {
    let dir = repo_root().join("data/tires");
    let mut ids: Vec<String> = std::fs::read_dir(dir)
        .unwrap()
        .filter_map(|e| {
            let p = e.unwrap().path();
            (p.extension()? == "toml").then(|| p.file_stem().unwrap().to_string_lossy().into())
        })
        .collect();
    ids.sort();
    assert!(!ids.is_empty());
    ids.iter()
        .map(|id| data().load_tire(id).unwrap().value)
        .collect()
}

fn surfaces() -> Vec<SurfaceParams> {
    data()
        .load_all_surfaces()
        .unwrap()
        .into_iter()
        .map(|s| s.value)
        .collect()
}

/// Peak |Fy|/Fz over slip angle and peak Fx/Fz over slip ratio, at the
/// tyre's nominal load, on `surface`.
fn peak_mu(t: &TireParams, surface: &SurfaceParams) -> (f64, f64) {
    let fz = t.vertical.nominal_load_n;
    let (mut lat, mut lon) = (0.0f64, 0.0f64);
    for i in 1..=400 {
        let alpha = (i as f64 * 0.1).to_radians();
        lat = lat.max(
            steady_state(t, surface, &Operating::simple(fz, 0.0, alpha))
                .fy
                .abs()
                / fz,
        );
        let kappa = i as f64 * 0.0025;
        lon = lon.max(steady_state(t, surface, &Operating::simple(fz, kappa, 0.0)).fx / fz);
    }
    (lat, lon)
}

#[test]
fn every_surface_has_a_range_and_the_rubbered_line_is_tarmac() {
    for s in surfaces() {
        assert!(
            RANGES.iter().any(|r| r.surface == s.id),
            "surface `{}` has no grip range in this test: add one, with a source",
            s.id
        );
        assert!(
            !s.id.contains("rubber"),
            "a rubber surface now exists; D-061 says the rubbered line grips as tarmac"
        );
    }
}

#[test]
fn peak_friction_per_tyre_and_surface_is_in_range() {
    let surf = surfaces();
    let tarmac = surf.iter().find(|s| s.id == "tarmac").unwrap();
    let mut bad = Vec::new();
    for t in tyres() {
        let (lat0, lon0) = peak_mu(&t, tarmac);
        for s in &surf {
            let r = RANGES.iter().find(|r| r.surface == s.id).unwrap();
            let (lat, lon) = peak_mu(&t, s);
            for (dir, mu, base) in [("lateral", lat, lat0), ("longitudinal", lon, lon0)] {
                let share = mu / base;
                let ok = (r.mu.0..=r.mu.1).contains(&mu)
                    && (r.share.0 - 1e-9..=r.share.1 + 1e-9).contains(&share);
                eprintln!(
                    "{:<22} {:<13} {dir:<12} mu {mu:.3} ({:.0} % of tarmac){}",
                    t.id,
                    s.id,
                    share * 100.0,
                    if ok { "" } else { "  OUT OF RANGE" }
                );
                if !ok {
                    bad.push(format!(
                        "{} on {} {dir}: mu {mu:.3}, {:.0} % of tarmac; allowed {:?} and {:?} of tarmac ({})",
                        t.id,
                        s.id,
                        share * 100.0,
                        r.mu,
                        r.share,
                        r.source
                    ));
                }
            }
        }
    }
    assert!(bad.is_empty(), "out of range:\n{}", bad.join("\n"));
}

/// A session on a flat world that is `surface` everywhere: the Proving
/// Ground with its regions, cones and walls taken away.
fn flat(car: &str, surface: &str) -> Session {
    let root = data();
    let mut assets = SessionAssets::load(&root, car, "test_track").unwrap();
    let (mut def, _) = root.load_track("test_track").unwrap();
    def.default_surface = surface.into();
    def.regions.clear();
    def.cones.clear();
    let table: Vec<SurfaceParams> = surfaces();
    assets.track = Track::new(def, table).unwrap();
    let config = qts_sim::session::SessionConfig {
        assists: qts_vehicle::Assists {
            auto_clutch: true,
            auto_shift: true,
            traction_control: true,
            engine_damage: false,
        },
        ..Default::default()
    };
    let mut s = Session::new(assets, config).unwrap();
    s.car_mut().place(0.0, 0.0, 0.0, 0.0);
    s
}

/// Steady lateral g on a skidpad: held near 45 km/h while the steering is
/// wound on slowly; the best 0.5 s average of lateral acceleration while
/// the body slip angle stays under 12 degrees (not spinning).
fn skidpad(car: &str, surface: &str) -> f64 {
    let mut s = flat(car, surface);
    let target = 45.0 / 3.6;
    s.car_mut().set_forward_speed(target);
    let steps = 30_000;
    let mut window = std::collections::VecDeque::new();
    let (mut sum, mut best) = (0.0f64, 0.0f64);
    for i in 0..steps {
        let o = s.car().output();
        let err = target - o.speed;
        let throttle = (0.25 + 0.6 * err).clamp(0.0, 1.0);
        let brake = (-0.3 * err).clamp(0.0, 1.0);
        let steer = 0.6 * i as f64 / steps as f64;
        s.step(&InputFrame::from_analog(steer, throttle, brake, 0.0, 0.0));
        let o = s.car().output();
        let slip = o.vel_body[1].atan2(o.vel_body[0].abs().max(0.1)).abs();
        let a = if slip < 12f64.to_radians() {
            o.accel_body[1].abs()
        } else {
            0.0
        };
        window.push_back(a);
        sum += a;
        if window.len() > 500 {
            sum -= window.pop_front().unwrap();
            best = best.max(sum / 500.0);
        }
    }
    best / G
}

/// Mean deceleration from 80 km/h to 10 km/h on full brakes, g.
fn braking(car: &str, surface: &str) -> f64 {
    let mut s = flat(car, surface);
    let v0 = 80.0 / 3.6;
    s.car_mut().set_forward_speed(v0);
    let start = s.car().state.pos;
    let f = InputFrame::from_analog(0.0, 0.0, 1.0, 0.0, 0.0);
    let mut v = v0;
    for _ in 0..20_000 {
        s.step(&f);
        v = s.car().output().speed;
        if v < 10.0 / 3.6 {
            break;
        }
    }
    let p = s.car().state.pos;
    let d = (p.x - start.x).hypot(p.y - start.y);
    (v0 * v0 - v * v) / (2.0 * d) / G
}

/// Seconds from rest to 60 km/h, the throttle fed in by a driver who
/// holds the driven wheels near 12 % slip (traction control on where the
/// car has it). Flat out, the Kestrel (locked differential, no traction
/// control) spins on every surface with nobody correcting it, so a plain
/// full-throttle run measures the spin, not the grip.
fn pull_away(car: &str, surface: &str) -> f64 {
    let mut s = flat(car, surface);
    let mut throttle: f64 = 1.0;
    for i in 0..30_000 {
        s.step(&InputFrame::from_analog(0.0, throttle, 0.0, 0.0, 0.0));
        let o = s.car().output();
        if o.speed >= 60.0 / 3.6 {
            return i as f64 * 0.001;
        }
        let slip = o.wheels.iter().map(|w| w.slip_ratio).fold(0.0f64, f64::max);
        throttle = (throttle + if slip > 0.12 { -0.01 } else { 0.004 }).clamp(0.05, 1.0);
    }
    f64::INFINITY
}

#[test]
fn no_surface_beats_clean_tarmac_on_a_skidpad_braking_or_pulling_away() {
    let names: Vec<String> = surfaces().into_iter().map(|s| s.id).collect();
    let mut bad = Vec::new();
    for car in [
        "coupe_kestrel_rc",
        "hatch_tern_gt",
        "hatch_tern_gt_lsd",
        "sedan_halden_e4",
    ] {
        let (sk0, br0, pa0) = (
            skidpad(car, "tarmac"),
            braking(car, "tarmac"),
            pull_away(car, "tarmac"),
        );
        eprintln!(
            "{car:<18} tarmac        skidpad {sk0:.2} g, braking {br0:.2} g, 0-60 {pa0:.2} s"
        );
        for s in names.iter().filter(|s| *s != "tarmac") {
            let (sk, br, pa) = (skidpad(car, s), braking(car, s), pull_away(car, s));
            eprintln!("{car:<18} {s:<13} skidpad {sk:.2} g, braking {br:.2} g, 0-60 {pa:.2} s");
            // 1 % allowance for the sampling noise of road roughness.
            if sk > sk0 * 1.01 {
                bad.push(format!(
                    "{car} on {s}: skidpad {sk:.3} g beats tarmac {sk0:.3} g"
                ));
            }
            if br > br0 * 1.01 {
                bad.push(format!(
                    "{car} on {s}: braking {br:.3} g beats tarmac {br0:.3} g"
                ));
            }
            // Loose ground, wheels locked or not: no more than a dry earth
            // road's 0.68 (hpwizard.com) and loose gravel's 0.66 with ABS off
            // (SAE 1999-01-1287), with the plough included.
            if ["gravel", "dirt", "grass"].contains(&s.as_str()) && br > 0.68 {
                bad.push(format!(
                    "{car} on {s}: braking {br:.3} g, over 0.68 g for loose ground"
                ));
            }
            if !pa.is_finite() {
                bad.push(format!("{car} on {s}: never reached 60 km/h"));
            }
            if pa < pa0 * 0.99 {
                bad.push(format!(
                    "{car} on {s}: 0-60 {pa:.2} s beats tarmac {pa0:.2} s"
                ));
            }
        }
    }
    assert!(bad.is_empty(), "{}", bad.join("\n"));
}
