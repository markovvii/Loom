use super::{
    Camera, FAILED, REMOVED, STALL, WAIT,
    layout::{Layout, Packing, Plane},
};
use pipewire as pw;
use pw::{
    buffer::Buffer,
    loop_::Timeout,
    node::Node,
    properties::properties,
    spa::{
        self,
        buffer::{
            ChunkFlags, Data,
            meta::{MetaVideoTransform, MetaVideoTransformValue},
        },
        param::{
            ParamType,
            format::{FormatProperties, MediaSubtype, MediaType},
            video::{VideoFormat, VideoInfoRaw},
        },
        pod::{Pod, serialize::PodSerializer},
        utils::{Direction, Rectangle, SpaTypes},
    },
    stream::{StreamBox, StreamFlags, StreamState},
    types::ObjectType,
};
use std::{
    cell::{Cell, RefCell},
    io::Cursor,
    os::fd::OwnedFd,
    rc::Rc,
    time::Instant,
};

fn parameters() -> Option<Vec<u8>> {
    let format = spa::pod::object!(
        SpaTypes::ObjectParamFormat,
        ParamType::EnumFormat,
        spa::pod::property!(FormatProperties::MediaType, Id, MediaType::Video),
        spa::pod::property!(FormatProperties::MediaSubtype, Id, MediaSubtype::Raw),
        spa::pod::property!(
            FormatProperties::VideoFormat,
            Choice,
            Enum,
            Id,
            VideoFormat::I420,
            VideoFormat::I420,
            VideoFormat::NV12,
            VideoFormat::YUY2
        ),
        spa::pod::property!(
            FormatProperties::VideoSize,
            Choice,
            Range,
            Rectangle,
            Rectangle {
                width: 640,
                height: 480
            },
            Rectangle { width: 2, height: 2 },
            Rectangle {
                width: 4096,
                height: 4096
            }
        ),
    );
    PodSerializer::serialize(Cursor::new(Vec::new()), &spa::pod::Value::Object(format))
        .ok()
        .map(|(writer, _)| writer.into_inner())
}

fn plane(data: &mut Data) -> Option<Plane<'_>> {
    if data.as_raw().chunk.is_null() {
        return None;
    }
    let chunk = data.chunk();
    if chunk.flags().contains(ChunkFlags::CORRUPTED) {
        return None;
    }
    let pitch = usize::try_from(chunk.stride()).ok()?;
    let (offset, size) = (chunk.offset() as usize, chunk.size() as usize);
    let memory = data.data()?;
    let start = offset.checked_rem(memory.len())?;
    let bytes = memory.get(start..start.checked_add(size)?)?;
    Some(Plane { bytes, pitch })
}

fn deliver(camera: Camera, buffer: &mut Buffer<'_>, format: VideoInfoRaw) -> bool {
    let packing = match format.format() {
        VideoFormat::I420 => Packing::I420,
        VideoFormat::NV12 => Packing::Nv12,
        VideoFormat::YUY2 => Packing::Yuyv,
        _ => return false,
    };
    let rotation = match buffer
        .find_meta::<MetaVideoTransform>()
        .map(MetaVideoTransform::transform)
    {
        None | Some(MetaVideoTransformValue::NONE) => 0,
        Some(MetaVideoTransformValue::ROTATED90) => 270,
        Some(MetaVideoTransformValue::ROTATED180) => 180,
        Some(MetaVideoTransformValue::ROTATED270) => 90,
        _ => return false,
    };
    let buffers = buffer.datas_mut();
    let mut storage = [Plane::default(); 3];
    let Some(pixels) = storage.get_mut(..buffers.len()) else {
        return false;
    };
    for (slot, source) in pixels.iter_mut().zip(buffers) {
        let Some(data) = plane(source) else { return false };
        *slot = data;
    }
    let layout = Layout {
        width: format.size().width as usize,
        height: format.size().height as usize,
        packing,
    };
    let bt601 = match format.color_matrix() {
        spa::sys::SPA_VIDEO_COLOR_MATRIX_BT601 => true,
        spa::sys::SPA_VIDEO_COLOR_MATRIX_BT709 => false,
        _ => layout.height <= 576,
    };
    camera.present(
        layout,
        pixels,
        rotation,
        bt601,
        format.color_range() == spa::sys::SPA_VIDEO_COLOR_RANGE_0_255,
    )
}

