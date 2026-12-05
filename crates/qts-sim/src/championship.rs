// SPDX-License-Identifier: Apache-2.0
//! A small offline championship against the computer (D-139): four events,
//! a points table, and the computer's pace set by hand or matched to the
//! player's best lap through a measured pace table. Progress is kept in a
//! plain text file on this computer; nothing here goes online.
//!
//! **Every rule value here is this project's own, unverified:** the race
//! length, the time penalty for a lap off the track limits, the points
//! split and the tandem pass mark.

use crate::ai::{run_laps, AiConfig, AiDriver};
use crate::data::DataRoot;
use crate::session::Session;
use qts_core::step::Simulation;
use serde::Deserialize;
use std::collections::BTreeMap;

/// What an event asks of the player.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EventKind {
    /// A race of this many laps from a standing start, side by side with
    /// the computer.
    Race {
        /// Laps, the first from the grid.
        laps: u32,
    },
    /// A tandem battle (D-142): a judged lap chasing the computer's lead,
    /// then one leading it with the computer chasing.
    Tandem,
}

/// One event of the championship.
#[derive(Clone, Copy, Debug)]
pub struct EventDef {
    /// Shown to the player.
    pub name: &'static str,
    /// Track id.
    pub track: &'static str,
    /// Race or tandem.
    pub kind: EventKind,
    /// The car the event is driven in, or `None` for the player's choice
    /// (D-146).
    pub car: Option<&'static str>,
}

/// The four events, in order.
pub const EVENTS: [EventDef; 4] = [
    EventDef {
        name: "Ridgeline race",
        track: "ridgeline_circuit",
        kind: EventKind::Race { laps: 3 },
        car: None,
    },
    EventDef {
        name: "Harrow race",
        track: "harrow_drift_park",
        kind: EventKind::Race { laps: 3 },
        car: None,
    },
    EventDef {
        name: "Harrow tandem",
        track: "harrow_drift_park",
        kind: EventKind::Tandem,
        car: None,
    },
    // D-146: a tandem battle on the hillside course, always in the drift
    // car, by the D-142 rules.
    EventDef {
        name: "Brackenfold tandem",
        track: "brackenfold_hill",
        kind: EventKind::Tandem,
        car: Some("coupe_kestrel_rc"),
    },
];

/// Points for first and second place: Formula One's top two (25 and 18),
/// borrowed for a field of two. Unverified as a choice for this game.
pub const POINTS: [u32; 2] = [25, 18];
/// Seconds added to a race time for each lap that broke the track limits.
/// Unverified, this project's own.
pub const LIMITS_PENALTY_S: f64 = 5.0;
/// Seconds the race waits for the second car after the first finishes;
/// a car not home by then is classified second.
pub const FINISH_WAIT_S: f64 = 60.0;

// ---------------------------------------------------------------- pace table

/// One measured point: the computer's timed lap (after an out lap from a
/// standing start) at `pace` on `car` and `track`.
#[derive(Clone, Debug, Deserialize)]
pub struct PaceRow {
    /// Car id.
    pub car: String,
    /// Track id.
    pub track: String,
    /// The computer's pace, 0.3 to 1.
    pub pace: f64,
    /// Its timed lap, seconds.
    pub lap_s: f64,
}

#[derive(Deserialize)]
struct PaceFile {
    #[serde(default)]
    row: Vec<PaceRow>,
}

/// The computer's lap time against its pace, measured by
/// `qts-sim pace-table` and kept in `data/ai/pace.toml`.
#[derive(Clone, Debug, Default)]
pub struct PaceTable {
    /// Every measured point.
    pub rows: Vec<PaceRow>,
}

/// The pace chosen for a target lap time.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PaceFit {
    /// The pace to drive at.
    pub pace: f64,
    /// The lap time the table gives at `pace`.
    pub predicted_s: f64,
    /// True when the target is outside what the table covers, so the pace
    /// is at its slowest or fastest measured point.
    pub clamped: bool,
}

