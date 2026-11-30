// SPDX-License-Identifier: Apache-2.0
//! Fifty force-feedback sessions in a row (D-147): the real-time host on
//! its own thread opens the null device, loses it through the software
//! unplug (the D-140 device-loss path), gets it back, closes it and shuts
//! down, fifty times over, and every shutdown is clean. No real wheel is
//! ever opened: the null device stands in for it.

mod common;

use common::*;
use qts_sim::host::{HostCommand, HostOptions, RealtimeHost};
use qts_sim::wheel_link::WheelLink;
use std::time::{Duration, Instant};

fn wait_for(host: &RealtimeHost, what: &str, test: impl Fn(&qts_sim::host::HostStatus) -> bool) {
    let start = Instant::now();
    while !test(&host.status()) {
        assert!(
            start.elapsed() < Duration::from_secs(10),
            "timed out waiting for {what}"
        );
        std::thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn fifty_ffb_sessions_start_and_stop_cleanly() {
    for i in 0..50 {
        let options = HostOptions {
            ffb: data().load_ffb("generic_wheel").unwrap().value,
            max_catch_up_ticks: 100,
            interpolate_inputs: false,
            ghost_path: None,
        };
        let host = RealtimeHost::start(session("hatch_tern_gt", "test_track"), options)
            .expect("host starts");
        host.send(HostCommand::OpenDevice {
            id: "null".into(),
            window: None,
        });
        wait_for(&host, "the device to open", |s| {
            s.wheel == WheelLink::Connected
        });
        // Every other session loses the wheel and gets it back before
        // closing; the rest close while it is lost.
        host.send(HostCommand::SimulateUnplug(true));
        wait_for(&host, "the wheel to be lost", |s| {
            s.wheel == WheelLink::Lost
        });
        if i % 2 == 0 {
            host.send(HostCommand::SimulateUnplug(false));
            wait_for(&host, "the wheel to come back", |s| {
                s.wheel != WheelLink::Lost
            });
            host.send(HostCommand::CloseDevice);
        }
        let session = host.stop();
        assert!(
            session.is_some(),
            "session {i}: the sim thread did not finish cleanly"
        );
    }
}
