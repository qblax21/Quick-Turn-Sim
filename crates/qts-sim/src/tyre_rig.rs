// SPDX-License-Identifier: Apache-2.0
//! The tyre test rig (D-165): each compound's steady-state forces swept
//! over slip angle and slip ratio at several loads, temperatures and
//! pressures, as a flat-track machine would measure them. The forces come
//! from the same Magic Formula and thermal model the car uses; until they
//! are checked against measured data they are PLACEHOLDER, as the tyre
//! files say.

use crate::tire_plots::op_with;
use qts_tire::{steady_state, SurfaceParams, ThermalState, TireParams};

/// Loads swept, as shares of the tyre's nominal load.
pub const LOAD_SHARES: [f64; 3] = [0.5, 1.0, 1.5];
/// Tread temperatures swept, °C: cold, the grip window's optimum (D-109),
/// and hot, past the fade's start (D-150).
pub const TEMPS_C: [f64; 3] = [10.0, 30.0, 90.0];
/// The optimum, where the solid curves are drawn.
pub const OPTIMUM_C: f64 = 30.0;
/// Pressures swept, as shares of the nominal pressure.
pub const PRESSURE_SHARES: [f64; 3] = [0.9, 1.0, 1.1];
/// Slip angle sweep, degrees.
pub const ALPHA_MAX_DEG: f64 = 15.0;
/// Slip ratio sweep.
pub const KAPPA_MAX: f64 = 0.3;
/// Steps in each sweep.
pub const STEPS: usize = 30;

/// One point of a sweep.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct RigPoint {
    /// Vertical load, N.
    pub load_n: f64,
    /// Tread temperature, °C.
    pub temp_c: f64,
    /// Inflation pressure, kPa (absolute, as the tyre file gives it).
    pub pressure_kpa: f64,
    /// True for a slip-ratio sweep (longitudinal), false for slip angle.
    pub longitudinal: bool,
    /// Slip angle in degrees, or slip ratio.
    pub slip: f64,
    /// Force in the sweep's direction, N.
    pub force_n: f64,
    /// Aligning moment, N·m (slip-angle sweeps).
    pub mz_nm: f64,
}

/// The force at one operating point.
pub fn point(
    p: &TireParams,
    surface: &SurfaceParams,
    load: f64,
    temp_c: f64,
    pressure_share: f64,
    longitudinal: bool,
    slip: f64,
) -> RigPoint {
    let thermal = ThermalState::uniform(temp_c);
    let mut o = if longitudinal {
        op_with(load, slip, 0.0)
    } else {
        op_with(load, 0.0, slip)
    };
    o.grip_factor = thermal.grip_factor(&p.thermal);
    o.stiffness_factor = thermal.stiffness_factor(&p.thermal);
    o.dpi = pressure_share - 1.0;
    let f = steady_state(p, surface, &o);
    RigPoint {
        load_n: load,
        temp_c,
        pressure_kpa: p.vertical.nominal_pressure_pa * pressure_share / 1000.0,
        longitudinal,
        slip,
        force_n: if longitudinal { f.fx } else { f.fy.abs() },
        mz_nm: f.mz,
    }
}

/// Every sweep for one compound.
pub fn sweep(p: &TireParams, surface: &SurfaceParams) -> Vec<RigPoint> {
    let fz0 = p.vertical.nominal_load_n;
    let mut out = Vec::new();
    for share in LOAD_SHARES {
        for temp in TEMPS_C {
            for ps in PRESSURE_SHARES {
                for longitudinal in [false, true] {
                    let max = if longitudinal {
                        KAPPA_MAX
                    } else {
                        ALPHA_MAX_DEG
                    };
                    for i in 0..=STEPS {
                        let slip = max * i as f64 / STEPS as f64;
                        out.push(point(p, surface, share * fz0, temp, ps, longitudinal, slip));
                    }
                }
            }
        }
    }
    out
}

/// The sweep as CSV.
pub fn csv(points: &[RigPoint]) -> String {
    let mut s = String::from("sweep,load_n,temp_c,pressure_kpa,slip,force_n,mz_nm\n");
    for q in points {
        s += &format!(
            "{},{:.0},{:.0},{:.1},{:.4},{:.1},{:.2}\n",
            if q.longitudinal {
                "slip_ratio"
            } else {
                "slip_angle_deg"
            },
            q.load_n,
            q.temp_c,
            q.pressure_kpa,
            q.slip,
            q.force_n,
            q.mz_nm
        );
    }
    s
}

