// SPDX-License-Identifier: Apache-2.0
//! Contact between two cars (D-144).
//!
//! Each body is a rectangle seen from above, as for trees and barriers.
//! Where a corner of one is inside the other, a stiff spring and damper
//! push them apart along the nearest side, with sliding friction across
//! it. The force acts on the sprung body at bumper height, so it rolls the
//! body on its springs and the tyres take it to the road: a nudge on the
//! rear quarter can swing the car round, a lean side by side shows up as
//! roll and lost grip. It is not a rigid stop.
//!
//! Both pushes are worked out from the two states at the start of a tick
//! and applied in that tick's steps, so the two cars stay in step and the
//! result does not depend on which is stepped first. Each session's push
//! is stored in its replay with the input frame, so a replay of the
//! player's car reproduces without the computer's car.
//!
//! The stiffness, damping, friction and height are unverified: chosen so
//! that a 5 m/s side swipe stops within about 0.15 m and bounces a little,
//! not measured from a car.

use crate::session::Session;
use qts_core::math::fm;
use qts_core::step::Simulation;

/// Spring rate of the bodies in contact, N/m. Unverified.
pub const STIFFNESS_N_PER_M: f64 = 8.0e5;
/// Damping across the contact, N·s/m. Unverified: about 0.3 of critical
/// for two 1300 kg cars.
pub const DAMPING_N_S_PER_M: f64 = 1.4e4;
/// Friction of body panels sliding on each other. Unverified.
pub const FRICTION: f64 = 0.3;
/// Speed over which the friction builds up, m/s, so it does not chatter.
const FRICTION_SPEED_M_S: f64 = 0.3;
/// Height of the contact above the road, m: about bumper and sill height.
/// Unverified.
pub const HEIGHT_M: f64 = 0.45;
/// Largest force through one corner, N, so a deep overlap (a corner
/// driven well into the other body in one tick) does not throw the cars
/// apart. Unverified.
pub const MAX_FORCE_N: f64 = 1.5e5;
/// Height difference beyond which the two cars cannot touch, m.
const MAX_HEIGHT_GAP_M: f64 = 1.0;

/// One tick's contact between two cars.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Contact {
    /// Deepest overlap, m.
    pub depth_m: f64,
    /// Size of the force between them, N.
    pub force_n: f64,
    /// Where it acts, world x and y.
    pub point: [f64; 2],
}

/// Works out the contact between the cars of `a` and `b` and sets each
/// session's push for its next step. Returns the contact, if any.
pub fn apply(a: &mut Session, b: &mut Session) -> Option<Contact> {
    let found = between(a, b);
    match found {
        Some((pa, pb, c)) => {
            a.set_push(Some(pa));
            b.set_push(Some(pb));
            Some(c)
        }
        None => {
            a.set_push(None);
            b.set_push(None);
            None
        }
    }
}

