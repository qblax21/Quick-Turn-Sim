// SPDX-License-Identifier: Apache-2.0
//! Surface texture through the force feedback (D-196): kerb rumble by the
//! kerb's profile and speed, rumble on gravel and dirt, smooth tarmac, all
//! under one road-feel multiplier. The texture lives under the soft-clip
//! knee, so turning it up never adds clipping: a lap's clipped share is the
//! same with road feel at 0, 1 and 2, and stays under the 2 % the F4
//! meter warns at.

mod common;

use common::*;
use qts_core::step::Simulation;
use qts_sim::ai::{AiConfig, AiDriver};
use qts_sim::drivers::Driver;
use qts_sim::ffb_log::CLIP_THRESHOLD;
use qts_sim::host::ffb_input;
use qts_sim::session::Session;

/// The F4 meter's warning level, percent of a lap.
const CLIP_BUDGET_PERCENT: f64 = 2.0;

#[derive(Debug, Default)]
struct Run {
    ticks: u64,
    clipped: u64,
    /// Sum of squares and count of the detail channel, by where the front
    /// tyres are: tarmac, kerb, loose ground.
    sq: [f64; 3],
    n: [u64; 3],
}

impl Run {
    fn clip_percent(&self) -> f64 {
        100.0 * self.clipped as f64 / self.ticks.max(1) as f64
    }
    fn rms(&self, i: usize) -> f64 {
        (self.sq[i] / self.n[i].max(1) as f64).sqrt()
    }
}

/// One timed lap by the computer driver, through `preset` at `road_feel`.
fn lap(car: &str, track: &str, preset: &str, road_feel: f64, grip: f64) -> Run {
    let root = data();
    let mut s = Session::from_data(&root, car, track, AiDriver::session_config()).unwrap();
    let mut ai = AiDriver::new(s.track(), AiConfig::grip(grip)).unwrap();
    let mut config = root.load_ffb(preset).unwrap().value;
    config.road_feel = road_feel;
    let mut pipeline = qts_ffb::FfbPipeline::new(config, s.tick_rate_hz()).unwrap();
    let mut run = Run::default();
    loop {
        let f = ai.frame(&s);
        s.step(&f);
        let input = ffb_input(&s, None);
        let sample = pipeline.step(&input);
        let t = s.timing();
        if t.runs + t.invalid_runs >= 1 {
            break;
        }
        if t.running {
            run.ticks += 1;
            if sample.clipped > CLIP_THRESHOLD {
                run.clipped += 1;
            }
            // Only where the car is moving on: the texture, not a stop.
            if s.car().output().speed > 10.0 {
                let at = if input.kerb_rumble > 0.0 {
                    1
                } else if input.surface_rumble > 0.0 {
                    2
                } else {
                    0
                };
                run.sq[at] += sample.detail_nm * sample.detail_nm;
                run.n[at] += 1;
            }
        }
        assert!(s.tick() < 600_000, "no lap in 600 s");
    }
    run
}

fn check_lap(car: &str, track: &str, preset: &str, grip: f64) -> [Run; 3] {
    let runs = [0.0, 1.0, 2.0].map(|feel| lap(car, track, preset, feel, grip));
    for (feel, r) in [0.0, 1.0, 2.0].iter().zip(&runs) {
        println!(
            "{car} {track} {preset} road feel {feel}: clipped {:.2} % of {} ticks; \
             texture rms tarmac {:.3}, kerb {:.3} ({} ticks), loose {:.3} ({} ticks) N.m",
            r.clip_percent(),
            r.ticks,
            r.rms(0),
            r.rms(1),
            r.n[1],
            r.rms(2),
            r.n[2],
        );
        assert!(
            r.clip_percent() <= CLIP_BUDGET_PERCENT,
            "{preset} at road feel {feel}: clipped {:.2} % of the lap",
            r.clip_percent()
        );
        assert_eq!(
            r.clipped, runs[0].clipped,
            "{preset}: road feel {feel} changed the clipped ticks (texture off: {})",
            runs[0].clipped
        );
    }
    runs
}

/// Ridgeline's kerbs: the rumble is there, grows with road feel, and the
/// lap clips no more than with the texture off.
#[test]
fn kerb_texture_never_adds_clipping_on_ridgeline() {
    for preset in ["fanatec_csl_elite", "fanatec_csl_elite_drift"] {
        let runs = check_lap("hatch_tern_gt", "ridgeline_circuit", preset, 0.8);
        let (off, on, max) = (&runs[0], &runs[1], &runs[2]);
        assert!(on.n[1] > 200, "the lap never rode a kerb");
        // Road feel 0 leaves only the drivetrain cues (shifts), which are
        // not texture and keep their own sliders.
        assert!(
            off.rms(1) < 0.1 * on.rms(1),
            "road feel 0 left texture on the kerbs: {:.3} N.m",
            off.rms(1)
        );
        assert!(
            on.rms(1) > 0.05,
            "kerb texture too faint: {:.3} N.m",
            on.rms(1)
        );
        // Kerb texture at 1 already nears the 1 N.m detail ceiling, so 2
        // adds less than double; on tarmac it doubles.
        assert!(
            max.rms(1) > on.rms(1) * 1.05,
            "road feel 2 did not add texture"
        );
        assert!(
            max.rms(0) > on.rms(0) * 1.5,
            "road feel 2 did not add road texture"
        );
        // Smooth tarmac: the kerbs read clearly above the road.
        assert!(
            on.rms(1) > 3.0 * on.rms(0),
            "kerb {:.3} against tarmac {:.3} N.m",
            on.rms(1),
            on.rms(0)
        );
    }
}

/// The gravel stage: loose-ground rumble, and no added clipping.
#[test]
fn loose_surface_texture_never_adds_clipping_on_the_gravel_stage() {
    let runs = check_lap("hatch_tern_gt", "gravel_stage", "fanatec_csl_elite", 0.8);
    let on = &runs[1];
    assert!(on.n[2] > 1000, "the lap was not on loose ground");
    assert!(
        on.rms(2) > 0.05,
        "gravel texture too faint: {:.3} N.m",
        on.rms(2)
    );
}
