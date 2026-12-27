// SPDX-License-Identifier: Apache-2.0
//! Cold-to-hot grip, per car (D-205). For each car's front and rear tyre,
//! the peak lateral friction (peak |Fy| / Fz over a 0 to 15 degree slip
//! sweep, nominal load and pressure, on tarmac) at tread temperatures from
//! cold to overheated, through the same Magic Formula and thermal model the
//! car drives on. Every car ships on summer road tyres, the class the
//! published curve comes from (Goodyear Flat-Trac, 30 to 70 C: about 10 %
//! less grip at 70 C than at 30 C; Singh and Sivaramakrishnan,
//! arXiv:2305.18422). The check holds each tyre to that figure; the other
//! temperatures are reported, and marked unverified in docs/TYRE_HEAT.md.

mod common;

use common::*;
use qts_sim::session::SessionAssets;
use qts_sim::tyre_rig::point;
use qts_tire::TireParams;

/// Tread temperatures, °C: a cold morning, the curve's measured range
/// (30 to 70), and past the overheat fade's start.
const TEMPS: [f64; 6] = [10.0, 20.0, 30.0, 50.0, 70.0, 100.0];

fn peak_mu(p: &TireParams, surface: &qts_tire::SurfaceParams, temp: f64) -> f64 {
    let load = p.vertical.nominal_load_n;
    (0..=150)
        .map(|i| point(p, surface, load, temp, 1.0, false, i as f64 * 0.1).force_n / load)
        .fold(0.0, f64::max)
}

#[test]
fn each_car_loses_about_a_tenth_of_its_grip_from_30_to_70_c() {
    let root = data();
    let surface = root.load_surface("tarmac").unwrap().value;
    let mut fails = Vec::new();
    eprintln!("car, axle, tyre: peak lateral mu at {TEMPS:?} C, relative to 30 C");
    for car in CARS {
        let assets = SessionAssets::load(&root, car, "test_track").unwrap();
        for (axle, p) in [("front", &assets.tire_front), ("rear", &assets.tire_rear)] {
            let mu: Vec<f64> = TEMPS.iter().map(|&t| peak_mu(p, &surface, t)).collect();
            let at30 = mu[2];
            let rel: Vec<String> = mu.iter().map(|m| format!("{:.3}", m / at30)).collect();
            eprintln!("{car}, {axle}, {}: mu30 {at30:.3}; {}", p.id, rel.join(" "));
            let drop70 = 1.0 - mu[4] / at30;
            // Published: about 10 % from 30 to 70 C. Held to 7 to 13 %.
            if !(0.07..=0.13).contains(&drop70) {
                fails.push(format!(
                    "{car} {axle}: {:.1} % less grip at 70 C than 30 C",
                    drop70 * 100.0
                ));
            }
            // Grip falls through the measured range, and further when
            // overheated.
            if !(mu[3] < at30 && mu[4] < mu[3] && mu[5] < mu[4]) {
                fails.push(format!(
                    "{car} {axle}: grip does not fall from 30 to 100 C: {rel:?}"
                ));
            }
        }
    }
    assert!(fails.is_empty(), "{fails:#?}");
}