impl PaceTable {
    /// Reads `data/ai/pace.toml`.
    pub fn load(root: &DataRoot) -> Result<Self, String> {
        let (file, _) = root
            .load_plain::<PaceFile>("ai", "pace")
            .map_err(|e| e.to_string())?;
        Ok(Self { rows: file.row })
    }

    /// Parses a pace table.
    pub fn from_text(text: &str) -> Result<Self, String> {
        let file: PaceFile = toml::from_str(text).map_err(|e| e.to_string())?;
        Ok(Self { rows: file.row })
    }

    /// Points for `car` on `track`, slowest pace first.
    fn points(&self, car: &str, track: &str) -> Vec<(f64, f64)> {
        let mut p: Vec<(f64, f64)> = self
            .rows
            .iter()
            .filter(|r| r.car == car && r.track == track)
            .map(|r| (r.pace, r.lap_s))
            .collect();
        p.sort_by(|a, b| a.0.total_cmp(&b.0));
        p
    }

    /// True when the computer drove a clean lap at every pace measured,
    /// 0.5 to 1 in steps of 0.05, on `track`: a car the championship can
    /// race. A gap means the computer reset or lost the lap at that pace,
    /// and may again at paces near it.
    pub fn complete(&self, car: &str, track: &str) -> bool {
        let p = self.points(car, track);
        p.len() == 11
            && p.first().is_some_and(|a| a.0 <= 0.5 + 1e-6)
            && p.last().is_some_and(|b| b.0 >= 1.0 - 1e-6)
    }

    /// The table's lap time at `pace`, interpolated.
    pub fn lap_at(&self, car: &str, track: &str, pace: f64) -> Option<f64> {
        let p = self.points(car, track);
        let (first, last) = (p.first()?, p.last()?);
        if pace <= first.0 {
            return Some(first.1);
        }
        if pace >= last.0 {
            return Some(last.1);
        }
        p.windows(2).find(|w| pace <= w[1].0).map(|w| {
            let t = (pace - w[0].0) / (w[1].0 - w[0].0);
            w[0].1 + t * (w[1].1 - w[0].1)
        })
    }

    /// The pace whose lap time matches `target_s`, interpolated between the
    /// two measured points around it. Only the steady range is used: from
    /// the slowest pace up to the first point that is no faster than the
    /// one before it (D-154). Past that the car is at its limit and its lap
    /// time no longer follows the pace (the Kestrel RC's laps above about
    /// 0.65 vary by seconds), so a faster target gets the range's fastest
    /// point, marked clamped.
    pub fn pace_for(&self, car: &str, track: &str, target_s: f64) -> Option<PaceFit> {
        let mut p = self.points(car, track);
        if let Some(end) = p.windows(2).position(|w| w[1].1 >= w[0].1) {
            p.truncate(end + 1);
        }
        // Slower than the slowest point, or faster than the fastest.
        let slowest = p.iter().copied().max_by(|a, b| a.1.total_cmp(&b.1))?;
        let fastest = p.iter().copied().min_by(|a, b| a.1.total_cmp(&b.1))?;
        if target_s >= slowest.1 {
            return Some(PaceFit {
                pace: slowest.0,
                predicted_s: slowest.1,
                clamped: target_s > slowest.1,
            });
        }
        if target_s <= fastest.1 {
            return Some(PaceFit {
                pace: fastest.0,
                predicted_s: fastest.1,
                clamped: target_s < fastest.1,
            });
        }
        for w in p.windows(2) {
            let (a, b) = (w[0], w[1]);
            if b.1 < a.1 && target_s <= a.1 && target_s >= b.1 {
                let t = (a.1 - target_s) / (a.1 - b.1);
                return Some(PaceFit {
                    pace: a.0 + t * (b.0 - a.0),
                    predicted_s: target_s,
                    clamped: false,
                });
            }
        }
        None
    }
}

/// The computer's difficulty (D-168): a target lap as a share of the
/// player's best on this car and track, the pace that drives it and how
/// often it makes human mistakes.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Difficulty {
    /// The lap time aimed at, s.
    pub target_s: f64,
    /// Pace to drive at.
    pub pace: f64,
    /// Mistake level, 0 to 1.
    pub mistakes: f64,
    /// True when the target is outside the pace table's steady range.
    pub clamped: bool,
}

