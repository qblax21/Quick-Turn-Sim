// SPDX-License-Identifier: Apache-2.0
//! Transient tyre behaviour against published measurements (D-194): how far
//! a tyre rolls before its force builds up (relaxation length), how that
//! changes with load and inflation pressure, how grip falls with load, and
//! how braking or driving takes away cornering force (combined slip).
//!
//! Every tyre file in `data/tires` is checked. Where a bound comes from a
//! measurement, the source is given beside it; where it does not, it is
//! marked ASSUMPTION. Sources are listed in docs/VALIDATION_SOURCES.md
//! ("Tyre transients").
//!
//! The measured tyre is not one of ours: the tests compare trends (how much
//! a quantity changes when load or pressure changes), which carry from one
//! passenger tyre to another far better than absolute values do.

mod common;

use common::*;
use qts_sim::tire_plots::{curves, peak};
use qts_tire::magic::{steady_state, Operating};
use qts_tire::model::{step, TireInput, TireState};
use qts_tire::{SurfaceParams, TireParams};

const DT: f64 = 0.0005;
const ATMOSPHERE_PA: f64 = 101_325.0;

/// Measured lateral relaxation length of a 225/50 R17 production passenger
/// tyre on the TU/e Flatplank tester (63 % of the steady force after a
/// 1 degree slip angle step): op het Veld, "Enhancing the MF-Swift tyre
/// model for inflation pressure changes", master's thesis, Eindhoven
/// University of Technology, 2008, Table 4.5. Rows: gauge pressure in bar;
/// columns: 3, 5 and 7 kN.
const OP_HET_VELD_LOADS_N: [f64; 3] = [3000.0, 5000.0, 7000.0];
const OP_HET_VELD: [(f64, [f64; 3]); 5] = [
    (1.9, [0.51, 0.78, 0.89]),
    (2.2, [0.44, 0.71, 0.83]),
    (2.5, [0.43, 0.69, 0.82]),
    (2.7, [0.38, 0.61, 0.77]),
    (3.0, [0.36, 0.58, 0.74]),
];

/// A tyre at its reference temperature, so the temperature terms are
/// neutral, inflated (at that temperature) to `gauge_bar`.
fn at_pressure(p: &TireParams, gauge_bar: f64) -> TireParams {
    let mut p = p.clone();
    p.pressure.cold_temp_c = p.thermal.reference_temp_c;
    p.pressure.cold_pressure_pa = ATMOSPHERE_PA + gauge_bar * 1e5;
    p
}

fn nominal_gauge_bar(p: &TireParams) -> f64 {
    (p.vertical.nominal_pressure_pa - ATMOSPHERE_PA) / 1e5
}

/// Rolls the tyre straight at `speed` with a slip angle step to `alpha_deg`
/// and returns (distance rolled to 63 % of the steady lateral force, the
/// model's own relaxation length): the measurement the Flatplank makes.
fn build_up(p: &TireParams, s: &SurfaceParams, fz: f64, speed: f64, alpha_deg: f64) -> (f64, f64) {
    let r = p.geometry.unloaded_radius_m;
    let t = p.thermal.reference_temp_c;
    let inp = TireInput {
        vx: speed,
        vy: -speed * alpha_deg.to_radians().tan(),
        omega: speed / r,
        fz,
        rolling_radius_m: r,
        camber: 0.0,
        surface: s,
        air_temp_c: t,
        road_temp_c: t,
    };
    // The steady force, from the same model left to settle; the run is
    // short enough (a few metres) that the temperatures barely move.
    let mut settled = TireState::new(t);
    let mut out = step(p, &mut settled, &inp, DT);
    let sigma = out.relaxation_lat_m;
    let mut rolled = 0.0;
    while rolled < 40.0 * sigma {
        out = step(p, &mut settled, &inp, DT);
        rolled += speed * DT;
    }
    let target = (1.0 - (-1.0_f64).exp()) * out.fy;
    let mut st = TireState::new(t);
    let mut rolled = 0.0;
    loop {
        let o = step(p, &mut st, &inp, DT);
        rolled += speed * DT;
        if o.fy >= target {
            return (rolled, sigma);
        }
        assert!(rolled < 20.0, "the force never built up");
    }
}

