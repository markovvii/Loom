use super::{ACCESS, Camera, FAILED, LoomCameraFrame, REMOVED, STALL, WAIT};
use ::windows::{
    Foundation::{IPropertyValue, TypedEventHandler},
    Graphics::Imaging::BitmapPixelFormat,
    Media::{
        Capture::{
            Frames::{
                MediaFrameReader, MediaFrameReaderStartStatus, MediaFrameReference, MediaFrameSource,
                MediaFrameSourceKind,
            },
            MediaCapture, MediaCaptureFailedEventHandler, MediaCaptureInitializationSettings,
            MediaCaptureMemoryPreference, MediaCaptureSharingMode, MediaStreamType, StreamingCaptureMode,
        },
        MediaProperties::MediaEncodingSubtypes,
    },
    Storage::Streams::{Buffer, DataReader},
    Win32::{
        Foundation::{E_ACCESSDENIED, E_BOUNDS, E_FAIL},
        Media::MediaFoundation::{
            MF_E_NO_CAPTURE_DEVICES_AVAILABLE, MF_E_VIDEO_RECORDING_DEVICE_INVALIDATED, MF_MT_VIDEO_NOMINAL_RANGE,
            MF_MT_VIDEO_ROTATION, MF_MT_YUV_MATRIX, MFNominalRange_0_255, MFVideoTransferMatrix_BT601,
        },
    },
    core::{AgileReference, GUID, HRESULT, HSTRING, Interface, Result},
};
use safer_ffi::prelude::*;
use std::{
    cell::Cell,
    sync::{
        Arc,
        atomic::{AtomicI32, Ordering},
        mpsc::{self, RecvTimeoutError},
    },
};

thread_local! {
    static PIXELS: Cell<Option<Buffer>> = const { Cell::new(None) };
}

#[ffi_export]
pub fn loom_camera_read(mut bytes: c_slice::Mut<'_, u8>) -> bool {
    PIXELS.take().is_some_and(|buffer| {
        buffer.Length().is_ok_and(|size| size as usize == bytes.len())
            && DataReader::FromBuffer(&buffer)
                .and_then(|reader| reader.ReadBytes(&mut bytes))
                .is_ok()
    })
}

#[ffi_export]
pub fn loom_camera_start(
    id: u32,
    link: char_p::Ref<'_>,
    active: extern "C" fn(u32) -> bool,
    frame: extern "C" fn(u32, LoomCameraFrame),
    finish: extern "C" fn(u32, u32),
) {
    let camera = Camera { id, active, frame };
    if let Err(error) = camera.start(link.to_str(), finish) {
        finish(id, status(error.code()));
    }
}

fn status(error: HRESULT) -> u32 {
    match error {
        E_ACCESSDENIED => ACCESS,
        MF_E_VIDEO_RECORDING_DEVICE_INVALIDATED | MF_E_NO_CAPTURE_DEVICES_AVAILABLE => REMOVED,
        _ => FAILED,
    }
}

fn byte_count(width: u32, height: u32) -> Option<u32> {
    let edge = |n: u32| (2..=4096).contains(&n) && n.is_multiple_of(2);
    (edge(width) && edge(height)).then(|| width * height / 2 * 3)
}

fn color_source(capture: &MediaCapture) -> Result<MediaFrameSource> {
    let sources = capture.FrameSources()?.First()?;
    let mut record = None;
    while sources.HasCurrent()? {
        let source = sources.Current()?.Value()?;
        let info = source.Info()?;
        if info.SourceKind()? == MediaFrameSourceKind::Color {
            let format = source.CurrentFormat()?.VideoFormat()?;
            if byte_count(format.Width()?, format.Height()?).is_some() {
                match info.MediaStreamType()? {
                    MediaStreamType::VideoPreview => return Ok(source),
                    MediaStreamType::VideoRecord => record = Some(source),
                    _ => {}
                }
            }
        }
        sources.MoveNext()?;
    }
    record.ok_or_else(|| E_FAIL.into())
}

impl Camera {
    fn start(self, link: &str, finish: extern "C" fn(u32, u32)) -> Result<()> {
        if link.is_empty() || !self.active() {
            return Err(E_FAIL.into());
        }
        let settings = MediaCaptureInitializationSettings::new()?;
        settings.SetVideoDeviceId(&HSTRING::from(link))?;
        settings.SetStreamingCaptureMode(StreamingCaptureMode::Video)?;
        settings.SetSharingMode(MediaCaptureSharingMode::SharedReadOnly)?;
        settings.SetMemoryPreference(MediaCaptureMemoryPreference::Cpu)?;
        let capture = MediaCapture::new()?;
        let reference = AgileReference::new(&capture)?;
        let opening = capture.InitializeWithSettingsAsync(&settings)?;
        std::thread::Builder::new()
            .spawn(move || {
                let result = (|| -> Result<()> {
                    let _apartment = winsafe::CoInitializeEx(winsafe::co::COINIT::MULTITHREADED).map_err(|_| E_FAIL)?;
                    let capture = reference.resolve()?;
                    let result = opening.join().and_then(|()| self.stream(&capture));
                    let _ = capture.Close();
                    result
                })();
                finish(self.id, result.map_or_else(|error| status(error.code()), |()| 0));
            })
            .map_err(|_| E_FAIL)?;
        Ok(())
    }

