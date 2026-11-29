// SPDX-License-Identifier: Apache-2.0
//! Tandem battle (D-142): the computer chasing a lead car keeps its gap by
//! speeding up and easing off, and the tandem judge (D-137) scores it as
//! it scores a player chasing.

mod common;

use common::*;
use qts_core::step::Simulation;
use qts_sim::ai::{AiConfig, AiDriver};
use qts_sim::drift::DriftJudge;
use qts_sim::drivers::Driver;
use qts_sim::session::Session;
use qts_sim::tandem::{chase_speed_scale, TandemJudge};

/// One judged lap of Harrow, the computer leading (standing in for the
/// player) and the computer chasing from 10 m behind. Returns the chase
/// score, the mean body gap over the lap's judged zones and the contacts.
fn chase_lap(respond: bool) -> (f64, f64, u32) {
    let root = data();
    let mk = || {
        Session::from_data(
            &root,
            "coupe_kestrel_rc",
            "harrow_drift_park",
            AiDriver::session_config(),
        )
        .unwrap()
    };
    let (mut lead, mut chase) = (mk(), mk());
    let mut lead_ai = AiDriver::new(lead.track(), AiConfig::drift(0.85)).unwrap();
    let mut chase_ai = AiDriver::new(chase.track(), AiConfig::drift(0.85)).unwrap();
    chase_ai.place_behind(&mut chase, 10.0);
    let slot = DriftJudge::new(&chase).slot();
    let mut judge = TandemJudge::new(&chase, slot.clone());
    for _ in 0..(200 * 1000) {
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
            return (t.last_lap_total, gap, contacts);
        }
    }
    panic!("no judged lap in 200 s");
}

/// At a fixed pace, on the same line as the lead, the chaser runs into
/// it (measured: 15 contacts, mean gap 1.1 m). Keeping its gap, it does
/// not touch the lead and scores at least as well.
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
    assert!(kept >= fixed, "score {kept:.1} responding, {fixed:.1} not");
    assert!(kept_gap < 10.0, "mean gap {kept_gap:.1} m");
}
