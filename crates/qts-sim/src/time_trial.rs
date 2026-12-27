// SPDX-License-Identifier: Apache-2.0
//! Verified time trial (D-167). A record is one counted lap: the state at
//! the start of the lap, every tick's inputs through it, state hashes along
//! the way, and the lap time it claims. A verifier rebuilds the session
//! from the record's header, re-simulates the inputs headless and accepts
//! the record only if every hash and the lap time come out the same, so a
//! time cannot be typed in or a lap edited. The local leaderboard lists
//! the records saved on this computer per car and track; an online board
//! could run the same check on its server (docs/ONLINE_BOARD.md).
//!
//! Size: inputs are stored per field as the change of the change from one
//! tick to the next (inputs ramped between the front end's frames give runs
//! of near-zero values), then deflated, as is the snapshot; a lap is tens
//! of kilobytes, not the megabytes of a full replay.

use crate::data::DataRoot;
use crate::session::Session;
use qts_core::input::InputFrame;
use qts_core::replay::{Replay, ReplayHeader, ReplayRecorder};
use qts_core::snapshot::{StateReader, StateWriter};
use std::path::{Path, PathBuf};

const MAGIC: &[u8; 4] = b"QTTR";
/// Version 2 adds the limits rule (D-204); version 1 records were all
/// judged by the wheel centres.
const VERSION: u32 = 2;
/// A state hash every this many ticks: a quarter of a second.
pub const HASH_INTERVAL: u32 = 250;
/// Records kept per car and track on this computer.
pub const KEEP: usize = 10;

/// One counted lap, as recorded.
#[derive(Clone, Debug, PartialEq)]
pub struct TrialRecord {
    /// The lap's replay: header, state at the lap's start, inputs, hashes.
    pub replay: Replay,
    /// The lap time claimed, ticks.
    pub lap_ticks: u64,
}

impl TrialRecord {
    /// The claimed lap time, s.
    pub fn lap_s(&self) -> f64 {
        self.lap_ticks as f64 / f64::from(self.replay.header.tick_rate_hz.max(1))
    }

    /// The compact file form.
    pub fn to_bytes(&self) -> Vec<u8> {
        let h = &self.replay.header;
        let mut w = StateWriter::recording();
        w.write_raw(MAGIC);
        w.write_u32(VERSION);
        w.write_u32(h.tick_rate_hz);
        w.write_str(&h.car_id);
        w.write_str(&h.track_id);
        w.write_u64(h.content_hash);
        w.write_str(&h.build_id);
        w.write_u32(h.hash_interval);
        w.write_u64(h.start_tick);
        w.write_str(&h.setup);
        w.write_u8(h.limits_rule);
        w.write_u64(self.lap_ticks);
        w.write_bytes(&miniz_oxide::deflate::compress_to_vec(
            &self.replay.initial_snapshot,
            10,
        ));
        w.write_u64(self.replay.frames.len() as u64);
        w.write_bytes(&miniz_oxide::deflate::compress_to_vec(
            &encode_frames(&self.replay.frames),
            10,
        ));
        w.write_u64(self.replay.hashes.len() as u64);
        for &x in &self.replay.hashes {
            w.write_u64(x);
        }
        w.into_bytes()
    }

    /// Reads a record written by [`TrialRecord::to_bytes`].
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, String> {
        let e = |e: qts_core::snapshot::SnapshotError| e.to_string();
        let mut r = StateReader::new(bytes);
        if r.read_raw(4).map_err(e)? != MAGIC {
            return Err("not a time-trial record".into());
        }
        let version = r.read_u32().map_err(e)?;
        if !(1..=VERSION).contains(&version) {
            return Err("unsupported time-trial record version".into());
        }
        let mut header = ReplayHeader {
            tick_rate_hz: r.read_u32().map_err(e)?,
            car_id: r.read_string().map_err(e)?,
            track_id: r.read_string().map_err(e)?,
            content_hash: r.read_u64().map_err(e)?,
            build_id: r.read_string().map_err(e)?,
            hash_interval: r.read_u32().map_err(e)?,
            start_tick: r.read_u64().map_err(e)?,
            setup: r.read_string().map_err(e)?,
            limits_rule: 0,
        };
        if version >= 2 {
            header.limits_rule = r.read_u8().map_err(e)?;
        }
        let lap_ticks = r.read_u64().map_err(e)?;
        let inflate = |b: &[u8]| {
            miniz_oxide::inflate::decompress_to_vec(b).map_err(|_| "corrupt record".to_string())
        };
        let initial_snapshot = inflate(r.read_bytes().map_err(e)?)?;
        let n = r.read_u64().map_err(e)? as usize;
        let frames = decode_frames(&inflate(r.read_bytes().map_err(e)?)?, n)?;
        let hn = r.read_u64().map_err(e)? as usize;
        let mut hashes = Vec::with_capacity(hn.min(1 << 20));
        for _ in 0..hn {
            hashes.push(r.read_u64().map_err(e)?);
        }
        Ok(Self {
            replay: Replay {
                header,
                initial_snapshot,
                frames,
                hashes,
                pushes: Vec::new(),
            },
            lap_ticks,
        })
    }
}