    fn stream(&self, capture: &MediaCapture) -> Result<()> {
        if !self.active() {
            return Ok(());
        }
        let source = color_source(capture)?;
        let reader = capture
            .CreateFrameReaderWithSubtypeAsync(&source, &MediaEncodingSubtypes::Nv12()?)?
            .join()?;
        let result = self.read(capture, &reader);
        let _ = reader.Close();
        result
    }

    fn read(&self, capture: &MediaCapture, reader: &MediaFrameReader) -> Result<()> {
        let (wake, events) = mpsc::sync_channel(1);
        let failure = Arc::new(AtomicI32::new(0));
        let status = failure.clone();
        let notify = wake.clone();
        capture.Failed(&MediaCaptureFailedEventHandler::new(move |_, args| {
            let code = args
                .as_ref()
                .and_then(|event| event.Code().ok())
                .map_or(E_FAIL.0, u32::cast_signed);
            status.store(code, Ordering::Release);
            let _ = notify.try_send(());
            Ok(())
        }))?;
        reader.FrameArrived(&TypedEventHandler::new(move |_, _| {
            let _ = wake.try_send(());
            Ok(())
        }))?;
        if !self.active() {
            return Ok(());
        }
        match reader.StartAsync()?.join()? {
            MediaFrameReaderStartStatus::Success => {}
            MediaFrameReaderStartStatus::DeviceNotAvailable => {
                return Err(MF_E_VIDEO_RECORDING_DEVICE_INVALIDATED.into());
            }
            _ => return Err(E_FAIL.into()),
        }
        let mut delivered = super::Instant::now();
        while self.active() {
            if delivered.elapsed() >= STALL {
                return Err(E_FAIL.into());
            }
            match events.recv_timeout(WAIT) {
                Ok(()) => {}
                Err(RecvTimeoutError::Timeout) => continue,
                Err(RecvTimeoutError::Disconnected) => return Err(E_FAIL.into()),
            }
            let code = failure.load(Ordering::Acquire);
            if code != 0 {
                return Err(HRESULT(code).into());
            }
            let frame = match reader.TryAcquireLatestFrame() {
                Ok(frame) => frame,
                Err(error) if error.code().is_ok() => continue,
                Err(error) => return Err(error),
            };
            let result = self.deliver(&frame);
            let _ = frame.Close();
            result?;
            delivered = super::Instant::now();
        }
        reader.StopAsync()?.join()
    }

    fn deliver(&self, frame: &MediaFrameReference) -> Result<()> {
        let time = frame.SystemRelativeTime()?.Value()?.Duration;
        if time < 0 || time.checked_mul(100).is_none() || !self.active() {
            return Ok(());
        }
        let pixels = frame.VideoMediaFrame()?.SoftwareBitmap()?;
        let width = pixels.PixelWidth()?.cast_unsigned();
        let height = pixels.PixelHeight()?.cast_unsigned();
        let count = byte_count(width, height).ok_or(E_BOUNDS)?;
        if pixels.BitmapPixelFormat()? != BitmapPixelFormat::Nv12 {
            return Err(E_FAIL.into());
        }
        let properties = frame.Format()?.Properties()?;
        let attribute = |key: GUID| {
            properties
                .Lookup(key)
                .and_then(|v| v.cast::<IPropertyValue>())
                .and_then(|value| value.GetUInt32())
                .ok()
        };
        let rotation = attribute(MF_MT_VIDEO_ROTATION).unwrap_or(0);
        if !matches!(rotation, 0 | 90 | 180 | 270) {
            return Err(E_FAIL.into());
        }
        let bt601 = attribute(MF_MT_YUV_MATRIX).map_or(height <= 576, |matrix| {
            matrix == MFVideoTransferMatrix_BT601.0.cast_unsigned()
        });
        let full = attribute(MF_MT_VIDEO_NOMINAL_RANGE) == Some(MFNominalRange_0_255.0.cast_unsigned());
        let buffer = Buffer::Create(count)?;
        pixels.CopyToBuffer(&buffer)?;
        if buffer.Length()? != count {
            return Err(E_BOUNDS.into());
        }
        PIXELS.set(Some(buffer));
        (self.frame)(
            self.id,
            LoomCameraFrame {
                width,
                height,
                rotation,
                bt601,
                full,
                time,
            },
        );
        PIXELS.set(None);
        Ok(())
    }
}