/// Mistakes at the slider's slowest setting and none at 100 % (D-168):
/// the closer the computer is asked to come to the player's best, the
/// fewer it makes.
pub const DIFFICULTY_MAX_PERCENT: f64 = 110.0;
/// Share of a lap that mistakes at level 1 cost (D-168), measured with
/// `qts-sim ai --mistakes 1` on the Tern GT at Ridgeline over seeds 1, 2, 3
/// and 7: 0.0 to 1.3 % (mean 0.67 %) at pace 0.75, 0.15 to 0.8 % (mean
/// 0.54 %) at pace 0.85.
pub const MISTAKE_LOSS_SHARE: f64 = 0.006;

/// The difficulty for a target of `percent` of `best_s` (100 to 110).
pub fn difficulty(
    table: &PaceTable,
    car: &str,
    track: &str,
    best_s: f64,
    percent: f64,
) -> Option<Difficulty> {
    let percent = percent.clamp(95.0, DIFFICULTY_MAX_PERCENT);
    let mistakes = ((percent - 100.0) / (DIFFICULTY_MAX_PERCENT - 100.0)).clamp(0.0, 1.0);
    let target_s = best_s * percent / 100.0;
    // Mistakes cost time: aim the clean pace that much faster.
    let fit = table.pace_for(car, track, target_s * (1.0 - MISTAKE_LOSS_SHARE * mistakes))?;
    Some(Difficulty {
        target_s,
        pace: fit.pace,
        mistakes,
        clamped: fit.clamped,
    })
}

/// [`measure_lap`] with human mistakes (D-168) at `mistakes`, seeded.
pub fn measure_lap_with(
    root: &DataRoot,
    car: &str,
    track: &str,
    pace: f64,
    mistakes: f64,
    seed: u64,
) -> Result<Option<f64>, String> {
    let mut s = Session::from_data(root, car, track, AiDriver::session_config())?;
    let mut ai = AiDriver::new(s.track(), AiConfig::grip(pace))?.with_mistakes(mistakes, seed);
    let run = run_laps(&mut s, &mut ai, 2, 400.0);
    Ok(match run.laps.get(1) {
        Some(&(t, true, _)) if ai.resets == 0 => Some(t),
        _ => None,
    })
}

/// Measures the computer's timed lap at `pace` (an out lap from the
/// standing start, then one timed lap). `None` when it did not finish the
/// lap inside the limits or needed a reset.
pub fn measure_lap(
    root: &DataRoot,
    car: &str,
    track: &str,
    pace: f64,
) -> Result<Option<f64>, String> {
    let mut s = Session::from_data(root, car, track, AiDriver::session_config())?;
    let mut ai = AiDriver::new(s.track(), AiConfig::grip(pace))?;
    let run = run_laps(&mut s, &mut ai, 2, 400.0);
    Ok(match run.laps.get(1) {
        Some(&(t, true, _)) if ai.resets == 0 => Some(t),
        _ => None,
    })
}

// ---------------------------------------------------------------- race judge

#[derive(Clone, Debug, Default)]
struct Runner {
    seen: (u32, u32),
    last_step: u64,
    laps: Vec<f64>,
    invalid: u32,
    finish_step: Option<u64>,
}

impl Runner {
    fn observe(&mut self, s: &Session, step: u64, rate: f64, laps: u32) {
        let t = s.timing();
        let now = (t.runs, t.invalid_runs);
        if now == self.seen || self.finish_step.is_some() {
            self.seen = now;
            return;
        }
        if now.1 > self.seen.1 {
            self.invalid += 1;
        }
        self.seen = now;
        self.laps.push((step - self.last_step) as f64 / rate);
        self.last_step = step;
        if self.laps.len() as u32 >= laps {
            self.finish_step = Some(step);
        }
    }

    fn time(&self, rate: f64) -> Option<f64> {
        self.finish_step
            .map(|f| f as f64 / rate + LIMITS_PENALTY_S * f64::from(self.invalid))
    }
}

/// Who came first.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Winner {
    /// The player's car.
    Player,
    /// The computer's car.
    Computer,
    /// Both on the same time.
    DeadHeat,
}