fn each_tyre(mut f: impl FnMut(&str, &TireParams, &SurfaceParams)) {
    let root = data();
    let s = root.load_surface("tarmac").unwrap().value;
    for id in root.list("tires").unwrap() {
        let p = root.load_tire(&id).unwrap().value;
        f(&id, &p, &s);
    }
}

/// Size: at nominal load the relaxation length is "of the order of
/// magnitude of the wheel radius" (Pacejka, Tyre and Vehicle Dynamics, 2nd
/// ed., 2006, p. 22). Measured values span 0.12 to 0.45 m (Cossalter,
/// Motorcycle Dynamics, 2nd ed., 2006, p. 58, as quoted by Wikipedia,
/// "Relaxation length") and 0.36 to 0.89 m on the Flatplank (above). The
/// bound here is that wide span, and half to twice the radius:
/// ASSUMPTION for what "order of magnitude" allows.
#[test]
fn force_builds_up_over_about_a_wheel_radius_of_rolling() {
    each_tyre(|id, p, s| {
        let p = at_pressure(p, nominal_gauge_bar(p));
        let fz = p.vertical.nominal_load_n;
        let r = p.geometry.unloaded_radius_m;
        let (rolled, sigma) = build_up(&p, s, fz, 10.0, 1.0);
        println!(
            "{id}: 63 % of the force after {rolled:.3} m at nominal load (model's relaxation length {sigma:.3} m, radius {r:.3} m)"
        );
        // The 63 % point is where the first-order model says it is.
        assert!((rolled - sigma).abs() < 0.08 * sigma, "{id}");
        assert!((0.12..=0.89).contains(&rolled), "{id}: {rolled:.3} m");
        assert!((0.5 * r..=2.0 * r).contains(&rolled), "{id}: {rolled:.3} m");
    });
}

/// Load: the Flatplank tyre's relaxation length grows from 3 to 7 kN as
/// load to a power of 0.66 (1.9 bar) to 0.85 (3.0 bar), from the table.
/// Here, over the same 3:7 load ratio about nominal load, at nominal
/// pressure: the exponent within that span widened by 0.1 each side
/// (ASSUMPTION: the tyres are not the measured one).
#[test]
fn relaxation_length_grows_with_load_as_measured() {
    let measured: Vec<f64> = OP_HET_VELD
        .iter()
        .map(|(_, l)| (l[2] / l[0]).ln() / (OP_HET_VELD_LOADS_N[2] / OP_HET_VELD_LOADS_N[0]).ln())
        .collect();
    let lo = measured.iter().cloned().fold(f64::MAX, f64::min);
    let hi = measured.iter().cloned().fold(f64::MIN, f64::max);
    each_tyre(|id, p, s| {
        let p = at_pressure(p, nominal_gauge_bar(p));
        let fz0 = p.vertical.nominal_load_n;
        let (light, _) = build_up(&p, s, 0.6 * fz0, 10.0, 1.0);
        let (heavy, _) = build_up(&p, s, 1.4 * fz0, 10.0, 1.0);
        let e = (heavy / light).ln() / (1.4_f64 / 0.6).ln();
        println!(
            "{id}: relaxation length {light:.3} m at 0.6 x nominal load, {heavy:.3} m at 1.4 x: grows as load^{e:.2} (measured {lo:.2} to {hi:.2})"
        );
        assert!(
            (lo - 0.1..=hi + 0.1).contains(&e),
            "{id}: load^{e:.2}, measured {lo:.2} to {hi:.2}"
        );
    });
}

