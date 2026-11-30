// SPDX-License-Identifier: Apache-2.0
//! Rear tyre condition over a run of laps (D-145): temperature, tread wear
//! and the grip those leave, for the after-lap panel and for logging the
//! computer driving lap after lap.

use crate::ai::AiDriver;
use crate::drivers::Driver;
use crate::session::Session;
use qts_core::step::Simulation;

/// The two rear tyres, averaged.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct RearTyres {
    /// Tread surface temperature, °C.
    pub surface_c: f64,
    /// Tread bulk temperature, °C.
    pub core_c: f64,
    /// Share of the usable tread worn away, 0 new to 1.
    pub wear: f64,
    /// Grip against the same tyre new and at its best temperature: the
    /// temperature factor times the loss to wear.
    pub grip: f64,
}

impl RearTyres {
    /// The rear tyres of the car in `session`.
    pub fn of(session: &Session) -> Self {
        let car = session.car();
        let p = car.tire_params(1);
        let mut r = Self::default();
        for t in &car.state.tires[2..4] {
            r.surface_c += 0.5 * t.thermal.surface_c;
            r.core_c += 0.5 * t.thermal.core_c;
            r.wear += 0.5 * t.wear;
            r.grip += 0.5
                * t.thermal.grip_factor(&p.thermal)
                * (1.0 - p.wear.grip_loss_at_full_wear * t.wear);
        }
        r
    }

    /// A one-line summary for the after-lap panel.
    pub fn summary(&self) -> String {
        let state = if self.grip < 0.93 {
            "overheated, grip down"
        } else if self.surface_c < 25.0 {
            "cold"
        } else {
            "in their window"
        };
        format!(
            "rear tyres {:.0} C tread ({:.0} C inside), {:.1}% worn, grip {:.0}%: {state}",
            self.surface_c,
            self.core_c,
            100.0 * self.wear,
            100.0 * self.grip
        )
    }
}

/// One lap of a log.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct LapRow {
    /// Lap number from 1; laps after the drift laps are the cool-down.
    pub lap: u32,
    /// True for a cool-down lap.
    pub cooling: bool,
    /// Lap time, s.
    pub time_s: f64,
    /// Highest rear tread surface temperature, °C.
    pub peak_surface_c: f64,
    /// Mean rear tread surface temperature, °C.
    pub mean_surface_c: f64,
    /// Rear tread bulk temperature at the end of the lap, °C.
    pub end_core_c: f64,
    /// Rear wear at the end of the lap.
    pub end_wear: f64,
    /// Lowest rear grip over the lap.
    pub min_grip: f64,
    /// True if the driver reset the car during the lap, which fits new
    /// tyres at the starting temperature.
    pub reset: bool,
    /// Mean rear grip over the lap.
    pub mean_grip: f64,
}

/// A log of laps and a sample every second.
#[derive(Clone, Debug, Default)]
pub struct TyreLog {
    /// One row per finished lap.
    pub laps: Vec<LapRow>,
    /// Time, s, and the rear tyres then, once a second.
    pub samples: Vec<(f64, RearTyres)>,
    /// Resets the driver needed.
    pub resets: u32,
}

/// Drives `laps` laps with `ai` from the session's start, then
/// `cool_laps` with `cool` (a gentler driver, `None` for none) and
/// traction control on, logging the rear tyres. The out lap to the line
/// is not counted.
pub fn run(
    session: &mut Session,
    ai: &mut AiDriver,
    laps: u32,
    mut cool: Option<&mut AiDriver>,
    cool_laps: u32,
) -> TyreLog {
    let rate = f64::from(session.tick_rate_hz());
    let mut log = TyreLog::default();
    let mut runs = session.timing().runs + session.timing().invalid_runs;
    let mut done = 0u32;
    let mut started = false;
    let mut row = LapRow::default();
    let mut n = 0u64;
    let mut lap_start = 0u64;
    let mut resets_seen = 0u32;
    let total = laps + cool_laps;
    let limit = (240.0 * f64::from(total + 1) * rate) as u64;
    for _ in 0..limit {
        let cooling = done >= laps;
        let frame = match (cooling, cool.as_deref_mut()) {
            (true, Some(c)) => c.frame(session),
            _ => ai.frame(session),
        };
        session.step(&frame);
        let r = RearTyres::of(session);
        if session.tick() % session.tick_rate_hz() as u64 == 0 {
            log.samples.push((session.tick() as f64 / rate, r));
        }
        if started {
            row.peak_surface_c = row.peak_surface_c.max(r.surface_c);
            row.mean_surface_c += r.surface_c;
            row.min_grip = row.min_grip.min(r.grip);
            row.mean_grip += r.grip;
            n += 1;
        }
        let now = session.timing().runs + session.timing().invalid_runs;
        if !started && session.timing().running {
            // Over the line for the first time: lap 1 begins.
            started = true;
            lap_start = session.tick();
            row = LapRow {
                min_grip: f64::INFINITY,
                ..LapRow::default()
            };
            n = 0;
            runs = now;
        } else if now != runs {
            runs = now;
            if started {
                let k = n.max(1) as f64;
                row.mean_surface_c /= k;
                row.mean_grip /= k;
                row.end_core_c = r.core_c;
                row.end_wear = r.wear;
                row.time_s = (session.tick() - lap_start) as f64 / rate;
                row.lap = done + 1;
                let resets = ai.resets + cool.as_deref().map_or(0, |c| c.resets);
                row.reset = resets != resets_seen;
                resets_seen = resets;
                row.cooling = cooling;
                log.laps.push(row.clone());
                done += 1;
                if done == laps {
                    if let Some(c) = cool.as_deref_mut() {
                        c.sync(session);
                        session.set_traction_control(true);
                    }
                }
                if done >= total {
                    break;
                }
            }
            started = true;
            lap_start = session.tick();
            row = LapRow {
                min_grip: f64::INFINITY,
                ..LapRow::default()
            };
            n = 0;
        }
    }
    log.resets = ai.resets + cool.map_or(0, |c| c.resets);
    log
}
