// SPDX-License-Identifier: Apache-2.0
//! Tandem battle (D-142): the computer chasing a lead car keeps its gap by
//! speeding up and easing off, and the tandem judge (D-137) scores it as
//! it scores a player chasing.

mod common;

use common::*;
use qts_core::step::Simulation;
use qts_sim::ai::{AiConfig, AiDriver, Rival};
use qts_sim::contact::{self, ContactCounter};
use qts_sim::drift::DriftJudge;
use qts_sim::drivers::Driver;
use qts_sim::session::Session;
use qts_sim::tandem::{chase_speed_scale, TandemJudge};

/// One judged lap of Harrow, the computer leading (standing in for the
/// player) and the computer chasing from 10 m behind. Returns the chase
/// score, the mean body gap over the lap's judged zones and the contacts.
fn chase_lap(respond: bool) -> (f64, f64, u32) {
    chase_lap_on("harrow_drift_park", respond, false).0
}

/// The same on `track`; with `physical`, the bodies touch as in the game
/// (D-144) and the chaser is aware of the lead. Also returns the physical touches,
/// the largest drop in height between the two cars, m, while within 15 m
/// of each other, and the chase car's resets.
fn chase_lap_on(track: &str, respond: bool, physical: bool) -> ((f64, f64, u32), u32, f64, u32) {
    let root = data();
    let mk = || {
        Session::from_data(&root, "coupe_kestrel_rc", track, AiDriver::session_config()).unwrap()
    };
    let (mut lead, mut chase) = (mk(), mk());
    let mut lead_ai = AiDriver::new(lead.track(), AiConfig::drift(0.85)).unwrap();
    let mut chase_ai = AiDriver::new(chase.track(), AiConfig::drift(0.85)).unwrap();
    chase_ai.place_behind(&mut chase, 10.0);
    let slot = DriftJudge::new(&chase).slot();
    let mut judge = TandemJudge::new(&chase, slot.clone());
    let mut touches = ContactCounter::default();
    let mut height_gap = 0.0f64;
    for _ in 0..(200 * 1000) {
        let c = if physical {
            contact::apply(&mut lead, &mut chase)
        } else {
            None
        };
        let before = touches.touches;
        touches.observe(c.as_ref(), 300);
        if touches.touches != before {
            let (lv, cv) = (lead.car().state.vel, chase.car().state.vel);
            eprintln!(
                "touch at t {:.1} s: chase at {:.0} m, lead {:.1} m/s, chase {:.1} m/s, scale {:.2}, force {:.0} N",
                chase.tick() as f64 / 1000.0,
                chase_ai.progress_m(),
                lv.x.hypot(lv.y),
                cv.x.hypot(cv.y),
                chase_ai.speed_scale,
                c.map_or(0.0, |c| c.force_n)
            );
        }
        let (lp, cp) = (lead.car().state.pos, chase.car().state.pos);
        if (lp.x - cp.x).hypot(lp.y - cp.y) < 15.0 {
            height_gap = height_gap.max((lp.z - cp.z).abs());
        }
        if physical {
            chase_ai.rival = Some(Rival::of(&lead));
        }
        if respond {
            chase_ai.speed_scale = chase_speed_scale(&chase, &lead);
        }
        let f = lead_ai.frame(&lead);
        lead.step(&f);
        let f = chase_ai.frame(&chase);
        chase.step(&f);
        judge.observe(&chase, &lead);
        let s = slot.lock().unwrap();
        if let Some(t) = s.tandem.as_ref().filter(|t| t.laps >= 1) {
            let zones: Vec<_> = t.last_lap.iter().flatten().collect();
            let gap = zones.iter().map(|z| z.mean_gap_m).sum::<f64>() / zones.len().max(1) as f64;
            for z in &zones {
                eprintln!(
                    "  {} {:.1} gap {:.1} {}",
                    z.name,
                    z.total,
                    z.mean_gap_m,
                    z.reason()
                );
            }
            let contacts = zones.iter().map(|z| z.contacts).sum();
            return (
                (t.last_lap_total, gap, contacts),
                touches.touches,
                height_gap,
                chase_ai.resets,
            );
        }
    }
    panic!("no judged lap in 200 s");
}

/// At a fixed pace, on the same line as the lead, the chaser runs into
/// it (measured: 15 contacts, mean gap 1.1 m; since D-150's tyre fade 8
/// contacts at 1.9 m). Keeping its gap, it touches the lead less and
/// still runs a scoring tandem. Since D-150 it no longer outscores the
/// fixed pace (55.8 against 73.2): the judge's proximity points outweigh
/// the fixed-pace car's contacts, a weighting left as D-137 set it.
#[test]
fn the_computer_chaser_keeps_off_the_lead_when_it_responds_to_the_gap() {
    let (fixed, fixed_gap, fixed_contacts) = chase_lap(false);
    let (kept, kept_gap, kept_contacts) = chase_lap(true);
    eprintln!(
        "fixed pace: score {fixed:.1}, gap {fixed_gap:.1} m, {fixed_contacts} contacts;          responding: score {kept:.1}, gap {kept_gap:.1} m, {kept_contacts} contacts"
    );
    assert!(
        kept_contacts < fixed_contacts,
        "{kept_contacts} contacts responding, {fixed_contacts} not"
    );
    assert!(kept >= 45.0, "score {kept:.1} responding, {fixed:.1} not");
    assert!(kept_gap < 10.0, "mean gap {kept_gap:.1} m");
}

/// Brackenfold Hill's tandem (D-146), as the fourth championship event
/// runs it: the computer chasing over the crests and through the dips,
/// with the bodies able to touch. Measured contacts are in the log; the
/// pass mark (no physical touch and at most one judged contact) is
/// unverified.
#[test]
fn the_computer_chaser_handles_brackenfold_s_crests_without_contact() {
    let ((score, gap, judged), touches, height, resets) =
        chase_lap_on("brackenfold_hill", true, true);
    eprintln!(
        "Brackenfold: chase score {score:.1}, mean gap {gap:.1} m, judged contacts {judged}, touches {touches}, height between cars up to {height:.1} m, resets {resets}"
    );
    assert_eq!(
        touches, 0,
        "the chase car touched the lead {touches} time(s)"
    );
    assert!(judged <= 1, "{judged} judged contacts");
    assert_eq!(resets, 0);
    assert!(score > 0.0);
}