/// The seven fields of an input frame, as numbers.
fn fields(f: &InputFrame) -> [i32; 7] {
    [
        i32::from(f.steer),
        i32::from(f.throttle),
        i32::from(f.brake),
        i32::from(f.clutch),
        i32::from(f.handbrake),
        i32::from(f.gear_request),
        i32::from(f.buttons),
    ]
}

/// Field by field, the second difference of each value, zigzag varints.
fn encode_frames(frames: &[InputFrame]) -> Vec<u8> {
    let mut out = Vec::with_capacity(frames.len() * 2);
    for k in 0..7 {
        let (mut a, mut b) = (0i64, 0i64);
        for f in frames {
            let v = i64::from(fields(f)[k]);
            let d2 = v - 2 * a + b;
            b = a;
            a = v;
            let mut z = ((d2 << 1) ^ (d2 >> 63)) as u64;
            loop {
                let byte = (z & 0x7f) as u8;
                z >>= 7;
                if z == 0 {
                    out.push(byte);
                    break;
                }
                out.push(byte | 0x80);
            }
        }
    }
    out
}

fn decode_frames(bytes: &[u8], n: usize) -> Result<Vec<InputFrame>, String> {
    let mut cols = vec![vec![0i64; n]; 7];
    let mut at = 0usize;
    for col in cols.iter_mut() {
        let (mut a, mut b) = (0i64, 0i64);
        for slot in col.iter_mut() {
            let (mut z, mut shift) = (0u64, 0u32);
            loop {
                let byte = *bytes.get(at).ok_or("record inputs cut short")?;
                at += 1;
                z |= u64::from(byte & 0x7f) << shift;
                if byte & 0x80 == 0 {
                    break;
                }
                shift += 7;
                if shift > 63 {
                    return Err("corrupt record inputs".into());
                }
            }
            let d2 = (z >> 1) as i64 ^ -((z & 1) as i64);
            let v = d2 + 2 * a - b;
            b = a;
            a = v;
            *slot = v;
        }
    }
    let to = |v: i64| -> Result<i32, String> {
        i32::try_from(v).map_err(|_| "corrupt record inputs".to_string())
    };
    (0..n)
        .map(|i| {
            Ok(InputFrame {
                steer: to(cols[0][i])? as i16,
                throttle: to(cols[1][i])? as i16,
                brake: to(cols[2][i])? as i16,
                clutch: to(cols[3][i])? as i16,
                handbrake: to(cols[4][i])? as i16,
                gear_request: to(cols[5][i])? as i8,
                buttons: to(cols[6][i])? as u16,
            })
        })
        .collect()
}

/// A record checked by re-simulation.
#[derive(Clone, Debug, PartialEq)]
pub struct Verified {
    /// The lap time the re-simulation gives, s.
    pub lap_s: f64,
    /// Hash checkpoints compared.
    pub checkpoints: usize,
}

/// Re-simulates `record` headless against the data in `root` (D-167).
/// Rejected if the data or build differ, any state hash differs, or the
/// lap the inputs drive is not the lap time claimed or does not count.
pub fn verify(root: &DataRoot, record: &TrialRecord) -> Result<Verified, String> {
    let replay = &record.replay;
    let mut session = Session::for_replay(root, &replay.header)?;
    if replay.header.build_id != qts_core::constants::build_id() {
        return Err(format!(
            "recorded on build {}, this is {}",
            replay.header.build_id,
            qts_core::constants::build_id()
        ));
    }
    let runs_before = {
        // The state at the lap's start, then every input.
        qts_core::snapshot::restore_bytes(&mut session, &replay.initial_snapshot)
            .map_err(|e| e.to_string())?;
        session.timing().runs
    };
    let report = replay.verify(&mut session).map_err(|e| e.to_string())?;
    if let Some((tick, _, _)) = report.first_mismatch {
        return Err(format!(
            "state differs from the recording at tick {tick}: rejected"
        ));
    }
    if report.checkpoints == 0 {
        return Err("no hash checkpoints to compare".into());
    }
    let t = session.timing();
    if t.runs != runs_before + 1 {
        return Err("the inputs do not drive one counted lap".into());
    }
    if t.last_ticks != record.lap_ticks {
        return Err(format!(
            "the inputs drive a {:.3} s lap, the record claims {:.3} s",
            t.last_ticks as f64 / f64::from(replay.header.tick_rate_hz),
            record.lap_s()
        ));
    }
    Ok(Verified {
        lap_s: record.lap_s(),
        checkpoints: report.checkpoints,
    })
}

