// SPDX-License-Identifier: Apache-2.0
//! Drift school (D-169): three short drills on the skidpad for the drift
//! car, each judged from the slip angle, yaw rate, throttle, steering and
//! clutch the simulation already reports, with a live hint in words and a
//! pass mark. Presentation of the car's own state: nothing here feeds back
//! into the simulation. The thresholds are this project's own, UNVERIFIED:
//! chosen to be reachable with the Kestrel RC's safe drift setup.
//!
//! - **Donut:** hold a slide of 15 to 50 degrees round the skidpad for 10 s
//!   without a break (20 to 45 in D-169; widened in D-171, still a guess).
//! - **Figure-8:** switch the slide from one side to the other 4 times, each
//!   switch from a slide past 15 degrees to one past 15 the other way
//!   within 2.5 s (1.5 s in D-169, which took the computer 270 s to pass;
//!   widened in D-171, still a guess).
//! - **Clutch kick:** 3 times, from gripping (under 5 degrees) at over 30
//!   km/h, dip the clutch and let it snap back with the throttle down, so the
//!   slide passes 20 degrees within 1 s.

use crate::session::Session;

/// The drills.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Drill {
    /// Steady donut.
    Donut,
    /// Figure-8 transitions.
    FigureEight,
    /// Clutch-kick entry.
    ClutchKick,
}

impl Drill {
    /// By name: "donut", "figure8", "clutch_kick".
    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "donut" => Some(Self::Donut),
            "figure8" => Some(Self::FigureEight),
            "clutch_kick" => Some(Self::ClutchKick),
            _ => None,
        }
    }

    /// What to do, in a line.
    pub fn brief(self) -> &'static str {
        match self {
            Self::Donut => "Steady donut: hold a slide of 15 to 50 degrees round the circle for 10 seconds.",
            Self::FigureEight => "Figure-8: swing the slide from one side to the other, 4 clean switches.",
            Self::ClutchKick => "Clutch kick: from grip at over 30 km/h, throttle down, dip the clutch and let it snap back. 3 times.",
        }
    }
}

/// What the drill reads each tick.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct DrillSample {
    /// Body slip angle, degrees, positive with the car sliding to its left
    /// (velocity left of the heading).
    pub slip_deg: f64,
    /// Yaw rate, rad/s, positive turning left.
    pub yaw_rate: f64,
    /// Accelerator, 0 to 1.
    pub throttle: f64,
    /// Steering, -1 (full right) to 1 (full left).
    pub steer: f64,
    /// Clutch pedal, 0 up to 1 down.
    pub clutch: f64,
    /// Speed, m/s.
    pub speed: f64,
}

impl DrillSample {
    /// From the session after a tick.
    pub fn of(session: &Session) -> Self {
        let out = session.car().output();
        let c = session.controls();
        let v = out.vel_body;
        Self {
            slip_deg: qts_core::math::fm::atan2(v[1], v[0].abs().max(0.5)).to_degrees(),
            yaw_rate: out.yaw_rate,
            throttle: c.throttle,
            steer: c.steer,
            clutch: c.clutch,
            speed: out.speed,
        }
    }
}

/// Where a drill stands.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct DrillState {
    /// The hint for now, in words.
    pub hint: String,
    /// Toward the pass mark, 0 to 1.
    pub progress: f64,
    /// Passed.
    pub passed: bool,
    /// A line on how it is going ("8.2 of 10 s", "2 of 4 switches").
    pub status: String,
    /// Share of the drill's ticks with the force feedback clipping, percent
    /// (D-189): the same test as the F4 meter's lamp.
    pub ffb_clip_percent: f64,
}

/// Judges one drill, tick by tick.
#[derive(Clone, Debug)]
pub struct DrillJudge {
    drill: Drill,
    dt: f64,
    state: DrillState,
    held_s: f64,
    best_s: f64,
    last_side: f64,
    side_left_t: Option<f64>,
    t: f64,
    switches: u32,
    kicks: u32,
    kick_from: Option<f64>,
    clutch_was_down: bool,
    ffb_ticks: u64,
    ffb_clip_ticks: u64,
}

/// Slide angles, degrees.
const DONUT_MIN: f64 = 15.0;
const DONUT_MAX: f64 = 50.0;
const DONUT_HOLD_S: f64 = 10.0;
const SWITCH_SLIDE: f64 = 15.0;
const SWITCH_WITHIN_S: f64 = 2.5;
const SWITCHES: u32 = 4;
const KICK_GRIP: f64 = 5.0;
const KICK_SLIDE: f64 = 20.0;
const KICK_SPEED: f64 = 30.0 / 3.6;
const KICK_WITHIN_S: f64 = 1.0;
const KICKS: u32 = 3;

impl DrillJudge {
    /// A judge for `drill` at a physics rate of `rate_hz`.
    pub fn new(drill: Drill, rate_hz: u32) -> Self {
        Self {
            drill,
            dt: 1.0 / f64::from(rate_hz.max(1)),
            state: DrillState {
                hint: drill.brief().into(),
                ..DrillState::default()
            },
            held_s: 0.0,
            best_s: 0.0,
            last_side: 0.0,
            side_left_t: None,
            t: 0.0,
            switches: 0,
            kicks: 0,
            kick_from: None,
            clutch_was_down: false,
            ffb_ticks: 0,
            ffb_clip_ticks: 0,
        }
    }

    /// After every tick's force-feedback step: `clipped` is the pipeline
    /// sample's (D-189).
    pub fn observe_ffb(&mut self, clipped: f64) {
        self.ffb_ticks += 1;
        if clipped > crate::ffb_log::CLIP_THRESHOLD {
            self.ffb_clip_ticks += 1;
        }
        self.state.ffb_clip_percent = 100.0 * self.ffb_clip_ticks as f64 / self.ffb_ticks as f64;
    }

