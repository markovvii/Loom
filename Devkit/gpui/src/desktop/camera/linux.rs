use super::{ACCESS, Camera, FAILED, LoomCameraFrame, REMOVED, layout, v4l};
use safer_ffi::prelude::*;
use std::{cell::RefCell, time::Instant};

thread_local! {
    static PIXELS: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

#[ffi_export]
pub fn loom_camera_read(mut bytes: c_slice::Mut<'_, u8>) -> bool {
    let pixels = PIXELS.take();
    if pixels.is_empty() || pixels.len() != bytes.len() {
        return false;
    }
    bytes.copy_from_slice(&pixels);
    true
}

impl Camera {
    pub(super) fn present(
        self,
        layout: layout::Layout,
        pixels: &[layout::Plane<'_>],
        rotation: u32,
        bt601: bool,
        full: bool,
    ) -> bool {
        if !self.active() {
            return false;
        }
        let time = self.epoch.elapsed().as_nanos();
        let Ok(time) = i64::try_from(time) else { return false };
        let Some(planes) = layout.pack(pixels) else {
            return false;
        };
        let info = LoomCameraFrame {
            width: layout.width as u32,
            height: layout.height as u32,
            rotation,
            bt601,
            full,
            time,
        };
        PIXELS.replace(planes);
        (self.frame)(self.id, info);
        PIXELS.take();
        true
    }
}

#[ffi_export]
pub fn loom_camera_run(
    id: u32,
    node: u32,
    direct: bool,
    active: extern "C" fn(u32) -> bool,
    frame: extern "C" fn(u32, LoomCameraFrame),
) -> u32 {
    let camera = Camera {
        id,
        node,
        active,
        frame,
        epoch: Instant::now(),
    };
    if !camera.active() {
        return 0;
    }
    if direct {
        v4l::run(camera).map_or_else(
            |error| match error.kind() {
                std::io::ErrorKind::PermissionDenied => ACCESS,
                std::io::ErrorKind::NotFound | std::io::ErrorKind::NotConnected => REMOVED,
                _ => FAILED,
            },
            |()| 0,
        )
    } else {
        run_portal(camera)
    }
}

#[ffi_export]
pub fn loom_camera_pipewire() -> bool {
    cfg!(feature = "pipewire-camera")
}

#[cfg(feature = "pipewire-camera")]
fn run_portal(camera: Camera) -> u32 {
    let Some(remote) = super::super::portal::camera_remote() else {
        return ACCESS;
    };
    super::remote::stream(camera, remote).unwrap_or(FAILED)
}

#[cfg(not(feature = "pipewire-camera"))]
fn run_portal(_: Camera) -> u32 {
    FAILED
}
