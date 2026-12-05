// SPDX-License-Identifier: Apache-2.0
//! The tyre rig (D-165): the sweeps are complete, the curves have their
//! expected shape, and temperature and pressure move them the way the
//! model says.

mod common;

use common::*;
use qts_sim::tyre_rig::{csv, point, sweep, STEPS};

#[test]
fn every_compound_sweeps_and_behaves() {
    let root = data();
    let surface = root.load_surface("tarmac").unwrap().value;
    for id in root.list("tires").unwrap() {
        let p = root.load_tire(&id).unwrap().value;
        let pts = sweep(&p, &surface);
        assert_eq!(pts.len(), 3 * 3 * 3 * 2 * (STEPS + 1), "{id}");
        assert_eq!(csv(&pts).lines().count(), pts.len() + 1);
        let fz = p.vertical.nominal_load_n;
        // No force at no slip; a rising then levelling curve.
        let at = |deg: f64| point(&p, &surface, fz, 30.0, 1.0, false, deg).force_n / fz;
        assert!(at(0.0).abs() < 0.02, "{id}: {:.3} at 0 deg", at(0.0));
        assert!(
            at(2.0) < at(6.0) && at(6.0) > 0.8,
            "{id}: {:.2} {:.2}",
            at(2.0),
            at(6.0)
        );
        // Most grip at the window's optimum (D-109): less cold, and less
        // hot past the fade's start (D-150).
        let f = |t: f64| point(&p, &surface, fz, t, 1.0, false, 8.0).force_n;
        let (cold, best, hot) = (f(10.0), f(30.0), f(90.0));
        assert!(
            cold < best && hot < best,
            "{id}: {cold:.0} / {best:.0} / {hot:.0} N"
        );
        eprintln!(
            "{id}: mu at 6 deg {:.2}; at 8 deg 10 C {:.3}, 90 C {:.3} of 30 C",
            at(6.0),
            cold / best,
            hot / best
        );
    }
}