    /// The drill.
    pub fn drill(&self) -> Drill {
        self.drill
    }

    /// Where it stands.
    pub fn state(&self) -> &DrillState {
        &self.state
    }

    /// After every tick.
    pub fn observe(&mut self, x: &DrillSample) {
        self.t += self.dt;
        let slip = x.slip_deg.abs();
        // Counter-steering: the front wheels turned toward the slide's side
        // (the way the car is sliding).
        let counter = x.steer * x.slip_deg.signum() > 0.05;
        match self.drill {
            Drill::Donut => {
                if (DONUT_MIN..=DONUT_MAX).contains(&slip) && x.speed > 3.0 {
                    self.held_s += self.dt;
                } else {
                    self.held_s = 0.0;
                }
                self.best_s = self.best_s.max(self.held_s);
                self.state.progress = (self.best_s / DONUT_HOLD_S).min(1.0);
                self.state.passed |= self.best_s >= DONUT_HOLD_S;
                self.state.status = format!(
                    "{:.1} of {DONUT_HOLD_S:.0} s held (best {:.1})",
                    self.held_s, self.best_s
                );
                self.state.hint = if x.speed < 3.0 {
                    "Get moving: first gear, round the circle.".into()
                } else if slip < DONUT_MIN {
                    if x.throttle < 0.6 {
                        "More throttle to swing the rear out."
                    } else {
                        "Turn in harder, then hold the throttle."
                    }
                    .into()
                } else if slip > DONUT_MAX {
                    if counter {
                        "Too much angle: ease off the throttle."
                    } else {
                        "Counter-steer earlier: turn into the slide."
                    }
                    .into()
                } else if !counter {
                    "Keep the wheel turned into the slide.".into()
                } else {
                    "Hold it there: small throttle changes set the angle.".into()
                };
            }
            Drill::FigureEight => {
                let side = if slip >= SWITCH_SLIDE {
                    x.slip_deg.signum()
                } else {
                    0.0
                };
                if side == 0.0 {
                    if self.last_side != 0.0 && self.side_left_t.is_none() {
                        self.side_left_t = Some(self.t);
                    }
                } else {
                    if self.last_side != 0.0 && side != self.last_side {
                        if let Some(left) = self.side_left_t {
                            if self.t - left <= SWITCH_WITHIN_S {
                                self.switches += 1;
                            }
                        }
                    }
                    self.last_side = side;
                    self.side_left_t = None;
                }
                let stalled = self
                    .side_left_t
                    .is_some_and(|l| self.t - l > SWITCH_WITHIN_S);
                if stalled {
                    self.last_side = 0.0;
                    self.side_left_t = None;
                }
                self.state.progress = f64::from(self.switches.min(SWITCHES)) / f64::from(SWITCHES);
                self.state.passed |= self.switches >= SWITCHES;
                self.state.status =
                    format!("{} of {SWITCHES} switches", self.switches.min(SWITCHES));
                self.state.hint = if stalled {
                    "Too slow through the switch: lift briefly, then power into the new side."
                        .into()
                } else if side == 0.0 && self.last_side != 0.0 {
                    if x.throttle < 0.3 {
                        "Back on the throttle as the car swings through."
                    } else {
                        "Steer the other way as the weight swings."
                    }
                    .into()
                } else if slip >= SWITCH_SLIDE && !counter {
                    "Counter-steer earlier: catch the new slide.".into()
                } else if slip < SWITCH_SLIDE {
                    "Start a slide: turn in and throttle.".into()
                } else {
                    "Now swing it: a quick lift, then steer across.".into()
                };
            }
            Drill::ClutchKick => {
                let down = x.clutch > 0.8;
                if down && !self.clutch_was_down && slip < KICK_GRIP && x.speed > KICK_SPEED {
                    self.kick_from = Some(self.t);
                }
                if let Some(from) = self.kick_from {
                    if slip >= KICK_SLIDE && x.throttle > 0.5 {
                        self.kicks += 1;
                        self.kick_from = None;
                    } else if self.t - from > KICK_WITHIN_S + 0.5 {
                        self.kick_from = None;
                        self.state.hint = if x.throttle < 0.7 {
                            "More throttle as the clutch comes up.".into()
                        } else {
                            "Let the clutch snap up faster.".into()
                        };
                    }
                }
                self.clutch_was_down = down;
                self.state.progress = f64::from(self.kicks.min(KICKS)) / f64::from(KICKS);
                self.state.passed |= self.kicks >= KICKS;
                self.state.status = format!("{} of {KICKS} kicks", self.kicks.min(KICKS));
                if self.kick_from.is_none()
                    && !self.state.hint.starts_with("More")
                    && !self.state.hint.starts_with("Let")
                {
                    self.state.hint = if x.speed < KICK_SPEED {
                        "Build speed: over 30 km/h in second.".into()
                    } else if slip >= KICK_SLIDE && !counter {
                        "Counter-steer earlier: catch the slide.".into()
                    } else if slip >= KICK_GRIP {
                        "Straighten up first, then kick from grip.".into()
                    } else {
                        "Throttle down, dip the clutch and let it snap up.".into()
                    };
                } else if slip < KICK_GRIP
                    && x.speed >= KICK_SPEED
                    && self.kick_from.is_none()
                    && self.t.fract() < self.dt
                {
                    // Clear the last tip once a second, back to the brief.
                    self.state.hint = "Throttle down, dip the clutch and let it snap up.".into();
                }
            }
        }
        if self.state.passed {
            self.state.hint = "Passed. Go again, or pick the next drill.".into();
        }
    }
}
