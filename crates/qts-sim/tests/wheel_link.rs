// SPDX-License-Identifier: Apache-2.0
//! Losing the wheel mid-session and getting it back (D-140), through the
//! software unplug: the force stops at once, the session pauses and is not
//! stepped on stale pedals, the devices come back by themselves with their
//! preset and calibration, and the player resumes.

mod common;

use common::*;
use qts_core::input::InputFrame;
use qts_core::step::Simulation;
use qts_ffb::{DeviceInfo, FfbDevice, FfbError, InputSource, RawInputState};
use qts_sim::direct_input::{AxisAction, AxisBinding, DirectInputMap, DirectInputs, PedalShape};
use qts_sim::host::{HostCommand, HostOptions, SteppedHost};
use qts_sim::wheel_link::{DeviceOpener, WheelLink};
use std::sync::{Arc, Mutex};

/// What the test wheel was told, shared with the test.
#[derive(Default)]
struct Log {
    torques: Vec<f32>,
    stops: u32,
    opens: u32,
}

struct Wheel {
    info: DeviceInfo,
    log: Arc<Mutex<Log>>,
}

impl FfbDevice for Wheel {
    fn info(&self) -> &DeviceInfo {
        &self.info
    }
    fn set_torque(&mut self, n: f32) -> Result<(), FfbError> {
        self.log.lock().unwrap().torques.push(n);
        Ok(())
    }
    fn read_steering(&mut self) -> Result<Option<f32>, FfbError> {
        Ok(Some(0.05))
    }
    fn stop(&mut self) -> Result<(), FfbError> {
        self.log.lock().unwrap().stops += 1;
        Ok(())
    }
}

struct Pedals {
    info: DeviceInfo,
    state: RawInputState,
}

impl InputSource for Pedals {
    fn info(&self) -> &DeviceInfo {
        &self.info
    }
    fn read_state(&mut self) -> Result<RawInputState, FfbError> {
        Ok(self.state)
    }
}

fn info(id: &str) -> DeviceInfo {
    DeviceInfo {
        id: id.into(),
        name: format!("Test {id}"),
        has_force_feedback: id == "wheel",
        backend: "test",
    }
}

/// Full throttle on the pedals' axis 1.
fn pedals() -> Pedals {
    let mut state = RawInputState::default();
    state.axes[1] = 1.0;
    Pedals {
        info: info("pedals"),
        state,
    }
}

fn opener(log: Arc<Mutex<Log>>) -> DeviceOpener {
    DeviceOpener {
        ffb: Arc::new(move |id, _| {
            log.lock().unwrap().opens += 1;
            Ok(Box::new(Wheel {
                info: info(id),
                log: log.clone(),
            }) as Box<dyn FfbDevice>)
        }),
        input: Arc::new(|_| Ok(Box::new(pedals()) as Box<dyn InputSource>)),
        list: Arc::new(|| vec![info("wheel"), info("pedals")]),
    }
}

fn throttle_map() -> DirectInputMap {
    DirectInputMap {
        axes: vec![AxisBinding {
            action: AxisAction::Throttle,
            device: "pedals".into(),
            axis: 1,
            min: -1.0,
            center: -1.0,
            max: 1.0,
            invert: false,
            shape: PedalShape::default(),
        }],
        buttons: vec![],
    }
}

#[test]
fn a_lost_wheel_pauses_stops_the_force_and_comes_back_with_its_preset() {
    let root = data();
    let ffb = root.load_ffb("generic_wheel").unwrap().value;
    let preset_gain = ffb.gain;
    let session = session("hatch_tern_gt", "test_track");
    let mut host = SteppedHost::new(
        session,
        HostOptions {
            ffb,
            max_catch_up_ticks: 100,
            interpolate_inputs: false,
            ghost_path: None,
        },
    )
    .unwrap();
    let log = Arc::new(Mutex::new(Log::default()));
    host.set_device_opener(opener(log.clone()));
    host.command(HostCommand::OpenDevice {
        id: "wheel".into(),
        window: None,
    });
    let (direct, errors) = DirectInputs::open(throttle_map(), |_| {
        Ok(Box::new(pedals()) as Box<dyn InputSource>)
    });
    assert!(errors.is_empty());
    host.command(HostCommand::SetDirectInputs(Some(Box::new(direct))));
    host.command(HostCommand::SetFfbEnabled(true));
    host.set_input(InputFrame::default());
    assert_eq!(host.wheel(), (WheelLink::Connected, false));

    // Two seconds on full throttle from the pedals: the car moves and the
    // wheel gets force.
    for _ in 0..200 {
        host.advance(0.01);
    }
    let speed = host.session().car().output().speed;
    assert!(speed > 3.0, "speed {speed}");
    assert!(log.lock().unwrap().torques.iter().any(|t| t.abs() > 0.0));

    // Unplugged: the next tick finds it gone.
    host.command(HostCommand::SimulateUnplug(true));
    let tick = host.session().tick();
    let stops = log.lock().unwrap().stops;
    let torques = log.lock().unwrap().torques.len();
    host.advance(0.01);
    assert_eq!(host.wheel(), (WheelLink::Lost, true));
    assert!(
        log.lock().unwrap().stops > stops,
        "the force was not stopped"
    );
    // At most the one tick in which the loss was found ran.
    let lost_tick = host.session().tick();
    assert!(lost_tick <= tick + 1, "ticks ran on after the loss");
    // Paused: no ticks and no force while it is gone, and asking to resume
    // does nothing.
    host.command(HostCommand::SetPaused(false));
    for _ in 0..100 {
        host.advance(0.01);
        host.retry_wheel_now();
    }
    assert_eq!(host.wheel(), (WheelLink::Lost, true));
    assert_eq!(host.session().tick(), lost_tick);
    assert!(log.lock().unwrap().torques.len() <= torques + 1);

    // Plugged back in: it reconnects by itself and waits for the player.
    let opens = log.lock().unwrap().opens;
    host.command(HostCommand::SimulateUnplug(false));
    host.retry_wheel_now();
    assert_eq!(host.wheel(), (WheelLink::Reconnected, true));
    assert_eq!(log.lock().unwrap().opens, opens + 1);
    host.advance(0.5);
    assert_eq!(
        host.session().tick(),
        lost_tick,
        "it ran before the player resumed"
    );

    // Resumed: force comes back with the preset's gain, and the throttle
    // calibration still drives the car.
    host.command(HostCommand::SetPaused(false));
    assert_eq!(host.wheel(), (WheelLink::Connected, false));
    let torques = log.lock().unwrap().torques.len();
    for _ in 0..100 {
        host.advance(0.01);
    }
    assert!(host.session().tick() > lost_tick + 900);
    assert!(log.lock().unwrap().torques.len() > torques);
    assert!(host.session().car().output().speed > speed);
    assert_eq!(host.ffb_config().gain, preset_gain);
}