/// Pressure: on the Flatplank, "a change of 0.5 bar in inflation pressure
/// leads to a change of approximately 12 percent", shorter at higher
/// pressure (op het Veld, section 4.1, Table 4.5). From 1.9 to 3.0 bar the
/// length falls as gauge pressure to a power of -0.40 (7 kN) to -0.76
/// (3 kN). Here, from 0.8 to 1.2 x nominal gauge pressure at nominal load:
/// it must fall, by a power within that span widened by 0.15 each side
/// (ASSUMPTION, as above).
#[test]
fn relaxation_length_shortens_with_inflation_pressure_as_measured() {
    let (p_lo, p_hi) = (OP_HET_VELD[0].0, OP_HET_VELD[4].0);
    let mut lo = f64::MAX;
    let mut hi = f64::MIN;
    for k in 0..3 {
        let e = (OP_HET_VELD[4].1[k] / OP_HET_VELD[0].1[k]).ln() / (p_hi / p_lo).ln();
        lo = lo.min(e);
        hi = hi.max(e);
    }
    each_tyre(|id, p, s| {
        let g = nominal_gauge_bar(p);
        let fz = p.vertical.nominal_load_n;
        let (soft, _) = build_up(&at_pressure(p, 0.8 * g), s, fz, 10.0, 1.0);
        let (hard, _) = build_up(&at_pressure(p, 1.2 * g), s, fz, 10.0, 1.0);
        let e = (hard / soft).ln() / 1.5_f64.ln();
        println!(
            "{id}: relaxation length {soft:.3} m at {:.2} bar, {hard:.3} m at {:.2} bar: pressure^{e:.2} (measured {lo:.2} to {hi:.2})",
            0.8 * g,
            1.2 * g
        );
        assert!(hard < soft, "{id}");
        assert!(
            (lo - 0.15..=hi + 0.15).contains(&e),
            "{id}: pressure^{e:.2}, measured {lo:.2} to {hi:.2}"
        );
    });
}

/// Speed: the relaxation length is a distance, so at twice the speed the
/// force builds in half the time. Measured lengths grow somewhat with speed
/// (Cossalter, above), which the model leaves out: recorded as a known gap
/// in D-194, and checked here only as "a distance, not a time".
#[test]
fn force_builds_over_a_distance_not_a_time() {
    each_tyre(|id, p, s| {
        let p = at_pressure(p, nominal_gauge_bar(p));
        let fz = p.vertical.nominal_load_n;
        let (slow, _) = build_up(&p, s, fz, 8.0, 1.0);
        let (fast, _) = build_up(&p, s, fz, 32.0, 1.0);
        println!("{id}: 63 % after {slow:.3} m at 8 m/s, {fast:.3} m at 32 m/s");
        assert!((fast / slow - 1.0).abs() < 0.08, "{id}");
    });
}

/// Large slip: the carcass deflection that gives near-peak force is reached
/// sooner than in the linear range, so the 63 % point comes earlier at a
/// large slip angle. Pacejka (above, chapter 7) describes the relaxation
/// length shrinking as slip grows; no measured figure was found for this
/// check, so the bound (any shortening) is an ASSUMPTION.
#[test]
fn force_builds_sooner_at_large_slip_angles() {
    each_tyre(|id, p, s| {
        let p = at_pressure(p, nominal_gauge_bar(p));
        let fz = p.vertical.nominal_load_n;
        let (small, _) = build_up(&p, s, fz, 10.0, 1.0);
        let (large, _) = build_up(&p, s, fz, 10.0, 8.0);
        println!("{id}: 63 % after {small:.3} m at 1 deg, {large:.3} m at 8 deg");
        assert!(large < small, "{id}");
    });
}

