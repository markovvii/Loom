use super::{
    Camera, STALL, WAIT,
    layout::{Layout, Packing, Plane},
};
use linuxvideo::{
    Device,
    format::{PixFormat, PixelFormat},
};
use rustix::{
    event::{PollFd, PollFlags, Timespec, poll},
    fs::{OFlags, fcntl_getfl, fcntl_setfl},
};
use std::{
    io::{self, ErrorKind},
    time::Instant,
};

pub(super) fn run(camera: Camera) -> io::Result<()> {
    let device = Device::open(format!("/dev/video{}", camera.node))?;
    let capture = device.video_capture(PixFormat::new(640, 480, PixelFormat::YUYV))?;
    let format = capture.format();
    let packing = match &format.pixel_format().as_fourcc() {
        b"YUYV" => Packing::Yuyv,
        b"NV12" => Packing::Nv12,
        b"YU12" => Packing::I420,
        _ => return Err(ErrorKind::Unsupported.into()),
    };
    let layout = Layout {
        width: format.width() as usize,
        height: format.height() as usize,
        packing,
    };
    let pitch = format.bytes_per_line() as usize;
    let required = layout.required(pitch).ok_or(ErrorKind::InvalidData)?;
    if !(required..=4096 * 16384).contains(&(format.size_image() as usize)) {
        return Err(ErrorKind::InvalidData.into());
    }
    if !camera.active() {
        return Ok(());
    }
    let mut stream = capture.into_stream()?;
    fcntl_setfl(&stream, fcntl_getfl(&stream)? | OFlags::NONBLOCK)?;
    let timeout = Timespec::try_from(WAIT).map_err(|_| ErrorKind::InvalidInput)?;
    let mut seen = Instant::now();
    while camera.active() {
        if seen.elapsed() > STALL {
            return Err(ErrorKind::TimedOut.into());
        }
        let mut pending = [PollFd::new(&stream, PollFlags::IN)];
        match poll(&mut pending, Some(&timeout)) {
            Err(rustix::io::Errno::INTR) | Ok(0) => continue,
            Err(error) => return Err(error.into()),
            Ok(_) if !pending[0].revents().contains(PollFlags::IN) => return Err(ErrorKind::NotConnected.into()),
            Ok(_) => {}
        }
        let result = stream.dequeue(|buffer| {
            if !buffer.is_error()
                && camera.present(
                    layout,
                    &[Plane { bytes: &buffer, pitch }],
                    0,
                    layout.height <= 576,
                    false,
                )
            {
                seen = Instant::now();
            }
            Ok(())
        });
        if let Err(error) = result {
            if matches!(error.kind(), ErrorKind::Interrupted | ErrorKind::WouldBlock) {
                continue;
            }
            if error.raw_os_error() == Some(rustix::io::Errno::NODEV.raw_os_error()) {
                return Err(ErrorKind::NotConnected.into());
            }
            return Err(error);
        }
    }
    Ok(())
}