/// The pushes on `a` and on `b` (see [`Session::set_push`]: point relative
/// to the centre of mass and force, both in world axes) and the contact,
/// or `None` when the bodies do not overlap.
pub fn between(a: &Session, b: &Session) -> Option<([f64; 6], [f64; 6], Contact)> {
    let (oa, ob) = (a.outline(), b.outline());
    let reach = fm::hypot(oa[3], oa[4]) + fm::hypot(ob[3], ob[4]);
    if (oa[0] - ob[0]).abs() > reach || (oa[1] - ob[1]).abs() > reach {
        return None;
    }
    let (za, zb) = (a.car().state.pos.z, b.car().state.pos.z);
    if (za - zb).abs() > MAX_HEIGHT_GAP_M {
        return None;
    }
    // Force on `a`, summed, and its force-weighted point.
    let mut f = [0.0f64; 2];
    let mut weight = 0.0;
    let mut at = [0.0f64; 2];
    let mut deepest = 0.0f64;
    let mut each = |corner: [f64; 2], n_out: [f64; 2], depth: f64, on_a: f64| {
        // `n_out` points out of the box the corner is inside, toward the
        // car the corner belongs to. `on_a` is +1 when that car is `a`.
        let va = a.point_velocity(corner[0], corner[1]);
        let vb = b.point_velocity(corner[0], corner[1]);
        // Velocity of the corner's car against the other, along `n_out`.
        let rel = [on_a * (va[0] - vb[0]), on_a * (va[1] - vb[1])];
        let closing = -(rel[0] * n_out[0] + rel[1] * n_out[1]);
        let push =
            (STIFFNESS_N_PER_M * depth + DAMPING_N_S_PER_M * closing).clamp(0.0, MAX_FORCE_N);
        if push <= 0.0 {
            return;
        }
        let along = rel[0] * n_out[0] + rel[1] * n_out[1];
        let t = [rel[0] - along * n_out[0], rel[1] - along * n_out[1]];
        let slide = fm::hypot(t[0], t[1]);
        let rub = if slide > 1e-9 {
            FRICTION * push * fm::tanh(slide / FRICTION_SPEED_M_S) / slide
        } else {
            0.0
        };
        // On the corner's car: out along the normal, against the slide.
        let fc = [push * n_out[0] - rub * t[0], push * n_out[1] - rub * t[1]];
        f[0] += on_a * fc[0];
        f[1] += on_a * fc[1];
        at[0] += push * corner[0];
        at[1] += push * corner[1];
        weight += push;
        deepest = deepest.max(depth);
    };
    for (corner, n, d) in inside(&oa, &ob) {
        each(corner, n, d, 1.0);
    }
    for (corner, n, d) in inside(&ob, &oa) {
        each(corner, n, d, -1.0);
    }
    if weight <= 0.0 {
        return None;
    }
    let point = [at[0] / weight, at[1] / weight];
    let ground = 0.5
        * (a.track().ground_height(point[0], point[1])
            + b.track().ground_height(point[0], point[1]));
    let z = ground + HEIGHT_M;
    let sa = &a.car().state;
    let sb = &b.car().state;
    let pa = [
        point[0] - sa.pos.x,
        point[1] - sa.pos.y,
        z - sa.pos.z,
        f[0],
        f[1],
        0.0,
    ];
    let pb = [
        point[0] - sb.pos.x,
        point[1] - sb.pos.y,
        z - sb.pos.z,
        -f[0],
        -f[1],
        0.0,
    ];
    let contact = Contact {
        depth_m: deepest,
        force_n: fm::hypot(f[0], f[1]),
        point,
    };
    Some((pa, pb, contact))
}

/// Corners of box `p` inside box `q`, each with the outward normal of the
/// nearest side of `q` and the depth past it. Boxes are `outline()` values.
fn inside(p: &[f64; 5], q: &[f64; 5]) -> Vec<([f64; 2], [f64; 2], f64)> {
    let (sp, cp) = (fm::sin(p[2]), fm::cos(p[2]));
    let (sq, cq) = (fm::sin(q[2]), fm::cos(q[2]));
    let mut out = Vec::new();
    for (sx, sy) in [(1.0, 1.0), (1.0, -1.0), (-1.0, 1.0), (-1.0, -1.0)] {
        let (lx, ly) = (sx * p[3], sy * p[4]);
        let corner = [p[0] + cp * lx - sp * ly, p[1] + sp * lx + cp * ly];
        let (dx, dy) = (corner[0] - q[0], corner[1] - q[1]);
        let qx = dx * cq + dy * sq;
        let qy = -dx * sq + dy * cq;
        let (to_x, to_y) = (q[3] - qx.abs(), q[4] - qy.abs());
        if to_x <= 0.0 || to_y <= 0.0 {
            continue;
        }
        let (nx, ny, depth) = if to_x < to_y {
            (qx.signum(), 0.0, to_x)
        } else {
            (0.0, qy.signum(), to_y)
        };
        out.push((corner, [cq * nx - sq * ny, sq * nx + cq * ny], depth));
    }
    out
}

/// Counts separate touches between two cars: a contact that starts after
/// at least `gap_s` without one.
#[derive(Clone, Debug, Default)]
pub struct ContactCounter {
    /// Touches so far.
    pub touches: u32,
    /// Ticks with any contact.
    pub ticks: u64,
    /// Largest force seen, N.
    pub peak_n: f64,
    clear_ticks: u64,
    touching: bool,
}

impl ContactCounter {
    /// Notes one tick's contact, with `gap_ticks` ticks of no contact
    /// needed between two touches.
    pub fn observe(&mut self, contact: Option<&Contact>, gap_ticks: u64) {
        match contact {
            Some(c) => {
                if !self.touching && (self.touches == 0 || self.clear_ticks >= gap_ticks) {
                    self.touches += 1;
                }
                self.touching = true;
                self.clear_ticks = 0;
                self.ticks += 1;
                self.peak_n = self.peak_n.max(c.force_n);
            }
            None => {
                self.touching = false;
                self.clear_ticks += 1;
            }
        }
    }
}