pub(super) fn stream(camera: Camera, fd: OwnedFd) -> Option<u32> {
    pw::init();
    let main = pw::main_loop::MainLoopRc::new(None).ok()?;
    let context = pw::context::ContextRc::new(&main, None).ok()?;
    let core = context.connect_fd_rc(fd, None).ok()?;
    let registry = core.get_registry_rc().ok()?;
    let node = Rc::new(Cell::new(None));
    let failure = Rc::new(Cell::new(None));
    let disconnected = failure.clone();
    let _core = core
        .add_listener_local()
        .error(move |_, _, _, _| disconnected.set(Some(FAILED)))
        .register();
    let devices = Rc::new(RefCell::new(Vec::new()));
    let weak = registry.downgrade();
    let connected = devices.clone();
    let selected = node.clone();
    let watching = node.clone();
    let removed = failure.clone();
    let _registry = registry
        .add_listener_local()
        .global(move |object| {
            if object.type_ != ObjectType::Node
                || object.props.and_then(|p| p.get("media.class")) != Some("Video/Source")
            {
                return;
            }
            let Some(registry) = weak.upgrade() else { return };
            let Ok(source) = registry.bind::<Node, _>(object) else {
                return;
            };
            let id = object.id;
            let found = selected.clone();
            let path = format!("/dev/video{}", camera.node);
            let listener = source
                .add_listener_local()
                .info(move |info| {
                    if info.props().and_then(|props| props.get("api.v4l2.path")) == Some(&path) {
                        found.set(Some(id));
                    }
                })
                .register();
            connected.borrow_mut().push((listener, source));
        })
        .global_remove(move |id| {
            if watching.get() == Some(id) {
                removed.set(Some(REMOVED))
            }
        })
        .register();
    let started = Instant::now();
    let target = loop {
        if !camera.active() {
            return Some(0);
        }
        if let Some(code) = failure.get() {
            return Some(code);
        }
        if let Some(id) = node.get() {
            break id;
        }
        if started.elapsed() >= STALL {
            return Some(REMOVED);
        }
        if main.loop_().iterate(Timeout::Finite(WAIT)) < 0 {
            return None;
        }
    };
    let stream = StreamBox::new(
        &core,
        "Camera",
        properties! {
            *pw::keys::MEDIA_TYPE => "Video",
            *pw::keys::MEDIA_CATEGORY => "Capture",
            *pw::keys::MEDIA_ROLE => "Camera",
        },
    )
    .ok()?;
    let broken = failure.clone();
    let seen = Rc::new(Cell::new(Instant::now()));
    let delivered = seen.clone();
    let _listener = stream
        .add_local_listener_with_user_data(None::<VideoInfoRaw>)
        .state_changed(move |_, _, _, state| {
            if matches!(state, StreamState::Error(_) | StreamState::Unconnected) {
                broken.set(Some(REMOVED));
            }
        })
        .param_changed(|_, format, id, parameter| {
            if id == ParamType::Format.as_raw() {
                *format = parameter.and_then(|value| {
                    let mut raw = VideoInfoRaw::default();
                    raw.parse(value).ok()?;
                    Some(raw)
                });
            }
        })
        .process(move |stream, format| {
            if let (Some(mut buffer), Some(info)) = (stream.dequeue_buffer(), *format) {
                if deliver(camera, &mut buffer, info) {
                    delivered.set(Instant::now())
                }
            }
        })
        .register()
        .ok()?;
    let bytes = parameters()?;
    let mut available = [Pod::from_bytes(&bytes)?];
    stream
        .connect(
            Direction::Input,
            Some(target),
            StreamFlags::AUTOCONNECT | StreamFlags::MAP_BUFFERS,
            &mut available,
        )
        .ok()?;
    while camera.active() {
        if let Some(code) = failure.get() {
            return Some(code);
        }
        if seen.get().elapsed() >= STALL || main.loop_().iterate(Timeout::Finite(WAIT)) < 0 {
            return None;
        }
    }
    Some(0)
}