/// Records laps as they are driven: a recorder from each lap's start, kept
/// when the lap counts and is among this computer's best for the car and
/// track. Runs on the physics thread; saving is a small file write.
pub struct TrialKeeper {
    dir: Option<PathBuf>,
    rec: Option<ReplayRecorder>,
    seen: (u32, u32),
    started: u64,
    /// The last record saved, for the front end.
    pub last_saved: Option<PathBuf>,
}

impl TrialKeeper {
    /// Keeps records in `dir` (`records/CAR__TRACK/`), or none.
    pub fn new(session: &Session, dir: Option<&Path>) -> Self {
        let t = session.timing();
        Self {
            dir: dir.map(Path::to_path_buf),
            rec: None,
            seen: (t.runs, t.invalid_runs),
            started: u64::MAX,
            last_saved: None,
        }
    }

    /// After every tick, with the frame that drove it. `eligible` is false
    /// while the computer drives or another car is on the track (whose
    /// contact a record does not carry): no lap begun then is kept.
    pub fn observe(&mut self, session: &Session, frame: InputFrame, eligible: bool) {
        if !eligible {
            let t = session.timing();
            self.rec = None;
            self.seen = (t.runs, t.invalid_runs);
            self.started = t.start_tick;
            return;
        }
        // This tick's input belongs to the lap in progress, including the
        // tick that finishes it.
        if let Some(rec) = self.rec.as_mut() {
            rec.record(frame, session);
        }
        let t = session.timing();
        let now = (t.runs, t.invalid_runs);
        if now != self.seen {
            if now.0 > self.seen.0 {
                if let Some(rec) = self.rec.take() {
                    self.save(session, rec);
                }
            }
            self.rec = None;
            self.seen = now;
        }
        if t.running && t.start_tick != self.started {
            // A lap just began: the state at its start, after this tick.
            self.started = t.start_tick;
            self.rec = Some(ReplayRecorder::start(
                session.replay_header(HASH_INTERVAL),
                session,
            ));
        } else if !t.running {
            self.rec = None;
        }
    }

    /// Keeps a counted lap if it is among this computer's best.
    fn save(&mut self, session: &Session, rec: ReplayRecorder) {
        let Some(dir) = self.dir.clone() else {
            return;
        };
        let record = TrialRecord {
            replay: rec.finish(),
            lap_ticks: session.timing().last_ticks,
        };
        let folder = dir.join(format!(
            "{}__{}",
            record.replay.header.car_id, record.replay.header.track_id
        ));
        let mut entries = board(&folder);
        if entries.len() >= KEEP && entries.last().is_some_and(|b| b.lap_s <= record.lap_s()) {
            return;
        }
        if std::fs::create_dir_all(&folder).is_err() {
            return;
        }
        let path = folder.join(format!("{:09}.qtr", record.lap_ticks));
        if std::fs::write(&path, record.to_bytes()).is_ok() {
            self.last_saved = Some(path.clone());
            entries.retain(|b| b.path != path);
            for old in entries.iter().skip(KEEP.saturating_sub(1)) {
                let _ = std::fs::remove_file(&old.path);
                let _ = std::fs::remove_file(old.path.with_extension("ok"));
            }
        }
    }
}

/// One line of the local leaderboard.
#[derive(Clone, Debug, PartialEq)]
pub struct BoardEntry {
    /// The record's file.
    pub path: PathBuf,
    /// The lap time it claims, s.
    pub lap_s: f64,
    /// Bytes on disk.
    pub bytes: u64,
    /// The check's result, if it has been run (a `.ok` file beside it).
    pub verified: Option<bool>,
}

/// The records in a car and track's folder, fastest first.
pub fn board(folder: &Path) -> Vec<BoardEntry> {
    let mut out: Vec<BoardEntry> = std::fs::read_dir(folder)
        .map(|r| {
            r.flatten()
                .filter(|e| e.path().extension().is_some_and(|x| x == "qtr"))
                .filter_map(|e| {
                    let path = e.path();
                    let bytes = std::fs::read(&path).ok()?;
                    let rec = TrialRecord::from_bytes(&bytes).ok()?;
                    let mark = path.with_extension("ok");
                    let verified = std::fs::read_to_string(&mark)
                        .ok()
                        .map(|s| s.trim() == "verified");
                    Some(BoardEntry {
                        lap_s: rec.lap_s(),
                        bytes: bytes.len() as u64,
                        path,
                        verified,
                    })
                })
                .collect()
        })
        .unwrap_or_default();
    out.sort_by(|a, b| a.lap_s.total_cmp(&b.lap_s));
    out
}

/// Verifies a record file and writes the result beside it (`.ok`).
pub fn verify_file(root: &DataRoot, path: &Path) -> Result<Verified, String> {
    let bytes = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let record = TrialRecord::from_bytes(&bytes)?;
    let result = verify(root, &record);
    let _ = std::fs::write(
        path.with_extension("ok"),
        if result.is_ok() {
            "verified\n"
        } else {
            "rejected\n"
        },
    );
    result
}