/// A race as it stands.
#[derive(Clone, Debug, Default)]
pub struct RaceState {
    /// Laps in the race.
    pub laps: u32,
    /// The player's lap times so far, seconds; the first is from the grid.
    pub player_laps: Vec<f64>,
    /// The computer's lap times so far.
    pub computer_laps: Vec<f64>,
    /// The player's laps that broke the track limits.
    pub player_invalid: u32,
    /// The computer's laps that broke the track limits.
    pub computer_invalid: u32,
    /// Race time with penalties, once that car has finished.
    pub player_time: Option<f64>,
    /// The computer's race time with penalties.
    pub computer_time: Option<f64>,
    /// True once both are home, or the wait for the second car ran out.
    pub finished: bool,
    /// Set when finished.
    pub winner: Option<Winner>,
}

/// Times a race between the player's session and the computer's, both
/// stepped together from the start. A lap is each pass of the line, the
/// first being from the grid.
#[derive(Clone, Debug)]
pub struct RaceJudge {
    laps: u32,
    step: u64,
    player: Runner,
    computer: Runner,
    first_home: Option<u64>,
    state: RaceState,
}

impl RaceJudge {
    /// A race of `laps` laps.
    pub fn new(laps: u32) -> Self {
        Self {
            laps: laps.max(1),
            step: 0,
            player: Runner::default(),
            computer: Runner::default(),
            first_home: None,
            state: RaceState {
                laps: laps.max(1),
                ..RaceState::default()
            },
        }
    }

    /// Call after each step of both sessions.
    pub fn observe(&mut self, player: &Session, computer: &Session) {
        if self.state.finished {
            return;
        }
        if self.step == 0 {
            self.player.seen = (player.timing().runs, player.timing().invalid_runs);
            self.computer.seen = (computer.timing().runs, computer.timing().invalid_runs);
        }
        self.step += 1;
        let rate = f64::from(player.tick_rate_hz());
        self.player.observe(player, self.step, rate, self.laps);
        self.computer.observe(computer, self.step, rate, self.laps);
        let home = [self.player.finish_step, self.computer.finish_step];
        if self.first_home.is_none() {
            self.first_home = home.iter().flatten().min().copied();
        }
        let waited = self
            .first_home
            .is_some_and(|f| (self.step - f) as f64 / rate >= FINISH_WAIT_S);
        let st = &mut self.state;
        st.player_laps.clone_from(&self.player.laps);
        st.computer_laps.clone_from(&self.computer.laps);
        st.player_invalid = self.player.invalid;
        st.computer_invalid = self.computer.invalid;
        st.player_time = self.player.time(rate);
        st.computer_time = self.computer.time(rate);
        if (home[0].is_some() && home[1].is_some()) || waited {
            st.finished = true;
            st.winner = Some(match (st.player_time, st.computer_time) {
                (Some(p), Some(c)) if (p - c).abs() < 1e-9 => Winner::DeadHeat,
                (Some(p), Some(c)) if p < c => Winner::Player,
                (Some(_), None) => Winner::Player,
                _ => Winner::Computer,
            });
        }
    }

    /// The race as it stands.
    pub fn state(&self) -> &RaceState {
        &self.state
    }
}

// ---------------------------------------------------------------- standings

/// What one event gave each side.
#[derive(Clone, Debug, PartialEq)]
pub struct EventResult {
    /// Points the player scored.
    pub player_points: u32,
    /// Points the computer scored.
    pub computer_points: u32,
    /// One line for the standings.
    pub summary: String,
}

/// Progress through the championship.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Championship {
    /// Each event's result, in [`EVENTS`] order.
    pub results: [Option<EventResult>; EVENTS.len()],
    /// The player's best race lap, by "car__track".
    pub best_laps: BTreeMap<String, f64>,
}

fn points_for(winner: Winner) -> (u32, u32) {
    match winner {
        Winner::Player => (POINTS[0], POINTS[1]),
        Winner::Computer => (POINTS[1], POINTS[0]),
        Winner::DeadHeat => (POINTS[0], POINTS[0]),
    }
}

