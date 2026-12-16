// SPDX-License-Identifier: Apache-2.0
//! The drift setup sheet (D-197): a narrower view of the garage for a
//! drift car, with each range taken from what real drift builds of its
//! reference car run (and the source written beside it), plus presets
//! that each say which way they move the drift angle.
//!
//! A sheet changes nothing the garage could not: its keys are garage keys,
//! its ranges sit inside the garage's, and a preset is an ordinary
//! [`Setup`] made from the car's safe drift baseline. It lives in
//! `data/setups/drift_sheet/<car>.toml`; cars without one have no sheet.

use crate::setup::{setup_items, Setup, SetupItem};
use qts_tire::TireParams;
use qts_vehicle::CarParams;
use serde::Deserialize;
use std::collections::BTreeMap;
use std::path::Path;

/// Folder of the sheets, under the data root.
pub const DRIFT_SHEET_DIR: &str = "setups/drift_sheet";

/// One adjustment on the sheet.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct SheetItem {
    /// Garage key.
    pub key: String,
    /// Lowest value on the sheet.
    pub min: f64,
    /// Highest value on the sheet.
    pub max: f64,
    /// Step of the control.
    pub step: f64,
    /// Where the range comes from.
    pub source: String,
}

/// Which way a preset should move the steady drift angle.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Expect {
    /// More angle than the baseline.
    More,
    /// Less angle than the baseline.
    Less,
    /// The baseline's own values: no change.
    Same,
}

/// A preset: values applied over the baseline.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct SheetPreset {
    /// Name on the button.
    pub name: String,
    /// Heading it sits under.
    pub group: String,
    /// Which way it moves the drift angle.
    pub expect: Expect,
    /// One line on why.
    pub note: String,
    /// Values by garage key.
    pub values: BTreeMap<String, f64>,
}

/// A car's drift sheet.
#[derive(Clone, Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct DriftSheet {
    /// The car it is for.
    pub car: String,
    /// Folder under `data/setups` holding the baseline the presets start
    /// from.
    pub baseline: String,
    /// Adjustments, in sheet order.
    #[serde(rename = "item")]
    pub items: Vec<SheetItem>,
    /// Presets, in sheet order.
    #[serde(rename = "preset", default)]
    pub presets: Vec<SheetPreset>,
}

impl DriftSheet {
    /// Loads the sheet for `car_id`, or `None` if it has none.
    pub fn load(root: &Path, car_id: &str) -> Result<Option<Self>, String> {
        let path = root.join(DRIFT_SHEET_DIR).join(format!("{car_id}.toml"));
        let text = match std::fs::read_to_string(&path) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(format!("{}: {e}", path.display())),
        };
        let sheet: Self = toml::from_str(&text).map_err(|e| format!("{}: {e}", path.display()))?;
        if sheet.car != car_id {
            return Err(format!(
                "{}: `car` is `{}` but the file is `{car_id}`",
                path.display(),
                sheet.car
            ));
        }
        Ok(Some(sheet))
    }

    /// Checks the sheet against the car: every key is a garage key, every
    /// range sits inside the garage's and holds the car's own value, every
    /// source is written, and every preset stays inside the sheet.
    pub fn check(
        &self,
        car: &CarParams,
        tire_front: &TireParams,
        tire_rear: &TireParams,
    ) -> Result<(), String> {
        let garage = setup_items(car, tire_front, tire_rear);
        for item in &self.items {
            let g = garage
                .iter()
                .find(|g| g.key == item.key)
                .ok_or_else(|| format!("drift sheet: `{}` is not a garage key", item.key))?;
            let slack = 0.5 * g.step;
            if item.min < g.min - slack || item.max > g.max + slack || item.min >= item.max {
                return Err(format!(
                    "drift sheet: {} {} to {} is not inside the garage's {} to {}",
                    item.key, item.min, item.max, g.min, g.max
                ));
            }
            let half = 0.5 * item.step;
            if g.default < item.min - half || g.default > item.max + half {
                return Err(format!(
                    "drift sheet: {} {} to {} leaves out the car's own {}",
                    item.key, item.min, item.max, g.default
                ));
            }
            if item.source.trim().is_empty() {
                return Err(format!("drift sheet: {} has no source", item.key));
            }
        }
        for p in &self.presets {
            for (key, &v) in &p.values {
                let item = self.items.iter().find(|i| &i.key == key).ok_or_else(|| {
                    format!(
                        "drift sheet: preset `{}` sets {key}, not on the sheet",
                        p.name
                    )
                })?;
                let half = 0.5 * item.step;
                if v < item.min - half || v > item.max + half {
                    return Err(format!(
                        "drift sheet: preset `{}` sets {key} = {v}, outside {} to {}",
                        p.name, item.min, item.max
                    ));
                }
            }
        }
        Ok(())
    }

    /// The sheet's items as garage items with the sheet's ranges, for the
    /// screen.
    pub fn garage_items(
        &self,
        car: &CarParams,
        tire_front: &TireParams,
        tire_rear: &TireParams,
    ) -> Vec<(SetupItem, String)> {
        let garage = setup_items(car, tire_front, tire_rear);
        self.items
            .iter()
            .filter_map(|i| {
                let g = garage.iter().find(|g| g.key == i.key)?;
                Some((
                    SetupItem {
                        min: i.min,
                        max: i.max,
                        step: i.step,
                        ..g.clone()
                    },
                    i.source.clone(),
                ))
            })
            .collect()
    }

    /// `preset` applied over `baseline`, named after the preset.
    pub fn preset_setup(&self, baseline: &Setup, preset: &SheetPreset) -> Setup {
        let mut s = baseline.clone();
        s.name = preset.name.clone();
        for (k, &v) in &preset.values {
            s.values.insert(k.clone(), v);
        }
        s
    }
}
