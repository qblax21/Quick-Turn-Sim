// SPDX-License-Identifier: Apache-2.0
//! The best run through each judged drift zone, as a ghost (D-162): while
//! a zone is judged the car's pose is kept 25 times a second; when the
//! zone closes with no penalty and a better score than the zone's best,
//! that run becomes the zone's ghost, saved per car and track. Driving into
//! the zone again shows the ghost from the moment the zone began, so the
//! two runs are compared through the same corner.
//!
//! Presentation only: nothing here feeds back into the simulation. The
//! poses come from the deterministic simulation, so the same inputs make
//! the same ghost, byte for byte.

use crate::drift::DriftJudge;
use crate::ghost::GhostLap;
use crate::host::RenderPose;
use crate::session::Session;
use qts_core::step::Simulation;
use std::path::{Path, PathBuf};

/// Ticks between kept poses: 25 a second at 1000 Hz.
pub const SAMPLE_TICKS: u32 = 40;
/// Most poses kept for one zone: 16 s, under 50 KB on disk.
pub const MAX_POSES: usize = 400;

/// The zone ghosts of one car on one track.
pub struct ZoneGhosts {
    dir: Option<PathBuf>,
    car: String,
    track: String,
    rate: u32,
    names: Vec<String>,
    best: Vec<Option<GhostLap>>,
    /// The zone being recorded: index, first tick, poses.
    rec: Option<(usize, u64, Vec<RenderPose>)>,
}

impl ZoneGhosts {
    /// The ghosts saved in `dir` for this session's car and track (none
    /// on a track without judged zones, or with `dir` `None`).
    pub fn new(session: &Session, dir: Option<&Path>) -> Self {
        let names: Vec<String> = session
            .track()
            .def()
            .drift
            .as_ref()
            .map(|d| d.zones.iter().map(|z| z.name.clone()).collect())
            .unwrap_or_default();
        let mut g = Self {
            dir: dir.map(Path::to_path_buf),
            car: session.car().params().id.clone(),
            track: session.track().def().id.clone(),
            rate: session.tick_rate_hz(),
            best: vec![None; names.len()],
            names,
            rec: None,
        };
        for i in 0..g.names.len() {
            g.best[i] = g
                .path(i)
                .and_then(|p| std::fs::read(p).ok())
                .and_then(|b| GhostLap::from_bytes(&b).ok())
                .filter(|l| l.car_id == g.car && l.track_id == g.track);
        }
        g
    }

    /// File for zone `i`.
    pub fn path(&self, i: usize) -> Option<PathBuf> {
        let safe: String = self.names[i]
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() { c } else { '_' })
            .collect();
        self.dir
            .as_ref()
            .map(|d| d.join(format!("{}__{}__{}.zghost", self.car, self.track, safe)))
    }

    /// The best run of zone `i`, if there is one.
    pub fn best(&self, i: usize) -> Option<&GhostLap> {
        self.best.get(i).and_then(Option::as_ref)
    }

    /// After every tick, with the judge that has just observed it and the
    /// car's pose. Returns the index of a zone whose ghost was replaced.
    pub fn observe(
        &mut self,
        session: &Session,
        judge: &DriftJudge,
        pose: &RenderPose,
    ) -> Option<usize> {
        let tick = session.tick();
        let mut replaced = None;
        if let Some((i, score)) = judge.just_closed() {
            if let Some((ri, start, poses)) = self.rec.take() {
                let better = self.best[*i]
                    .as_ref()
                    .and_then(|b| b.drift_score)
                    .is_none_or(|b| score.total > b);
                if ri == *i
                    && score.penalty.is_none()
                    && score.total > 0.0
                    && better
                    && !poses.is_empty()
                {
                    let lap = GhostLap {
                        car_id: self.car.clone(),
                        track_id: self.track.clone(),
                        tick_rate_hz: self.rate,
                        lap_ticks: tick - start,
                        sample_ticks: SAMPLE_TICKS,
                        poses,
                        setup: String::new(),
                        drift_score: Some(score.total),
                    };
                    if let Some(p) = self.path(*i) {
                        if let Some(d) = p.parent() {
                            let _ = std::fs::create_dir_all(d);
                        }
                        let _ = std::fs::write(p, lap.to_bytes());
                    }
                    self.best[*i] = Some(lap);
                    replaced = Some(*i);
                }
            }
        }
        match judge.current_zone() {
            Some(i) => {
                if self.rec.as_ref().is_none_or(|r| r.0 != i) {
                    self.rec = Some((i, tick, Vec::new()));
                }
                if let Some((_, start, poses)) = self.rec.as_mut() {
                    if (tick - *start) % u64::from(SAMPLE_TICKS) == 0 && poses.len() < MAX_POSES {
                        poses.push(*pose);
                    }
                }
            }
            None if judge.just_closed().is_none() => self.rec = None,
            None => {}
        }
        replaced
    }

    /// The ghost's pose now, while a zone with a best run is being driven.
    pub fn pose_now(&self, session: &Session) -> Option<RenderPose> {
        let (i, start, _) = self.rec.as_ref()?;
        let best = self.best(*i)?;
        best.pose_at((session.tick() - start) as f64)
    }
}