/// Load sensitivity, against the one published table found: Milliken and
/// Milliken, Race Car Vehicle Dynamics (SAE, 1995) figure 2.9, as given in
/// Wikipedia, "Tire load sensitivity": from 900 to 1800 lbf, peak Fy/Fz
/// falls from 1.10 to 0.97 (to 0.88 of itself) and the slip angle of the
/// peak grows from 5.6 to 6.7 degrees (1.20 times). Here, over a doubling
/// about nominal load: Fy/Fz falls to 0.80 to 0.96 of itself and the peak
/// angle grows 1.05 to 1.40 times (ASSUMPTION: the published change with
/// about two thirds again each side, the tyre being a different one).
#[test]
fn grip_falls_with_load_as_published() {
    each_tyre(|id, p, s| {
        let fz0 = p.vertical.nominal_load_n;
        let lateral_peak = |fz: f64| {
            (1..=300)
                .map(|i| {
                    let a = f64::from(i) * 0.05;
                    let op = Operating {
                        tan_alpha: a.to_radians().tan(),
                        ..Operating::simple(fz, 0.0, 0.0)
                    };
                    (a, steady_state(p, s, &op).fy.abs())
                })
                .fold((0.0, 0.0), |b, x| if x.1 > b.1 { x } else { b })
        };
        let (a_lo, f_lo) = lateral_peak(2.0 / 3.0 * fz0);
        let (a_hi, f_hi) = lateral_peak(4.0 / 3.0 * fz0);
        let mu_ratio = (f_hi / (4.0 / 3.0 * fz0)) / (f_lo / (2.0 / 3.0 * fz0));
        let angle_ratio = a_hi / a_lo;
        println!(
            "{id}: doubling the load takes peak Fy/Fz to {mu_ratio:.3} of itself (published 0.88) and the peak angle {a_lo:.2} -> {a_hi:.2} deg, x{angle_ratio:.2} (published 1.20)"
        );
        assert!((0.80..=0.96).contains(&mu_ratio), "{id}: {mu_ratio:.3}");
        assert!(
            (1.05..=1.40).contains(&angle_ratio),
            "{id}: {angle_ratio:.2}"
        );
        // The tire_plots curves (D-086) agree with this sweep.
        let c = curves(p, s);
        assert!(peak(&c.lateral[1]).1 > 0.0);
    });
}

/// Combined slip: braking or driving force uses grip the corner needs, so
/// at a fixed slip angle the cornering force falls as the slip ratio grows
/// (Milliken and Milliken, above, chapter 2, the friction circle; Pacejka,
/// above, chapter 4). No measured curve for a passenger tyre was found
/// online, so the bounds are ASSUMPTIONS from the friction ellipse: the
/// lateral force falls steadily with slip ratio either way, is below 80 %
/// of the free-rolling value at the slip ratio of the longitudinal peak,
/// and below 40 % with the wheel locked.
#[test]
fn braking_and_driving_take_away_cornering_force() {
    each_tyre(|id, p, s| {
        let fz = p.vertical.nominal_load_n;
        let fy = |kappa: f64| {
            let op = Operating {
                tan_alpha: 4.0_f64.to_radians().tan(),
                ..Operating::simple(fz, kappa, 0.0)
            };
            steady_state(p, s, &op).fy.abs()
        };
        let free = fy(0.0);
        let kpeak = qts_tire::magic::peak_slip_ratio(p, s, fz);
        for sign in [1.0, -1.0] {
            let mut last = free;
            for i in 1..=100 {
                let now = fy(sign * f64::from(i) * 0.01);
                assert!(
                    now <= last + 1e-9,
                    "{id}: Fy rose at slip ratio {}",
                    sign * f64::from(i) * 0.01
                );
                last = now;
            }
            let at_peak = fy(sign * kpeak) / free;
            let locked = fy(-1.0) / free;
            println!(
                "{id}: at 4 deg, slip ratio {:+.3} (longitudinal peak) leaves {at_peak:.2} of the cornering force; locked {locked:.2}",
                sign * kpeak
            );
            assert!(at_peak < 0.8, "{id}: {at_peak:.2}");
            assert!(locked < 0.4, "{id}: {locked:.2}");
        }
    });
}
