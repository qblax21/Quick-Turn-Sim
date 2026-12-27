// SPDX-License-Identifier: Apache-2.0
//! Keeping hold of the wheel (D-140): how the host opens devices, and a
//! switch that unplugs them in software, so losing the wheel mid-session
//! and getting it back can be tested without pulling a cable.
//!
//! The host treats any failed read or force command as the wheel gone: it
//! stops the force at once, pauses, and tries to open the same devices
//! again twice a second, by identifier and then by name. The
//! force-feedback preset lives in the host's pipeline and the calibration
//! in its input map, so both are still there when the devices come back.

use qts_ffb::{DeviceInfo, FfbDevice, FfbError, InputSource, NullDevice, RawInputState};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

type OpenFfb = dyn Fn(&str, Option<isize>) -> Result<Box<dyn FfbDevice>, FfbError> + Send + Sync;
type OpenInput = dyn Fn(&str) -> Result<Box<dyn InputSource>, FfbError> + Send + Sync;
type ListDevices = dyn Fn() -> Vec<DeviceInfo> + Send + Sync;

/// How the host opens devices: the platform's own by default, or a test's.
#[derive(Clone)]
pub struct DeviceOpener {
    /// Opens a force-feedback device by identifier.
    pub ffb: Arc<OpenFfb>,
    /// Opens an input device by identifier.
    pub input: Arc<OpenInput>,
    /// Lists attached devices, for finding one again by name.
    pub list: Arc<ListDevices>,
}

impl Default for DeviceOpener {
    /// DirectInput, plus `null`: a device that goes nowhere, for checking
    /// the game's handling on a computer with no wheel.
    fn default() -> Self {
        Self {
            ffb: Arc::new(|id, window| {
                if id == "null" {
                    return Ok(Box::new(NullDevice::default()) as Box<dyn FfbDevice>);
                }
                // `probe` (D-206): the listing work opening a DirectInput
                // device does (every attached controller, twice), then a
                // null device. Measures where opening stalls without
                // touching a real wheel.
                if id == "probe" {
                    let _ = qts_ffb::platform::enumerate();
                    let _ = qts_ffb::platform::enumerate();
                    return Ok(Box::new(NullDevice::default()) as Box<dyn FfbDevice>);
                }
                qts_ffb::platform::open(id, window)
            }),
            input: Arc::new(qts_ffb::platform::open_input),
            list: Arc::new(|| qts_ffb::platform::enumerate().unwrap_or_default()),
        }
    }
}

/// Where the wheel stands.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum WheelLink {
    /// No device was asked for.
    #[default]
    None,
    /// Open and answering.
    Connected,
    /// It stopped answering: force off, session paused, reconnecting.
    Lost,
    /// Back, with its preset and calibration; waiting for the player to
    /// resume.
    Reconnected,
}

impl WheelLink {
    /// A word for the front end.
    pub fn as_str(self) -> &'static str {
        match self {
            WheelLink::None => "none",
            WheelLink::Connected => "connected",
            WheelLink::Lost => "lost",
            WheelLink::Reconnected => "reconnected",
        }
    }
}

/// A software unplug: while it is on, every wrapped device fails as an
/// unplugged one does, and none opens.
#[derive(Clone, Debug, Default)]
pub struct Plug(Arc<AtomicBool>);

impl Plug {
    /// Pulls the cable (true) or puts it back (false).
    pub fn set_unplugged(&self, on: bool) {
        self.0.store(on, Ordering::SeqCst);
    }

    /// True while unplugged.
    pub fn unplugged(&self) -> bool {
        self.0.load(Ordering::SeqCst)
    }

    fn check(&self) -> Result<(), FfbError> {
        if self.unplugged() {
            Err(FfbError::Device("unplugged (simulated)".into()))
        } else {
            Ok(())
        }
    }

    /// Wraps a force-feedback device.
    pub fn ffb(&self, inner: Box<dyn FfbDevice>) -> Box<dyn FfbDevice> {
        Box::new(PluggedFfb {
            inner,
            plug: self.clone(),
        })
    }

    /// Wraps an input device.
    pub fn input(&self, inner: Box<dyn InputSource>) -> Box<dyn InputSource> {
        Box::new(PluggedInput {
            inner,
            plug: self.clone(),
        })
    }

    /// An opener whose devices are wrapped, and which opens nothing while
    /// unplugged.
    pub fn opener(&self, base: DeviceOpener) -> DeviceOpener {
        let (p1, p2, p3) = (self.clone(), self.clone(), self.clone());
        let (f, i, l) = (base.ffb, base.input, base.list);
        DeviceOpener {
            ffb: Arc::new(move |id, w| {
                p1.check()?;
                f(id, w).map(|d| p1.ffb(d))
            }),
            input: Arc::new(move |id| {
                p2.check()?;
                i(id).map(|d| p2.input(d))
            }),
            list: Arc::new(move || if p3.unplugged() { Vec::new() } else { l() }),
        }
    }
}

struct PluggedFfb {
    inner: Box<dyn FfbDevice>,
    plug: Plug,
}

impl FfbDevice for PluggedFfb {
    fn info(&self) -> &DeviceInfo {
        self.inner.info()
    }
    fn set_torque(&mut self, normalized: f32) -> Result<(), FfbError> {
        self.plug.check()?;
        self.inner.set_torque(normalized)
    }
    fn read_steering(&mut self) -> Result<Option<f32>, FfbError> {
        self.plug.check()?;
        self.inner.read_steering()
    }
    fn stop(&mut self) -> Result<(), FfbError> {
        // A real unplugged wheel cannot be told to stop either; the call
        // still reaches the device in case it is only half gone.
        let r = self.inner.stop();
        self.plug.check().and(r)
    }
}

struct PluggedInput {
    inner: Box<dyn InputSource>,
    plug: Plug,
}

impl InputSource for PluggedInput {
    fn info(&self) -> &DeviceInfo {
        self.inner.info()
    }
    fn read_state(&mut self) -> Result<RawInputState, FfbError> {
        self.plug.check()?;
        self.inner.read_state()
    }
    fn axes_present(&self) -> [bool; qts_ffb::INPUT_AXES] {
        self.inner.axes_present()
    }
    fn button_count(&self) -> usize {
        self.inner.button_count()
    }
}
