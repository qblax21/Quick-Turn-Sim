// SPDX-License-Identifier: Apache-2.0
//! The concrete simulation: sessions, tracks, data loading and hosts.
//!
//! - [`data`]: locating and loading files under `data/`, with provenance
//!   enforcement.
//! - [`track`]: surface map, paths, cones and timing gates.
//! - [`session`]: [`session::Session`], one car on one track, implementing
//!   [`qts_core::Simulation`].
//! - [`drivers`]: scripted drivers for headless runs and tests.
//! - [`telemetry`]: the channel list and the mapping from session state to
//!   telemetry rows.
//! - [`host`]: the real-time host that runs a session against the wall
//!   clock and drives force feedback. Hosts are the only place a clock is
//!   read.
//!
//! The `qts-sim` binary in this crate is a thin command-line wrapper.

pub mod ai;
pub mod championship;
pub mod coach;
pub mod cold_start;
pub mod contact;
pub mod data;
pub mod direct_input;
pub mod drift;
pub mod drift_school;
pub mod drift_sheet;
pub mod drivers;
pub mod ffb_log;
pub mod ghost;
pub mod host;
pub mod lap_telemetry;
pub mod playback;
pub mod session;
pub mod setup;
pub mod tandem;
pub mod telemetry;
pub mod time_trial;
pub mod tire_plots;
pub mod track;
pub mod tyre_log;
pub mod tyre_rig;
pub mod wheel_link;
pub mod zone_ghost;

pub use data::{DataError, DataRoot};
pub use session::{Session, SessionAssets, SessionConfig, Timing};
pub use setup::Setup;
pub use track::Track;
