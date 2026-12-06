// SPDX-License-Identifier: Apache-2.0
//! Setup share codes and base setups (D-175): a code holds any setup of any
//! car in under 200 characters and reads back exactly; another version or
//! another car is refused; every setting has an effect line; and the
//! Kestrel RC's Drift Beginner and Drift Pro are driven clean on Harrow.

mod common;

use common::*;
use qts_sim::ai::{run_laps, AiConfig, AiDriver};
use qts_sim::session::{Session, SessionAssets};
use qts_sim::setup::{base_setups, setup_effect, setup_items, Setup, SetupItem};

fn items(car_id: &str) -> Vec<SetupItem> {
    let root = data();
    let car = root.load_car(car_id).unwrap().value;
    let f = root.load_tire(&car.tire_front).unwrap().value;
    let r = root.load_tire(&car.tire_rear).unwrap().value;
    setup_items(&car, &f, &r)
}

#[test]
fn codes_hold_any_setup_in_under_200_characters() {
    for car in ["coupe_kestrel_rc", "hatch_tern_gt"] {
        let items = items(car);
        // Every setting changed, to its maximum: the longest code there is.
        let mut all = Setup::default();
        for it in &items {
            all.values.insert(it.key.clone(), it.max);
            assert!(
                !setup_effect(&it.key).is_empty(),
                "{}: no effect line",
                it.key
            );
        }
        let code = all.to_share_code(car, &items);
        eprintln!(
            "{car}: {} settings, {} characters: {code}",
            items.len(),
            code.len()
        );
        assert!(code.len() < 200, "{car}: {} characters", code.len());
        let back = Setup::from_share_code(&code, car, &items).unwrap();
        for it in &items {
            let (a, b) = (all.values[&it.key], back.values[&it.key]);
            assert!(
                (a - b).abs() < it.step * 0.01,
                "{}: {a} came back as {b}",
                it.key
            );
        }
        // The car as delivered is a short code.
        let none = Setup::default().to_share_code(car, &items);
        assert!(Setup::from_share_code(&none, car, &items)
            .unwrap()
            .values
            .is_empty());
    }
}

#[test]
fn codes_check_the_version_and_the_car() {
    let kestrel = items("coupe_kestrel_rc");
    let mut s = Setup::default();
    s.values.insert("rear.pressure_kpa".into(), 250.0);
    let code = s.to_share_code("coupe_kestrel_rc", &kestrel);
    let tern = items("hatch_tern_gt");
    let other_car = Setup::from_share_code(&code, "hatch_tern_gt", &tern).unwrap_err();
    assert!(other_car.contains("another car"), "{other_car}");
    let newer = code.replacen("QTS1", "QTS2", 1);
    let e = Setup::from_share_code(&newer, "coupe_kestrel_rc", &kestrel).unwrap_err();
    assert!(e.contains("another version"), "{e}");
    assert!(Setup::from_share_code("hello", "coupe_kestrel_rc", &kestrel).is_err());
    // A car whose list of adjustments changed reads as another car.
    let mut changed = kestrel.clone();
    changed[0].max += 5.0;
    assert!(Setup::from_share_code(&code, "coupe_kestrel_rc", &changed).is_err());
}

/// Both base setups load, apply to the car, and the computer driver laps
/// Harrow clean on each, as it does on the safe drift baseline (D-126).
#[test]
fn the_kestrel_base_setups_are_driven_clean() {
    let root = data();
    let bases = base_setups(root.path(), "coupe_kestrel_rc").unwrap();
    let names: Vec<&str> = bases.iter().map(|b| b.1.name.as_str()).collect();
    assert_eq!(names, ["Drift Beginner", "Drift Pro"]);
    for (_, setup) in &bases {
        let assets = SessionAssets::load(&root, "coupe_kestrel_rc", "harrow_drift_park")
            .unwrap()
            .with_setup(setup)
            .unwrap();
        let mut s = Session::new(assets, AiDriver::session_config()).unwrap();
        let mut ai = AiDriver::new(s.track(), AiConfig::drift(0.9)).unwrap();
        let run = run_laps(&mut s, &mut ai, 2, 300.0);
        eprintln!("{}: laps {:?}, resets {}", setup.name, run.laps, ai.resets);
        assert_eq!(run.laps.len(), 2, "{}: laps {:?}", setup.name, run.laps);
        assert_eq!(ai.resets, 0, "{}", setup.name);
        let (_, counted, score) = run.laps[1];
        assert!(
            counted,
            "{}: the timed lap broke the track limits",
            setup.name
        );
        assert!(
            score.unwrap_or(0.0) > 10.0,
            "{}: score {score:?}",
            setup.name
        );
    }
}
