// SPDX-License-Identifier: Apache-2.0
//! Gravel validation (D-170): the Tern GT driven onto Quarry Road's gravel
//! at 60, 100 and 140 km/h, braking and coasting, and its steering
//! response there, against the same on the Proving Ground's tarmac strip.
//! Published figures to compare with (docs in DECISIONS.md D-170):
//!   - braked on loose gravel (2 in crushed limestone), ABS off: 0.59 to
//!     0.66 g; ABS on 0.37 to 0.52 g (SAE 1999-01-1287);
//!   - coasting into deep gravel arrester beds: about 0.3 g (Ambrož et al.
//!     2020), 0.45 g at 40 mph (Laker 1966). Those beds are 300 mm of loose
//!     stone; Quarry Road is a gravel road over a hard base, so coasting
//!     there should be far gentler than a bed.

mod common;

use common::*;
use qts_core::input::InputFrame;
use qts_core::step::Simulation;
use qts_sim::ai::AiDriver;
use qts_sim::session::Session;

const G: f64 = 9.80665;

/// Starts rolling at `kmh` at (x, y) heading +x on `track`, then holds
/// `frame` until it stops, leaves `surface` or runs `max_m`: mean
/// deceleration over the run, g, and the distance, m.
fn run(
    track: &str,
    x: f64,
    y: f64,
    kmh: f64,
    frame: InputFrame,
    surface: &str,
    max_m: f64,
) -> (f64, f64, f64) {
    let mut s =
        Session::from_data(&data(), "hatch_tern_gt", track, AiDriver::session_config()).unwrap();
    let ground = s.track().ground_height(x, y);
    s.car_mut().place(x, y, 0.0, ground);
    let v0 = kmh / 3.6;
    s.car_mut().set_forward_speed(v0);
    let names: Vec<String> = s.track().surfaces().iter().map(|x| x.id.clone()).collect();
    let start = s.car().state.pos;
    let (mut d, mut v) = (0.0, v0);
    for _ in 0..20_000 {
        s.step(&frame);
        let p = s.car().state.pos;
        d = (p.x - start.x).hypot(p.y - start.y);
        v = s.car().output().speed;
        let on = names[usize::from(s.car().output().wheels[0].surface_index)] == surface;
        if v < 1.0 || !on || d > max_m {
            break;
        }
    }
    let decel = (v0 * v0 - v * v) / (2.0 * d.max(0.1)) / G;
    (decel, d, v)
}

/// Peak yaw rate in the first 0.8 s after a steering step at 60 km/h.
fn yaw_gain(track: &str, x: f64, y: f64) -> f64 {
    let mut s =
        Session::from_data(&data(), "hatch_tern_gt", track, AiDriver::session_config()).unwrap();
    let ground = s.track().ground_height(x, y);
    s.car_mut().place(x, y, 0.0, ground);
    s.car_mut().set_forward_speed(60.0 / 3.6);
    let f = InputFrame::from_analog(0.15, 0.0, 0.0, 1.0, 0.0);
    let mut peak = 0.0f64;
    for _ in 0..800 {
        s.step(&f);
        peak = peak.max(s.car().output().yaw_rate.abs());
    }
    peak
}

#[test]
fn gravel_against_tarmac_and_published_figures() {
    let brake = InputFrame::from_analog(0.0, 0.0, 1.0, 1.0, 0.0);
    let coast = InputFrame::from_analog(0.0, 0.0, 0.0, 1.0, 0.0);
    // Quarry Road's first straight: gravel, 70 m from (0, 0) heading +x.
    // The Proving Ground's strip: tarmac along +x from the origin.
    for kmh in [60.0, 100.0, 140.0] {
        let (gb, gd, gv) = run("gravel_stage", 2.0, 0.0, kmh, brake, "gravel", 66.0);
        let (tb, _, _) = run("test_track", 2.0, 0.0, kmh, brake, "tarmac", 66.0);
        let (gc, _, _) = run("gravel_stage", 2.0, 0.0, kmh, coast, "gravel", 66.0);
        let (tc, _, _) = run("test_track", 2.0, 0.0, kmh, coast, "tarmac", 66.0);
        let v0 = kmh / 3.6;
        let stop = v0 * v0 / (2.0 * gb * G);
        eprintln!(
            "{kmh:3.0} km/h: braking gravel {gb:.2} g (tarmac {tb:.2}), stop {stop:.0} m{}; coasting gravel {gc:.3} g (tarmac {tc:.3})",
            if gv > 1.0 { format!(" (worked out: {gd:.0} m on gravel, still at {:.0} km/h)", gv * 3.6) } else { " (measured)".into() }
        );
        assert!(gb < tb, "{kmh}: gravel brakes harder than tarmac");
        assert!(gc > tc, "{kmh}: gravel drags less than tarmac");
        // Braked: in or near the published loose-gravel band.
        assert!(
            (0.4..0.8).contains(&gb),
            "{kmh}: braking on gravel {gb:.2} g"
        );
        // Coasting: well under a deep arrester bed's 0.3 g on a gravel road.
        assert!(gc < 0.3, "{kmh}: coasting on gravel {gc:.3} g");
    }
    let (yg, yt) = (
        yaw_gain("gravel_stage", 2.0, 0.0),
        yaw_gain("test_track", 2.0, 0.0),
    );
    eprintln!(
        "steering step at 60 km/h: peak yaw rate gravel {yg:.3} rad/s, tarmac {yt:.3} ({:.0} %)",
        100.0 * yg / yt
    );
    assert!(yg < yt, "gravel should answer the wheel less");
}