/// A small SVG: lateral force against slip angle (left) and longitudinal
/// against slip ratio (right), as friction (force / load). Solid lines are
/// the three loads at the optimum temperature and nominal pressure; dashed, the three
/// temperatures at nominal load and pressure.
pub fn svg(points: &[RigPoint], title: &str) -> String {
    let (w, h, pad) = (900.0, 360.0, 40.0);
    let pw = (w - 3.0 * pad) / 2.0;
    let ph = h - 2.0 * pad - 20.0;
    let mu_max = points
        .iter()
        .map(|q| q.force_n / q.load_n.max(1.0))
        .fold(0.0, f64::max)
        .max(0.1)
        * 1.1;
    let colours = ["#2a6fdb", "#2b9348", "#d1495b"];
    let mut s = format!(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{w}\" height=\"{h}\" font-family=\"sans-serif\" font-size=\"11\">\
         <rect width=\"100%\" height=\"100%\" fill=\"#fff\"/>\
         <text x=\"{pad}\" y=\"18\" font-size=\"13\">{title} (PLACEHOLDER until validated)</text>"
    );
    for (panel, longitudinal) in [(0.0, false), (1.0, true)] {
        let x0 = pad + panel * (pw + pad);
        let y0 = pad + 10.0;
        let max = if longitudinal {
            KAPPA_MAX
        } else {
            ALPHA_MAX_DEG
        };
        s += &format!(
            "<rect x=\"{x0}\" y=\"{y0}\" width=\"{pw}\" height=\"{ph}\" fill=\"none\" stroke=\"#999\"/>\
             <text x=\"{}\" y=\"{}\">{}</text><text x=\"{}\" y=\"{}\">mu {mu_max:.2}</text>",
            x0 + 4.0,
            y0 + ph + 14.0,
            if longitudinal { format!("slip ratio 0 to {KAPPA_MAX}") } else { format!("slip angle 0 to {ALPHA_MAX_DEG} deg") },
            x0 + 4.0,
            y0 + 12.0
        );
        let mut line = |pick: &dyn Fn(&RigPoint) -> bool, colour: &str, dash: bool| {
            let pts: Vec<String> = points
                .iter()
                .filter(|q| q.longitudinal == longitudinal && pick(q))
                .map(|q| {
                    format!(
                        "{:.1},{:.1}",
                        x0 + pw * q.slip / max,
                        y0 + ph - ph * (q.force_n / q.load_n.max(1.0)) / mu_max
                    )
                })
                .collect();
            s += &format!(
                "<polyline fill=\"none\" stroke=\"{colour}\" stroke-width=\"1.5\"{} points=\"{}\"/>",
                if dash { " stroke-dasharray=\"4 3\"" } else { "" },
                pts.join(" ")
            );
        };
        let loads: Vec<f64> = dedup(points.iter().map(|q| q.load_n));
        let mid_load = loads[loads.len() / 2];
        for (k, load) in loads.iter().enumerate() {
            line(
                &|q: &RigPoint| q.load_n == *load && q.temp_c == OPTIMUM_C && is_nominal(q, points),
                colours[k % 3],
                false,
            );
        }
        for (k, temp) in [TEMPS_C[0], TEMPS_C[2]].iter().enumerate() {
            line(
                &|q: &RigPoint| q.load_n == mid_load && q.temp_c == *temp && is_nominal(q, points),
                colours[(k * 2) % 3],
                true,
            );
        }
    }
    s += &format!(
        "<text x=\"{pad}\" y=\"{}\">solid: loads (blue low, green nominal, red high) at 30 C; dashed: nominal load at 10 C (blue) and 90 C (red); nominal pressure</text></svg>",
        h - 8.0
    );
    s
}

fn is_nominal(q: &RigPoint, points: &[RigPoint]) -> bool {
    let ps: Vec<f64> = dedup(points.iter().map(|p| p.pressure_kpa));
    (q.pressure_kpa - ps[ps.len() / 2]).abs() < 1e-6
}

fn dedup(values: impl Iterator<Item = f64>) -> Vec<f64> {
    let mut v: Vec<f64> = values.collect();
    v.sort_by(f64::total_cmp);
    v.dedup();
    v
}
