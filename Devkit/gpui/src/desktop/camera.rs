use safer_ffi::prelude::*;
use std::time::{Duration, Instant};

#[cfg(target_os = "linux")]
mod layout;
#[cfg(target_os = "linux")]
mod linux;
#[cfg(all(target_os = "linux", feature = "pipewire-camera"))]
mod remote;
#[cfg(target_os = "linux")]
mod v4l;
#[cfg(target_os = "windows")]
mod windows;

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy)]
pub struct LoomCameraFrame {
    width: u32,
    height: u32,
    rotation: u32,
    bt601: bool,
    full: bool,
    time: i64,
}

#[derive(Clone, Copy)]
struct Camera {
    id: u32,
    #[cfg(target_os = "linux")]
    node: u32,
    active: extern "C" fn(u32) -> bool,
    frame: extern "C" fn(u32, LoomCameraFrame),
    #[cfg(target_os = "linux")]
    epoch: Instant,
}

const ACCESS: u32 = 1;
const REMOVED: u32 = 2;
const FAILED: u32 = 3;
const WAIT: Duration = Duration::from_millis(100);
const STALL: Duration = Duration::from_secs(5);

impl Camera {
    fn active(&self) -> bool {
        (self.active)(self.id)
    }
}