fn clock(s: f64) -> String {
    format!("{}:{:06.3}", (s / 60.0) as u32, s % 60.0)
}

impl Championship {
    /// Cars the championship offers: those with a complete pace table on
    /// every race track.
    pub fn cars(table: &PaceTable, all: &[String]) -> Vec<String> {
        all.iter()
            .filter(|c| {
                EVENTS
                    .iter()
                    .filter(|e| matches!(e.kind, EventKind::Race { .. }))
                    .all(|e| table.complete(c, e.track))
            })
            .cloned()
            .collect()
    }

    /// The first event without a result.
    pub fn next_event(&self) -> Option<usize> {
        self.results.iter().position(Option::is_none)
    }

    /// Points so far: (player, computer).
    pub fn standings(&self) -> (u32, u32) {
        self.results.iter().flatten().fold((0, 0), |a, r| {
            (a.0 + r.player_points, a.1 + r.computer_points)
        })
    }

    /// The player's best race lap on `car` and `track`.
    pub fn best_lap(&self, car: &str, track: &str) -> Option<f64> {
        self.best_laps.get(&format!("{car}__{track}")).copied()
    }

    /// Records a finished race at `index`; also keeps the player's best
    /// lap inside the limits (laps after the first, which is from the grid).
    pub fn record_race(&mut self, index: usize, car: &str, race: &RaceState) -> Result<(), String> {
        let winner = race.winner.ok_or("the race has not finished")?;
        if index >= EVENTS.len() {
            return Err("no such event".into());
        }
        let (p, c) = points_for(winner);
        let time = |t: Option<f64>| t.map_or("did not finish".to_string(), clock);
        let summary = format!(
            "{}: you {}, computer {}",
            match winner {
                Winner::Player => "Won",
                Winner::Computer => "Lost",
                Winner::DeadHeat => "Dead heat",
            },
            time(race.player_time),
            time(race.computer_time)
        );
        self.results[index] = Some(EventResult {
            player_points: p,
            computer_points: c,
            summary,
        });
        if race.player_invalid == 0 {
            if let Some(best) = race.player_laps.iter().skip(1).copied().reduce(f64::min) {
                let key = format!("{car}__{}", EVENTS[index].track);
                let e = self.best_laps.entry(key).or_insert(best);
                *e = e.min(best);
            }
        }
        Ok(())
    }

    /// Records the tandem event from a decided battle (D-142).
    pub fn record_battle(
        &mut self,
        index: usize,
        battle: &crate::tandem::Battle,
    ) -> Result<(), String> {
        use crate::tandem::{BattleOutcome, Driver};
        if index >= EVENTS.len() {
            return Err("no such event".into());
        }
        let winner = match battle.outcome {
            Some(BattleOutcome::Winner(Driver::Player)) => Winner::Player,
            Some(BattleOutcome::Winner(Driver::Computer)) => Winner::Computer,
            _ => return Err("the battle is not decided".into()),
        };
        let (p, c) = points_for(winner);
        self.results[index] = Some(EventResult {
            player_points: p,
            computer_points: c,
            summary: format!(
                "{}: your chase {:.1}, computer's chase {:.1}{}",
                if winner == Winner::Player {
                    "Won"
                } else {
                    "Lost"
                },
                battle.player_chase.unwrap_or(0.0),
                battle.computer_chase.unwrap_or(0.0),
                if battle.replays > 0 {
                    format!(" after {} one-more-time", battle.replays)
                } else {
                    String::new()
                }
            ),
        });
        Ok(())
    }

    /// Plain text, one line per item, for the save file.
    pub fn to_text(&self) -> String {
        let mut out = String::from("qts-championship 1\n");
        for (i, r) in self.results.iter().enumerate() {
            if let Some(r) = r {
                out += &format!(
                    "result {i} {} {} {}\n",
                    r.player_points, r.computer_points, r.summary
                );
            }
        }
        for (k, v) in &self.best_laps {
            out += &format!("best {k} {v}\n");
        }
        out
    }

    /// Reads what [`Self::to_text`] wrote.
    pub fn from_text(text: &str) -> Result<Self, String> {
        let mut lines = text.lines();
        if lines.next().map(str::trim) != Some("qts-championship 1") {
            return Err("not a championship save".into());
        }
        let mut c = Self::default();
        for line in lines {
            let mut w = line.splitn(5, ' ');
            match w.next() {
                Some("result") => {
                    let bad = || format!("bad line `{line}`");
                    let i: usize = w.next().and_then(|v| v.parse().ok()).ok_or_else(bad)?;
                    let p: u32 = w.next().and_then(|v| v.parse().ok()).ok_or_else(bad)?;
                    let q: u32 = w.next().and_then(|v| v.parse().ok()).ok_or_else(bad)?;
                    let rest = [w.next(), w.next()]
                        .into_iter()
                        .flatten()
                        .collect::<Vec<_>>()
                        .join(" ");
                    if i < EVENTS.len() {
                        c.results[i] = Some(EventResult {
                            player_points: p,
                            computer_points: q,
                            summary: rest,
                        });
                    }
                }
                Some("best") => {
                    if let (Some(k), Some(v)) = (w.next(), w.next().and_then(|v| v.parse().ok())) {
                        c.best_laps.insert(k.to_string(), v);
                    }
                }
                _ => {}
            }
        }
        Ok(c)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn table() -> PaceTable {
        PaceTable::from_text(
            r#"
            [[row]]
            car = "c"
            track = "t"
            pace = 0.6
            lap_s = 100.0
            [[row]]
            car = "c"
            track = "t"
            pace = 0.8
            lap_s = 90.0
            [[row]]
            car = "c"
            track = "t"
            pace = 1.0
            lap_s = 86.0
            "#,
        )
        .unwrap()
    }

    #[test]
    fn pace_is_interpolated_and_clamped() {
        let t = table();
        let f = t.pace_for("c", "t", 95.0).unwrap();
        assert!((f.pace - 0.7).abs() < 1e-9 && !f.clamped);
        assert!((t.lap_at("c", "t", 0.7).unwrap() - 95.0).abs() < 1e-9);
        assert!(t.pace_for("c", "t", 80.0).unwrap().clamped);
        assert_eq!(t.pace_for("c", "t", 120.0).unwrap().pace, 0.6);
        assert!(t.pace_for("x", "t", 95.0).is_none());
    }

    /// Past the first point no faster than the one before, the table is not
    /// used: a faster target gets the steady range's fastest point.
    #[test]
    fn pace_stops_where_laps_stop_improving() {
        let row = |p: f64, l: f64| {
            format!("[[row]]\ncar = \"c\"\ntrack = \"t\"\npace = {p}\nlap_s = {l}\n")
        };
        let t = PaceTable::from_text(
            &[
                row(0.5, 100.0),
                row(0.6, 95.0),
                row(0.7, 97.0),
                row(0.8, 90.0),
            ]
            .concat(),
        )
        .unwrap();
        let f = t.pace_for("c", "t", 91.0).unwrap();
        assert_eq!(f.pace, 0.6);
        assert!(f.clamped);
        assert!((t.pace_for("c", "t", 97.5).unwrap().pace - 0.55).abs() < 1e-9);
    }

    #[test]
    fn standings_and_save_round_trip() {
        let mut c = Championship::default();
        let race = RaceState {
            laps: 3,
            player_laps: vec![80.0, 75.0, 74.5],
            computer_laps: vec![81.0, 76.0, 76.0],
            player_time: Some(229.5),
            computer_time: Some(233.0),
            finished: true,
            winner: Some(Winner::Player),
            ..RaceState::default()
        };
        c.record_race(0, "car", &race).unwrap();
        let mut b = crate::tandem::Battle::default();
        b.record(41.0);
        b.record(60.0);
        c.record_battle(2, &b).unwrap();
        assert_eq!(c.standings(), (25 + 18, 18 + 25));
        assert_eq!(c.next_event(), Some(1));
        assert_eq!(c.best_lap("car", "ridgeline_circuit"), Some(74.5));
        let back = Championship::from_text(&c.to_text()).unwrap();
        assert_eq!(back, c);
    }
}
