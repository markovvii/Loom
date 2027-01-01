use super::effects::Fields;
use super::View;
use super::motion::FRAME;
use super::scene::{Effect, Pen, Shell, Step};
use super::theme::Theme;
use super::timing;
use crate::layout::tree::Kind;
use crate::model::Value;
use crate::values::{Result, Values};
use loom_motion::{Curve, Preset, Timing};
use std::num::NonZeroU16;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

const SLOTS: usize = 8;
const LOOP: f64 = 3600.0;
const BUILTIN_FILLS: [&str; 4] = ["gradient", "aurora", "meshGradient", "blob"];
const BUILTIN_EFFECTS: [&str; 11] = [
    "grayscale",
    "tint",
    "shimmer",
    "noise",
    "wave",
    "ripple",
    "pixellate",
    "mosaic",
    "glow",
    "identity",
    "scatter",
];
const BUILTIN_ARGUMENT: f64 = 1e6;
const SHADER_SIDE_LIMIT: usize = 2048;
const MOSAIC_VALUE_LIMIT: usize = 65_536;
const MAX_SCATTER_BLOCKS: usize = 65_536;
const MAX_APP_SCATTER_BLOCKS: usize = 1_048_576;
const MAX_INSTANCES: usize = 512;
const MAX_APP_INSTANCES: usize = 16_384;
const INSTANCE_LIMIT: f64 = 1_000_000.0;
const INSTANCE_ARG_LIMIT: f64 = 16_777_216.0;
const TRAIL_MAX_COPIES: usize = 18;
const TRAIL_FALLOFF: f64 = 0.55;
const TRAIL_CUTOFF: f64 = 0.008;
const MAX_ATLAS_GLYPHS: usize = 256;
const MAX_TEXTURE_NAME: usize = 200;

pub type ShaderArguments = [[f32; 4]; SLOTS];

#[derive(Clone, Debug, PartialEq)]
pub struct ShaderInstance {
    pub key: Option<Arc<str>>,
    pub values: [f32; 11],
    pub cell: u16,
    pub glyph: Option<Arc<str>>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ShaderGlyphAtlas {
    pub glyphs: Arc<[Arc<str>]>,
    pub size: Option<f32>,
    pub weight: Option<Arc<str>>,
    pub style: Option<Arc<str>>,
    pub design: Option<Arc<str>>,
    pub features: Arc<[Arc<str>]>,
    pub digits: bool,
    pub outline: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TextureWrap {
    Clamp,
    Repeat,
    Mirror,
    Zero,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TextureFilter {
    Nearest,
    Linear,
    Trilinear,
}

#[derive(Clone, Debug, PartialEq)]
pub enum TextureSource {
    Numbers { width: u32, height: u32, values: Arc<[f32]> },
    Element(Arc<str>),
    Asset(Arc<str>),
}

#[derive(Clone, Debug, PartialEq)]
pub struct ShaderTexture {
    pub source: TextureSource,
    pub grid: Option<[NonZeroU16; 2]>,
    pub wrap: TextureWrap,
    pub filter: TextureFilter,
}

#[derive(Clone, Debug, PartialEq)]
enum ClockKey {
    Null,
    Bool(bool),
    Int(i64),
    Double(u64),
    Text(Arc<str>),
    List(Arc<[ClockKey]>),
    Record(std::collections::BTreeMap<Arc<str>, ClockKey>),
    Other,
}

impl ClockKey {
    fn read(values: Values<'_>, value: Value) -> Result<Self> {
        if matches!(value, Value::List(_) | Value::Record(_)) {
            let mut remaining = crate::values::STATE_BYTES;
            values.charge_state(value, &mut remaining, 0)?;
        }
        Self::copy(values, value)
    }

    fn copy(values: Values<'_>, value: Value) -> Result<Self> {
        Ok(match value {
            Value::Null => Self::Null,
            Value::Bool(v) => Self::Bool(v),
            Value::Int(v) => Self::Int(v),
            Value::Double(v) => Self::Double(v.to_bits()),
            Value::String(id) => Self::Text(values.string(id)?.into()),
            Value::List(range) => {
                let items = values.list(range)?;
                Self::List(items.iter().map(|&item| Self::copy(values, item)).collect::<Result<_>>()?)
            }
            Value::Record(id) => {
                let (names, fields) = values.record(id)?;
                let field = |(&name, &field)| Ok((values.string(name)?.into(), Self::copy(values, field)?));
                Self::Record(names.iter().zip(fields).map(field).collect::<Result<_>>()?)
            }
            Value::Spans(_) => Self::Other,
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct ClockAnchor {
    since: f64,
    from: f64,
    to: Option<f64>,
    curve: Option<Curve>,
}

impl ClockAnchor {
    fn read(fields: &Fields<'_>) -> Result<Option<Self>> {
        let Some(since) = fields.find("since")?.and_then(|v| fields.values.double(v)) else {
            return Ok(None);
        };
        if !since.is_finite() || since <= 0.0 {
            return Ok(None);
        }
        let from = fields
            .find("from")?
            .and_then(|v| fields.values.double(v))
            .filter(|v| v.is_finite())
            .unwrap_or(0.0);
        let to = fields
            .find("to")?
            .and_then(|v| fields.values.double(v))
            .filter(|v| v.is_finite());
        let duration = fields
            .find("duration")?
            .and_then(|v| fields.values.double(v))
            .filter(|v| v.is_finite())
            .unwrap_or(0.0);
        let (to, curve) = if let Some(to) = to
            && duration > 0.0
        {
            let shape = fields
                .find("curve")?
                .and_then(|v| timing::timing(fields.values, v))
                .unwrap_or(Timing::Preset(Preset::Linear));
            (Some(to), Some(timing::timed(shape, duration.min(LOOP), 0.0)))
        } else {
            (None, None)
        };
        Ok(Some(Self { since, from, to, curve }))
    }

    fn has_pending_transition(self, now: f64) -> bool {
        self.curve.is_some_and(|curve| now - self.since < curve.duration)
    }

    fn time(self, now: f64) -> f64 {
        let elapsed = (now - self.since).max(0.0);
        let (Some(to), Some(curve)) = (self.to, self.curve) else {
            return self.from + elapsed;
        };
        if elapsed >= curve.duration {
            to + (elapsed - curve.duration)
        } else {
            self.from + (to - self.from) * curve.progress(elapsed)
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
struct ClockSpec {
    speed: f64,
    boost: f64,
    boost_curve: Option<Curve>,
    key: ClockKey,
    name: Option<Arc<str>>,
    anchor: Option<ClockAnchor>,
}

impl ClockSpec {
    fn read(values: Values<'_>, value: Value) -> Result<Option<Self>> {
        let Value::Record(_) = value else {
            return Ok(None);
        };
        let fields = Fields { values, record: value };
        let speed = match fields.find("speed")? {
            Some(v) => match values.double(v) {
                Some(s) if s.is_finite() => s.clamp(-100.0, 100.0),
                _ => return Ok(None),
            },
            None => 1.0,
        };
        let boost = fields
            .find("boost")?
            .and_then(|v| values.double(v))
            .filter(|v| v.is_finite())
            .map_or(0.0, |v| v.clamp(-100.0, 100.0));
        let duration = fields
            .find("boostDuration")?
            .and_then(|v| values.double(v))
            .filter(|v| v.is_finite())
            .unwrap_or(0.0);
        let boost_curve = if duration > 0.0 {
            let shape = fields
                .find("boostCurve")?
                .and_then(|v| timing::timing(values, v))
                .unwrap_or(Timing::Preset(Preset::EaseInOut));
            Some(timing::timed(shape, duration.min(60.0), 0.0))
        } else {
            None
        };
        let key = ClockKey::read(values, fields.find("key")?.unwrap_or(Value::Null))?;
        let name = fields.find("name")?.and_then(|v| {
            if let Value::String(id) = v {
                values.string(id).ok().filter(|s| !s.is_empty()).map(Arc::from)
            } else {
                None
            }
        });
        let anchor = ClockAnchor::read(&fields)?;
        Ok(Some(Self { speed, boost, boost_curve, key, name, anchor }))
    }

    fn rate(&self, since_kick: Option<f64>) -> f64 {
        let Some(elapsed) = since_kick else {
            return self.speed;
        };
        let Some(curve) = self.boost_curve else {
            return self.speed;
        };
        if self.boost == 0.0 || elapsed >= curve.duration {
            return self.speed;
        }
        self.speed * (1.0 + self.boost * (1.0 - curve.progress(elapsed.max(0.0))))
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct ShaderPass {
    pub name: Option<Arc<str>>,
    pub arguments: ShaderArguments,
    pub scale: [f32; 2],
    pub pointer: Option<u8>,
    pub blur: Option<super::FillBlur>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Shader {
    pub(super) name: Arc<str>,
    pub(super) arguments: ShaderArguments,
    pub(super) animates_arguments: bool,
    pub(super) glides: bool,
    pub(super) lit_moves: bool,
    animated: bool,
    unresolved: bool,
    fills: bool,
    still: bool,
    trusted: bool,
    pub is_partial: bool,
    pub(super) passes: Vec<ShaderPass>,
    pub(super) blurs: Vec<super::FillBlur>,
    clock: Option<ClockSpec>,
    mosaic: Option<(Arc<[f32]>, u32)>,
    textures: [Option<ShaderTexture>; 2],
    pub(super) instances: Option<Arc<[ShaderInstance]>>,
    placed: Option<ShaderPlacement>,
    glyph_atlas: Option<ShaderGlyphAtlas>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ShaderPlacement {
    pub name: Arc<str>,
    pub count: usize,
}

#[derive(Clone, Debug, PartialEq)]
pub struct SceneShader {
    pub name: Arc<str>,
    pub arguments: ShaderArguments,
    pub seconds: f32,
    pub moving: bool,
    pub passes: Vec<ShaderPass>,
    pub blurs: Vec<super::FillBlur>,
    pub starts: Vec<f32>,
    pub columns: u32,
    pub textures: [Option<ShaderTexture>; 2],
    pub instances: Option<Arc<[ShaderInstance]>>,
    pub placed: Option<ShaderPlacement>,
    pub glyph_atlas: Option<ShaderGlyphAtlas>,
}

#[derive(Clone, Copy)]
pub(super) struct ShaderFrame {
    pub time: Option<f64>,
    pub media_offset: f64,
    pub reduces_motion: bool,
    pub turn: u32,
}

/// A placed picture may be used again without sampling the shader clock.
#[derive(Default)]
pub struct EffectFrames(AtomicU64);

impl EffectFrames {
    pub fn presented(&self) {
        self.0.fetch_add(1, Ordering::Relaxed);
    }

    pub(super) fn shown(&self) -> u64 {
        self.0.load(Ordering::Relaxed)
    }
}

#[derive(Default)]
pub(super) struct ShaderClock {
    last: Option<f64>,
    seconds: f64,
    spec: Option<ClockSpec>,
    phase: f64,
    last_frame: Option<u32>,
    kick_at: Option<f64>,
}

impl ShaderClock {
    fn advance(&mut self, spec: &ClockSpec, now: f64) -> f64 {
        if let Some(last) = self.last {
            let dt = (now - last).min(0.1);
            if dt > 0.0 {
                let since_kick = self.kick_at.map(|kick| now - dt / 2.0 - kick);
                self.phase += dt * spec.rate(since_kick);
            }
        }
        self.last = Some(self.last.map_or(now, |last| last.max(now)));
        self.phase
    }

    fn is_boosting(&self, spec: &ClockSpec, now: f64) -> bool {
        let (Some(kick), Some(curve)) = (self.kick_at, spec.boost_curve) else {
            return false;
        };
        spec.boost != 0.0 && now - kick < curve.duration
    }

    fn sample(
        &mut self,
        spec: Option<&ClockSpec>,
        frame: ShaderFrame,
        running: bool,
        start: f64,
        end: f64,
    ) -> (f64, bool, Option<f64>) {
        if !running {
            self.last = None;
            return (self.seconds, false, None);
        }
        let Some(now) = frame.time else {
            self.last = None;
            return (self.seconds, false, None);
        };
        let Some(spec) = spec else {
            if self.spec.is_some() {
                self.spec = None;
                self.last_frame = None;
                self.kick_at = None;
            }
            self.seconds += (now - self.last.unwrap_or(now)).max(0.0);
            self.last = Some(now);
            let moving = self.seconds < end;
            return (self.seconds, moving, moving.then_some(FRAME));
        };
        if let Some(anchor) = spec.anchor {
            self.last = None;
            self.spec = Some(spec.clone());
            let media = now + frame.media_offset;
            self.seconds = anchor.time(media);
            let wants = self.seconds < end || anchor.has_pending_transition(media);
            if !wants {
                return (self.seconds, false, None);
            }
            let wait = anchor.since - media;
            if wait > 0.0 {
                let wake = (wait <= 86_400.0).then_some(wait);
                return (self.seconds, false, wake);
            }
            return (self.seconds, true, Some(FRAME));
        }
        let reset = self.spec.as_ref().is_none_or(|old| old.name != spec.name || old.anchor.is_some());
        if reset {
            self.phase = 0.0;
            self.last = None;
            self.last_frame = None;
            self.kick_at = None;
            self.spec = Some(spec.clone());
        }
        if let Some(last_frame) = self.last_frame
            && frame.turn != last_frame
            && frame.turn != last_frame.wrapping_add(1)
        {
            self.last = None;
        }
        let current = self.spec.clone().unwrap_or_else(|| spec.clone());
        let _ = self.advance(&current, now);
        if self.spec.as_ref().is_some_and(|old| old.key != spec.key) {
            let _ = self.advance(&current, now);
            self.kick_at = Some(now);
        }
        self.spec = Some(spec.clone());
        self.last_frame = Some(frame.turn);
        if spec.speed == 0.0 {
            self.last = None;
        }
        self.seconds = self.phase;
        if spec.speed == 0.0 {
            return (self.seconds, false, None);
        }
        let moving = if spec.speed < 0.0 {
            self.seconds >= start
        } else {
            self.seconds < end
        } || self.is_boosting(spec, now);
        (self.seconds, moving, moving.then_some(FRAME))
    }
}

fn arguments(fields: &Fields<'_>, theme: &mut Theme, limit: f64) -> Result<ShaderArguments> {
    let mut packed = ShaderArguments::default();
    let number = |value: Value| {
        let value = fields.values.double(value).filter(|value| value.is_finite());
        value.map_or(0.0, |value| value.clamp(-limit, limit) as f32)
    };
    for (slot, &value) in packed.iter_mut().zip(fields.list("args")?.unwrap_or(&[])) {
        match value {
            Value::Bool(_) | Value::Int(_) | Value::Double(_) => slot[0] = number(value),
            Value::List(items) => {
                for (part, &item) in slot.iter_mut().zip(fields.values.list(items)?) {
                    *part = number(item);
                }
            }
            Value::String(_) => {
                let ink = fields.ink(value, theme)?;
                *slot = theme.color(ink, "clear").map(|part| part as f32);
            }
            _ => {}
        }
    }
    Ok(packed)
}

fn exact_usize(values: Values<'_>, value: Value) -> Option<usize> {
    let n = values.double(value)?;
    if !n.is_finite() || n < 0.0 || n.fract() != 0.0 || n > usize::MAX as f64 {
        return None;
    }
    Some(n as usize)
}

fn parse_texture(values: Values<'_>, item: Value) -> Result<Option<ShaderTexture>> {
    let Value::Record(_) = item else {
        return Ok(None);
    };
    let fields = Fields { values, record: item };
    let wrap = match fields.find("wrap")? {
        None | Some(Value::Null) => TextureWrap::Clamp,
        Some(Value::String(id)) => match values.string(id)? {
            "clamp" => TextureWrap::Clamp,
            "repeat" => TextureWrap::Repeat,
            "mirror" => TextureWrap::Mirror,
            "zero" => TextureWrap::Zero,
            _ => return Ok(None),
        },
        _ => return Ok(None),
    };
    let filter = match fields.find("filter")? {
        None | Some(Value::Null) => TextureFilter::Linear,
        Some(Value::String(id)) => match values.string(id)? {
            "linear" => TextureFilter::Linear,
            "nearest" => TextureFilter::Nearest,
            "trilinear" => TextureFilter::Trilinear,
            _ => return Ok(None),
        },
        _ => return Ok(None),
    };
    if fields.find("glyphs")?.is_some() {
        return Ok(None);
    }
    let grid = if let Some(value) = fields.find("grid")? {
        let Value::List(range) = value else { return Ok(None) };
        let &[columns, rows] = values.list(range)? else { return Ok(None) };
        let side = |n| NonZeroU16::new(exact_usize(values, n)?.try_into().ok()?).filter(|n| n.get() <= 256);
        let (Some(x), Some(y)) = (side(columns), side(rows)) else { return Ok(None) };
        Some([x, y])
    } else {
        None
    };
    let (element, asset) = (fields.find("element")?, fields.find("asset")?);
    if let Some(named) = element.or(asset) {
        let Value::String(id) = named else {
            return Ok(None);
        };
        let id = values.string(id)?;
        if fields.find("values")?.is_some() || fields.find("noise")?.is_some() {
            return Ok(None);
        }
        let is_named = !id.is_empty() && id.len() <= MAX_TEXTURE_NAME && (element.is_none() || asset.is_none());
        let source = if element.is_some() { TextureSource::Element } else { TextureSource::Asset };
        return Ok(is_named.then(|| ShaderTexture { source: source(id.into()), grid, wrap, filter }));
    }
    if filter == TextureFilter::Trilinear {
        return Ok(None);
    }
    if let Some(list) = fields.list("values")? {
        if fields.find("noise")?.is_some() || grid.is_some() {
            return Ok(None);
        }
        let (Some(width), Some(height)) = (
            fields.find("width")?.and_then(|v| exact_usize(values, v)),
            fields.find("height")?.and_then(|v| exact_usize(values, v)),
        ) else {
            return Ok(None);
        };
        if width == 0
            || height == 0
            || width > SHADER_SIDE_LIMIT
            || height > SHADER_SIDE_LIMIT
            || width.saturating_mul(height) > MOSAIC_VALUE_LIMIT
            || list.len() != width * height
        {
            return Ok(None);
        }
        let mut numbers = Vec::with_capacity(list.len());
        for &entry in list {
            let Some(number) = values.double(entry).filter(|v| v.is_finite()) else {
                return Ok(None);
            };
            let f = number as f32;
            if !f.is_finite() {
                return Ok(None);
            }
            numbers.push(f);
        }
        return Ok(Some(ShaderTexture {
            source: TextureSource::Numbers { width: width as u32, height: height as u32, values: numbers.into() },
            grid: None,
            wrap,
            filter: TextureFilter::Nearest,
        }));
    }
    if let Some(seed_value) = fields.find("noise")? {
        let Some(seed_n) = values.double(seed_value) else {
            return Ok(None);
        };
        if !seed_n.is_finite() || seed_n < 0.0 || seed_n.fract() != 0.0 || seed_n > f64::from(u32::MAX) {
            return Ok(None);
        }
        let (Some(width), Some(height)) = (
            fields.find("width")?.and_then(|v| exact_usize(values, v)),
            fields.find("height")?.and_then(|v| exact_usize(values, v)),
        ) else {
            return Ok(None);
        };
        if width == 0
            || height == 0
            || width > SHADER_SIDE_LIMIT
            || height > SHADER_SIDE_LIMIT
            || width.saturating_mul(height) > MAX_APP_SCATTER_BLOCKS
        {
            return Ok(None);
        }
        let mut rng = seed_n as u32;
        let count = width * height;
        let mut numbers = Vec::with_capacity(count);
        for _ in 0..count {
            rng = rng.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            numbers.push((rng >> 24) as f32 / 255.0);
        }
        return Ok(Some(ShaderTexture {
            source: TextureSource::Numbers { width: width as u32, height: height as u32, values: numbers.into() },
            grid,
            wrap,
            filter,
        }));
    }
    Ok(None)
}

fn parse_glyph_atlas(values: Values<'_>, item: Value) -> Result<Option<ShaderGlyphAtlas>> {
    let Value::Record(id) = item else {
        return Ok(None);
    };
    let (keys, vals) = values.record(id)?;
    for &key in keys {
        if !matches!(
            values.string(key)?,
            "glyphs"
                | "size"
                | "weight"
                | "design"
                | "features"
                | "font"
                | "digits"
                | "outline"
                | "wrap"
                | "filter"
        ) {
            return Ok(None);
        }
    }
    let fields = Fields { values, record: item };
    if let Some(wrap) = fields.find("wrap")? {
        let Value::String(id) = wrap else {
            return Ok(None);
        };
        if values.string(id)? != "clamp" {
            return Ok(None);
        }
    }
    if let Some(filter) = fields.find("filter")? {
        let Value::String(id) = filter else {
            return Ok(None);
        };
        if values.string(id)? != "linear" {
            return Ok(None);
        }
    }
    let Some(Value::String(text_id)) = fields.find("glyphs")? else {
        return Ok(None);
    };
    let text = values.string(text_id)?;
    if text.is_empty() || text.len() > 4096 {
        return Ok(None);
    }
    let mut glyphs: Vec<Arc<str>> = Vec::new();
    let mut buf = [0_u8; 4];
    for ch in text.chars() {
        let piece: &str = ch.encode_utf8(&mut buf);
        if !glyphs.iter().any(|seen| &**seen == piece) {
            if glyphs.len() >= MAX_ATLAS_GLYPHS {
                return Ok(None);
            }
            glyphs.push(Arc::from(piece));
        }
    }
    let size = match fields.find("size")? {
        None => None,
        Some(v) => match values.double(v) {
            Some(d) if d.is_finite() && (1.0..=200.0).contains(&d) => Some(d as f32),
            _ => return Ok(None),
        },
    };
    let weight = match fields.find("weight")? {
        None => None,
        Some(Value::String(id)) => Some(Arc::from(values.string(id)?)),
        _ => return Ok(None),
    };
    let style = match fields.find("font")? {
        None => None,
        Some(Value::String(id)) => Some(Arc::from(values.string(id)?)),
        _ => return Ok(None),
    };
    let design = match fields.find("design")? {
        Some(Value::String(id)) => match values.string(id)? {
            "mono" => Some(Arc::from("monospaced")),
            name @ ("default" | "rounded" | "serif" | "monospaced" | "app") => {
                Some(Arc::from(name))
            }
            _ => None,
        },
        _ => None,
    };
    let mut features: Vec<Arc<str>> = Vec::new();
    let valid_tag = |tag: &str| tag.len() == 4 && tag.bytes().all(|b| b.is_ascii_alphanumeric());
    if let Some(feat) = fields.find("features")? {
        match feat {
            Value::String(id) => {
                for tag in values.string(id)?.split(',').map(str::trim) {
                    if valid_tag(tag)
                        && features.len() < 64
                        && !features.iter().any(|seen| &**seen == tag)
                    {
                        features.push(Arc::from(tag));
                    }
                }
            }
            Value::List(range) => {
                for &entry in values.list(range)? {
                    if let Value::String(id) = entry {
                        let tag = values.string(id)?;
                        if valid_tag(tag)
                            && features.len() < 64
                            && !features.iter().any(|seen| &**seen == tag)
                        {
                            features.push(Arc::from(tag));
                        }
                    }
                }
            }
            _ => {}
        }
    }
    let digits = fields.input("digits")?.truthy();
    let outline = fields.input("outline")?.truthy();
    let _ = vals;
    Ok(Some(ShaderGlyphAtlas {
        glyphs: Arc::from(glyphs),
        size,
        weight,
        style,
        design,
        features: Arc::from(features),
        digits,
        outline,
    }))
}

fn read_instance(values: Values<'_>, item: Value) -> Result<Option<ShaderInstance>> {
    let Value::Record(_) = item else {
        return Ok(None);
    };
    let fields = Fields { values, record: item };
    let mut out = [0.0_f32, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0];
    const NUMERIC: [&str; 7] = ["x", "y", "width", "height", "scale", "rotation", "opacity"];
    for (i, &name) in NUMERIC.iter().enumerate() {
        let Some(field) = fields.find(name)? else {
            continue;
        };
        let Some(d) = values.double(field).filter(|d| d.is_finite()) else {
            return Ok(None);
        };
        out[i] = d.clamp(-INSTANCE_LIMIT, INSTANCE_LIMIT) as f32;
    }
    out[6] = out[6].clamp(0.0, 1.0);
    if let Some(args) = fields.find("args")? {
        let Value::List(range) = args else {
            return Ok(None);
        };
        let list = values.list(range)?;
        if list.len() > 4 {
            return Ok(None);
        }
        for (j, &entry) in list.iter().enumerate() {
            let Some(d) = values.double(entry).filter(|d| d.is_finite()) else {
                return Ok(None);
            };
            out[7 + j] = d.clamp(-INSTANCE_ARG_LIMIT, INSTANCE_ARG_LIMIT) as f32;
        }
    }
    let cell = match fields.find("cell")? {
        None => 0,
        Some(v) => match values.double(v) {
            Some(d) if d.is_finite() => d.clamp(0.0, 65535.0) as u16,
            _ => return Ok(None),
        },
    };
    let glyph = match fields.find("glyph")? {
        None => None,
        Some(Value::String(id)) => {
            let text = values.string(id)?;
            if text.len() > 32 {
                return Ok(None);
            }
            Some(Arc::from(text))
        }
        _ => return Ok(None),
    };
    let key = match fields.find("key")? {
        None | Some(Value::Null) => None,
        Some(value) => Some(Arc::from(values.text(value)?)),
    };
    Ok(Some(ShaderInstance {
        key,
        values: out,
        cell,
        glyph,
    }))
}

fn append_trail(
    values: Values<'_>,
    record: Value,
    trail_value: Value,
    out: &mut Vec<ShaderInstance>,
) -> Result<bool> {
    let Value::Record(_) = trail_value else {
        return Ok(false);
    };
    let trail = Fields {
        values,
        record: trail_value,
    };
    let number = |field: Option<Value>| -> Option<Option<f64>> {
        let Some(field) = field else {
            return Some(None);
        };
        if field == Value::Null {
            return Some(None);
        }
        let d = values.double(field)?;
        if !d.is_finite() {
            return None;
        }
        Some(Some(d.clamp(-INSTANCE_LIMIT, INSTANCE_LIMIT)))
    };
    let pair = |field: Option<Value>| -> Result<Option<(Option<f64>, Option<f64>)>> {
        let Some(field) = field else {
            return Ok(Some((None, None)));
        };
        if field == Value::Null {
            return Ok(Some((None, None)));
        }
        let Value::List(range) = field else {
            return Ok(None);
        };
        let list = values.list(range)?;
        if list.len() > 2 {
            return Ok(None);
        }
        let Some(first) = number(list.first().copied()) else {
            return Ok(None);
        };
        let Some(second) = number(list.get(1).copied()) else {
            return Ok(None);
        };
        Ok(Some((first, second)))
    };
    let (
        Some(moved),
        Some(spreads),
        Some(grow),
        Some(soft),
        Some(limit),
        Some(frame),
        Some(width),
    ) = (
        pair(trail.find("move")?)?,
        pair(trail.find("spread")?)?,
        number(trail.find("grow")?),
        number(trail.find("soft")?),
        number(trail.find("limit")?),
        number(trail.find("frame")?),
        number(trail.find("width")?),
    )
    else {
        return Ok(false);
    };
    let Some(base) = read_instance(values, record)? else {
        return Ok(false);
    };
    let fields = Fields { values, record };
    let Some(args) = fields.list("args")? else {
        return Ok(false);
    };
    if args.len() < 3 {
        return Ok(false);
    }
    let (Some(x), Some(y), Some(scale)) = (
        values.double(args[0]),
        values.double(args[1]),
        values.double(args[2]),
    ) else {
        return Ok(false);
    };
    let centre_x = fields.find("x")?.and_then(|v| values.double(v)).unwrap_or(0.0);
    let centre_y = fields.find("y")?.and_then(|v| values.double(v)).unwrap_or(0.0);
    let opacity = fields
        .find("opacity")?
        .and_then(|v| values.double(v))
        .unwrap_or(1.0)
        .clamp(0.0, 1.0);
    let move_x = moved.0.unwrap_or(0.0);
    let move_y = moved.1.unwrap_or(0.0);
    let spread = spreads.0.unwrap_or(0.0);
    let spread_change = spreads.1.unwrap_or(0.0);
    let grow = grow.unwrap_or(0.0);
    let soft = soft.unwrap_or(0.0);
    let limit = limit.map_or(f64::INFINITY, |v| v.max(0.0));
    let frame = frame.map_or(1.0 / 120.0, |v| v.max(0.0));
    let width = width.unwrap_or(1.0);
    let vertical = move_y.abs().min(limit);
    let travel = vertical.max(move_x.abs());
    let haze = spread.max(spread - spread_change);
    let moving = travel > 0.01;
    let span = travel.max(haze).max(if moving { soft } else { 0.0 });
    let density = ((1.0 / 90.0) / frame.max(1.0 / 120.0)).min(1.0);
    let copies = if span.is_finite() {
        (2 + span.floor().clamp(0.0, TRAIL_MAX_COPIES as f64) as usize).min(TRAIL_MAX_COPIES)
    } else {
        TRAIL_MAX_COPIES
    };
    let count = if span > 1.0 {
        ((copies as f64 * density).floor() as usize).max(3)
    } else {
        1
    };
    let mut weights = [0.0_f64; TRAIL_MAX_COPIES];
    let mut total = 0.0;
    for (i, w) in weights.iter_mut().take(count).enumerate() {
        let k = if count > 1 {
            i as f64 / (count - 1) as f64 * 2.0 - 1.0
        } else {
            0.0
        };
        *w = 1.0 - TRAIL_FALLOFF * k * k;
        total += *w;
    }
    let stretch = if moving {
        (span.min(limit) / travel).max(1.0)
    } else {
        1.0
    };
    let zoom = if moving { 0.0 } else { span / width.max(1.0) };
    for (i, &w) in weights.iter().take(count).enumerate() {
        let alpha = opacity * w / total;
        if alpha <= TRAIL_CUTOFF {
            continue;
        }
        let f = if count > 1 {
            i as f64 / (count - 1) as f64
        } else {
            1.0
        };
        let copy_x = x + move_x * (f - 1.0) * stretch + (f - 0.5) * (spread + (f - 1.0) * spread_change);
        let copy_y = y + move_y * (f - 1.0) * stretch;
        let copy_scale = scale + (f - 1.0) * grow + (f - 0.5) * zoom;
        let mut vals = base.values;
        vals[0] = (centre_x + (copy_x - x)).clamp(-INSTANCE_LIMIT, INSTANCE_LIMIT) as f32;
        vals[1] = (centre_y + (copy_y - y)).clamp(-INSTANCE_LIMIT, INSTANCE_LIMIT) as f32;
        vals[6] = alpha as f32;
        vals[7] = copy_x.clamp(-INSTANCE_ARG_LIMIT, INSTANCE_ARG_LIMIT) as f32;
        vals[8] = copy_y.clamp(-INSTANCE_ARG_LIMIT, INSTANCE_ARG_LIMIT) as f32;
        vals[9] = copy_scale.clamp(-INSTANCE_ARG_LIMIT, INSTANCE_ARG_LIMIT) as f32;
        out.push(ShaderInstance {
            key: None,
            values: vals,
            cell: base.cell,
            glyph: base.glyph.clone(),
        });
    }
    Ok(true)
}

fn read_instances(
    values: Values<'_>,
    value: Value,
    limit: usize,
) -> Result<Option<Arc<[ShaderInstance]>>> {
    let Value::List(range) = value else {
        return Ok(None);
    };
    let items = values.list(range)?;
    if items.len() > limit {
        return Ok(None);
    }
    let mut out = Vec::with_capacity(items.len());
    for &item in items {
        if let Value::Record(_) = item {
            let fields = Fields { values, record: item };
            if let Some(trail) = fields.find("trail")?
                && trail != Value::Null
            {
                if !append_trail(values, item, trail, &mut out)? {
                    return Ok(None);
                }
            } else {
                let Some(instance) = read_instance(values, item)? else {
                    return Ok(None);
                };
                out.push(instance);
            }
        } else {
            return Ok(None);
        }
        if out.len() > limit {
            return Ok(None);
        }
    }
    Ok(Some(Arc::from(out)))
}

pub fn read_textures(
    values: Values<'_>,
    value: Value,
    trusted: bool,
) -> Result<([Option<ShaderTexture>; 2], Option<ShaderGlyphAtlas>, bool)> {
    let Value::List(range) = value else {
        return Ok(([None, None], None, true));
    };
    let items = values.list(range)?;
    if items.len() > 2 {
        return Ok(([None, None], None, true));
    }
    let mut out = [None, None];
    let mut atlas = None;
    let mut partial = false;
    for (index, &item) in items.iter().enumerate() {
        if index == 0
            && let Value::Record(_) = item
            && (Fields { values, record: item }).find("glyphs")?.is_some()
        {
            if trusted
                && let Some(parsed) = parse_glyph_atlas(values, item)?
            {
                atlas = Some(parsed);
            } else {
                partial = true;
            }
            continue;
        }
        match parse_texture(values, item)? {
            Some(ShaderTexture { source: TextureSource::Element(_) | TextureSource::Asset(_), .. }) if !trusted => {}
            Some(texture) => out[index] = Some(texture),
            None => partial = true,
        }
    }
    Ok((out, atlas, partial))
}

fn mosaic_values(values: Values<'_>, value: Value, trusted: bool) -> Result<Option<(Arc<[f32]>, u32)>> {
    if !trusted {
        return Ok(None);
    }
    let Value::List(range) = value else {
        return Ok(None);
    };
    let items = values.list(range)?;
    if items.is_empty() || items.len() > 2 {
        return Ok(None);
    }
    if (Fields { values, record: items[0] }).find("values")?.is_none() {
        return Ok(None);
    }
    let Some(ShaderTexture { source: TextureSource::Numbers { width, values, .. }, .. }) = parse_texture(values, items[0])? else {
        return Ok(None);
    };
    Ok(Some((values, width)))
}

fn scatter_grid(
    width: f64,
    height: f64,
    requested: f64,
    requested_limit: f32,
    trusted: bool,
) -> Option<[f32; 4]> {
    let limit = scatter_limit(requested_limit, trusted);
    let (columns, rows, block) = scatter_dimensions(width, height, requested, limit)?;
    Some([columns as f32, rows as f32, block as f32, 0.0])
}

fn scatter_limit(requested_limit: f32, trusted: bool) -> usize {
    let most = if trusted { MAX_APP_SCATTER_BLOCKS } else { MAX_SCATTER_BLOCKS };
    if requested_limit >= 1.0 && requested_limit.is_finite() {
        requested_limit.min(most as f32) as usize
    } else {
        most
    }
}

fn scatter_dimensions(
    width: f64,
    height: f64,
    requested: f64,
    limit: usize,
) -> Option<(usize, usize, f64)> {
    if !width.is_finite()
        || !height.is_finite()
        || width <= 0.0
        || height <= 0.0
        || width > 65_536.0
        || height > 65_536.0
    {
        return None;
    }
    if limit == 0 {
        return None;
    }
    let base = if requested.is_finite() && requested >= 1.0 {
        requested.min(4096.0)
    } else {
        2.0
    };
    let dimensions = |step: f64| -> (usize, usize) {
        let side = base + step;
        (
            ((width / side).ceil() as usize).max(1),
            ((height / side).ceil() as usize).max(1),
        )
    };
    let mut step = 0.0;
    let (c0, r0) = dimensions(0.0);
    if c0.saturating_mul(r0) > limit {
        let mut low = 0.0;
        let mut high = width.max(height).ceil();
        while low < high {
            let middle = ((low + high) / 2.0).floor();
            let (x, y) = dimensions(middle);
            if x.saturating_mul(y) > limit {
                low = middle + 1.0;
            } else {
                high = middle;
            }
        }
        step = low;
    }
    let (columns, rows) = dimensions(step);
    Some((columns, rows, base + step))
}

pub fn effect_reach(name: &str, arguments: &ShaderArguments, blurs: &[super::FillBlur], [width, height]: [f64; 2]) -> f64 {
    let number = |slot: usize, fallback: f64| {
        let value = f64::from(arguments[slot][0].abs());
        if value > 0. { value } else { fallback }
    };
    let whole = width.max(height);
    let own = match name {
        "grayscale" | "tint" | "shimmer" | "noise" | "identity" | "scatter" => 0.,
        "wave" => number(0, 4.),
        "ripple" => number(1, 12.),
        "pixellate" => number(0, 6.),
        "glow" => 24.,
        _ => whole,
    };
    let spread = if blurs.iter().any(|blur| blur.flags & 4 != 0) {
        whole
    } else {
        blurs.iter().map(|blur| 3. * f64::from(blur.radius[0].max(blur.radius[1]))).sum()
    };
    own + spread
}

fn effect_moves(name: &str) -> bool {
    matches!(name, "shimmer" | "noise" | "wave" | "ripple" | "mosaic" | "scatter")
        || !BUILTIN_EFFECTS.contains(&name)
}

fn read_fill_passes(
    fields: &Fields<'_>,
    theme: &mut Theme,
    limit: f64,
    trusted: bool,
) -> Result<(Vec<ShaderPass>, Vec<super::FillBlur>, bool)> {
    let Some(raw) = fields.find("passes")? else {
        return Ok((Vec::new(), Vec::new(), false));
    };
    if raw == Value::Null {
        return Ok((Vec::new(), Vec::new(), false));
    }
    let Some(items) = fields.list("passes")? else {
        return Ok((Vec::new(), Vec::new(), true));
    };
    if items.len() > 8 {
        return Ok((Vec::new(), Vec::new(), true));
    }
    let mut parsed = Vec::with_capacity(items.len());
    for &item in items {
        let nested = Fields {
            values: fields.values,
            record: item,
        };
        if let Some(Value::String(id)) = nested.find("shader")? {
            let shader_name = fields.values.string(id)?;
            if !trusted
                || shader_name.is_empty()
                || shader_name.len() > 200
                || nested.find("blur")?.is_some()
                || nested.find("edge")?.is_some()
                || nested.find("within")?.is_some()
                || nested.find("linear")?.is_some()
            {
                return Ok((Vec::new(), Vec::new(), true));
            }
            let scale = match nested.find("scale")? {
                None | Some(Value::Null) => [1.0_f32; 2],
                Some(v) => {
                    let Some(axes) = super::fill_blur::axes(fields.values, v) else {
                        return Ok((Vec::new(), Vec::new(), true));
                    };
                    axes.map(|s| s.clamp(0.125, 1.0) as f32)
                }
            };
            let pointer = match nested.find("pointer")? {
                None | Some(Value::Null) => None,
                Some(v) => match fields.values.integer(v) {
                    Some(slot) if (0..8).contains(&slot) => Some(slot as u8),
                    _ => return Ok((Vec::new(), Vec::new(), true)),
                },
            };
            let args = arguments(&nested, theme, limit)?;
            parsed.push(ShaderPass {
                name: Some(Arc::from(shader_name)),
                arguments: args,
                scale,
                pointer,
                blur: None,
            });
        } else if let Some(blur) = super::fill_blur::pass(fields.values, item) {
            parsed.push(ShaderPass {
                name: None,
                arguments: Default::default(),
                scale: blur.scale,
                pointer: None,
                blur: Some(blur),
            });
        } else {
            return Ok((Vec::new(), Vec::new(), true));
        }
    }
    let own = parsed
        .iter()
        .rposition(|p| p.name.is_some())
        .map_or(0, |i| i + 1);
    let blurs = parsed[own..].iter().filter_map(|p| p.blur).collect();
    parsed.truncate(own);
    let partial = parsed.iter().any(|p| p.blur.is_some());
    Ok((parsed, blurs, partial))
}

impl Shader {
    pub(super) fn read(
        fields: &Fields<'_>,
        value: Value,
        kind: Kind,
        theme: &mut Theme,
        limits: &timing::MotionLimits,
    ) -> Result<Option<Self>> {
        let name = match value {
            Value::String(name) => Some(name),
            _ => fields
                .find("value")?
                .and_then(|value| if let Value::String(name) = value { Some(name) } else { None }),
        };
        let name = name.map_or(Ok(""), |name| fields.values.string(name))?;
        let bare = matches!(
            kind,
            Kind::Scroll
                | Kind::HScroll
                | Kind::TextField
                | Kind::SearchField
                | Kind::TokenField
                | Kind::Media
        );
        let truthy = |name| -> Result<bool> { Ok(fields.input(name)?.truthy()) };
        let fills = truthy("fill")?;
        if matches!(name, "" | "none") || (fills && kind != Kind::Rect) || (!fills && bare) {
            return Ok(None);
        }
        let given = |name| -> Result<bool> { Ok(fields.find(name)?.is_some_and(|v| v != Value::Null)) };
        let trusted = limits.app;
        let limit = limits.argument;
        let has_instances = given("instances")?;
        if !fills && has_instances {
            return Ok(None);
        }
        let is_builtin_instanced = fills && matches!(name, "atlas" | "quad");
        if is_builtin_instanced && !has_instances {
            return Ok(None);
        }
        let max_items = if trusted { MAX_APP_INSTANCES } else { MAX_INSTANCES };
        let placed = if has_instances
            && let Some(Value::String(id)) = fields.find("place")?
            && let name = fields.values.string(id)?
            && !name.is_empty()
        {
            let count = fields.input("instances")?.double().filter(|count| count.is_finite()).unwrap_or(0.);
            Some(ShaderPlacement {
                name: name.into(),
                count: count.clamp(0., max_items as f64) as usize,
            })
        } else {
            None
        };
        let (passes, blurs, partial_passes) = if placed.is_some() {
            (Vec::new(), Vec::new(), false)
        } else if fills {
            read_fill_passes(fields, theme, limit, trusted)?
        } else {
            let Some(passes) = super::fill_blur::effect_passes(fields)? else {
                return Ok(None);
            };
            if name == "identity" && passes.is_empty() {
                return Ok(None);
            }
            (Vec::new(), passes, false)
        };
        if is_builtin_instanced && (partial_passes || !passes.is_empty() || !blurs.is_empty()) {
            return Ok(None);
        }
        let clock = match fields.find("clock")? {
            Some(v) if v != Value::Null => ClockSpec::read(fields.values, v)?,
            _ => None,
        };
        let mosaic = if !fills && name == "mosaic" {
            match fields.find("textures")? {
                Some(v) if v != Value::Null => mosaic_values(fields.values, v, trusted)?,
                _ => None,
            }
        } else {
            None
        };
        let raw_textures = if placed.is_none() && (fills || name != "mosaic") {
            fields.find("textures")?.filter(|&v| v != Value::Null)
        } else {
            None
        };
        let (textures, glyph_atlas, partial_textures) = if let Some(v) = raw_textures {
            read_textures(fields.values, v, trusted)?
        } else {
            ([None, None], None, false)
        };
        if is_builtin_instanced {
            if let Some(raw) = raw_textures {
                let Value::List(range) = raw else {
                    return Ok(None);
                };
                let items = fields.values.list(range)?;
                if !trusted || items.len() > 1 || partial_textures {
                    return Ok(None);
                }
                if name == "quad" && !items.is_empty() {
                    return Ok(None);
                }
            }
            if name == "atlas" {
                let valid_asset = matches!(
                    textures[0],
                    Some(ShaderTexture {
                        source: TextureSource::Asset(_),
                        wrap: TextureWrap::Clamp,
                        filter: TextureFilter::Nearest | TextureFilter::Linear,
                        ..
                    })
                );
                if glyph_atlas.is_none() && !valid_asset {
                    return Ok(None);
                }
            }
        }
        let instances = if fills && has_instances && placed.is_none() {
            let raw = fields.find("instances")?.unwrap_or(Value::Null);
            read_instances(fields.values, raw, max_items)?
        } else {
            None
        };
        if is_builtin_instanced && instances.is_none() {
            return Ok(None);
        }
        let mut is_partial = false;
        if fills && placed.is_none() {
            is_partial |= (has_instances && instances.is_none())
                || partial_passes
                || (!passes.is_empty() && BUILTIN_FILLS.contains(&name))
                || partial_textures;
        } else if !fills && name != "mosaic" {
            is_partial |= partial_textures || glyph_atlas.is_some();
        }
        let clamped_limit = if (fills && (BUILTIN_FILLS.contains(&name) || is_builtin_instanced))
            || (!fills && BUILTIN_EFFECTS.contains(&name))
        {
            limit.min(BUILTIN_ARGUMENT)
        } else {
            limit
        };
        Ok(Some(Self {
            name: name.into(),
            arguments: arguments(fields, theme, clamped_limit)?,
            animates_arguments: truthy("animatesArgs")?,
            glides: false,
            lit_moves: false,
            unresolved: false,
            animated: truthy("animated")? && !(fills && name == "gradient"),
            fills,
            still: truthy("still")?,
            trusted,
            passes,
            blurs,
            clock,
            mosaic,
            textures,
            instances,
            placed,
            glyph_atlas,
            is_partial,
        }))
    }

    pub(super) fn resolve_animation(&mut self, session: &crate::session::Session<'_>) -> Result<()> {
        if !self.animated || !self.fills || self.replaces_fill() || matches!(&*self.name, "atlas" | "quad") {
            return Ok(());
        }
        let values = session.values();
        let mut fields = Fields { values, record: session.document().meta.unwrap_or(Value::Null) };
        fields.record = fields.find("shaders")?.unwrap_or(Value::Null);
        fields.record = fields.find(&self.name)?.unwrap_or(Value::Null);
        let kind = if self.instances.is_some() || self.placed.is_some() { "instance" } else { "fill" };
        self.unresolved = fields.input("kind")?.text() != Some(kind);
        Ok(())
    }

    pub(super) fn can_glide(&self) -> bool {
        self.animates_arguments || !self.passes.is_empty() || !self.blurs.is_empty() || self.instances.is_some()
    }

    pub(super) fn needs_argument(&self, slot: usize, value: [f32; 4]) -> bool {
        self.arguments.get(slot).copied().unwrap_or_default() != value
            || self.passes.iter().any(|pass| {
                pass.pointer.is_some_and(|p| usize::from(p) == slot)
                    && pass.arguments.get(slot).copied().unwrap_or_default() != value
            })
    }

    pub(super) fn set_argument(&mut self, slot: usize, value: [f32; 4]) {
        if let Some(argument) = self.arguments.get_mut(slot) {
            *argument = value;
        }
        for pass in &mut self.passes {
            if pass.pointer.is_some_and(|p| usize::from(p) == slot)
                && let Some(argument) = pass.arguments.get_mut(slot)
            {
                *argument = value;
            }
        }
    }

    pub(super) fn reach(&self, size: [f64; 2]) -> f64 {
        if self.fills { 0. } else { effect_reach(&self.name, &self.arguments, &self.blurs, size) }
    }

    pub(super) fn replaces_fill(&self) -> bool {
        self.fills && BUILTIN_FILLS.contains(&&*self.name)
    }

    pub(super) fn is_effect(&self) -> bool { !self.fills }

    pub(super) fn fill(&self, view: View, shell: Shell, frame: ShaderFrame, pen: &mut Pen<'_>) {
        if !self.fills {
            return;
        }
        let running = self.animated && !frame.reduces_motion && frame.time.is_some();
        let clock_name = self.clock.as_ref().and_then(|c| c.name.as_ref());
        let (elapsed, moving, wake) = pen
            .shader_clock(view, clock_name, false)
            .sample(self.clock.as_ref(), frame, running, f64::NEG_INFINITY, f64::INFINITY);
        if self.unresolved {
            pen.into.passive_shader_clock |= running;
        } else if moving {
            pen.endless(FRAME);
        } else if let Some(wait) = wake {
            pen.again(wait);
        }
        let seconds = if self.still && !self.animated && !self.glides {
            0.0
        } else {
            (elapsed % LOOP) as f32
        };
        let shader = pen.shader(SceneShader {
            name: self.name.clone(),
            arguments: self.arguments,
            seconds,
            moving: (moving && !self.unresolved) || self.glides || self.lit_moves,
            passes: self.passes.clone(),
            blurs: self.blurs.clone(),
            starts: Vec::new(),
            columns: 0,
            textures: self.textures.clone(),
            instances: self.instances.clone(),
            placed: self.placed.clone(),
            glyph_atlas: self.glyph_atlas.clone(),
        });
        pen.put(Step::Shader { shell, shader });
    }

    pub(super) fn open(&self, view: View, shell: Shell, frame: ShaderFrame, pen: &mut Pen<'_>) {
        if self.fills {
            return;
        }
        let name = &*self.name;
        let moves = effect_moves(name);
        if name == "mosaic" && moves && self.animated && frame.reduces_motion {
            return;
        }
        if name == "grayscale" && self.blurs.is_empty() && !self.glides && self.arguments[0][0] <= 0.0 {
            return;
        }
        let (starts, columns) = match name {
            "mosaic" => self
                .mosaic
                .as_ref()
                .map(|(starts, columns)| (starts.to_vec(), *columns))
                .unwrap_or_default(),
            "scatter" => scatter_grid(
                shell.frame.width,
                shell.frame.height,
                f64::from(self.arguments[0][0]),
                self.arguments[0][2],
                self.trusted,
            )
            .map(|slot| (slot.to_vec(), 0))
            .unwrap_or_default(),
            _ => (Vec::new(), 0),
        };
        let (start, end) = match name {
            "mosaic" => {
                let first = starts.iter().copied().reduce(f32::min).map_or(0.0, f64::from);
                let last = starts.iter().copied().reduce(f32::max).map_or(0.0, f64::from);
                let step = f64::from(self.arguments[1][0]);
                (first, last + 2.0 * if step == 0.0 { 0.08 } else { step })
            }
            "scatter" => {
                let a = self.arguments;
                let life = f64::from(a[5][1].max(if a[5][0] > 0.0 { a[5][0] } else { 0.5 }));
                let speck = f64::from(a[7][1].max(0.0)) * 1.3;
                (
                    f64::NEG_INFINITY,
                    f64::from(a[1][0].max(0.0) + a[5][3].max(0.0)) + life.max(speck),
                )
            }
            _ => (f64::NEG_INFINITY, f64::INFINITY),
        };
        let running = moves && self.animated && !frame.reduces_motion && frame.time.is_some();
        let clock_name = self.clock.as_ref().and_then(|c| c.name.as_ref());
        let (elapsed, moving, wake) = if moves && (running || self.can_glide() || pen.has_shader_clock(view)) {
            pen.shader_clock(view, clock_name, true).sample(self.clock.as_ref(), frame, running, start, end)
        } else {
            (0.0, false, None)
        };
        if moving {
            pen.endless(FRAME);
        } else if let Some(wait) = wake {
            pen.again(wait);
        }
        let seconds = (elapsed.min(end) % LOOP) as f32;
        let shader = pen.shader(SceneShader {
            name: self.name.clone(),
            arguments: self.arguments,
            seconds,
            moving: moving || self.glides || self.lit_moves,
            passes: Vec::new(),
            blurs: self.blurs.clone(),
            starts,
            columns,
            textures: self.textures.clone(),
            instances: None,
            placed: None,
            glyph_atlas: None,
        });
        pen.open(Effect::Shader { shell, shader });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{binary::Constants, session::Input, values::Arena};

    #[test]
    fn scatter_grid_keeps_the_block_until_the_limit_then_grows_it() {
        let grid = scatter_dimensions(1400., 900., 2., 480_000);
        assert_eq!(grid, scatter_dimensions(1400., 900., 2., 1_000_000));
        assert_eq!(grid, Some((700, 450, 2.)));
        let (columns, rows, block) = scatter_dimensions(2560., 1440., 2., 480_000).unwrap();
        assert_eq!(block, 3.);
        assert!(columns * rows <= 480_000);
        assert_eq!(scatter_dimensions(0., 10., 2., 10), None);
        assert_eq!(scatter_dimensions(10., 10., f64::NAN, 100).unwrap().2, 2.);
    }

    #[test]
    fn scatter_grid_expands_block_size_to_stay_within_limit() {
        assert_eq!(scatter_grid(100., 50., 2., 0., true), Some([50., 25., 2., 0.]));
        let capped = scatter_grid(100., 100., 1., 100., true).unwrap();
        assert_eq!(capped, [10., 10., 10., 0.]);
        assert!(scatter_grid(0., 10., 2., 0., true).is_none());
    }

    #[test]
    fn nested_clock_keys_follow_the_value_limits() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let mut key = Value::Int(1);
        for _ in 0..crate::values::VALUE_DEPTH {
            key = arena.list(&[key]).unwrap();
        }
        assert!(ClockKey::read(Values { constants: &constants, arena: &arena }, key).is_ok());
        key = arena.list(&[key]).unwrap();
        assert!(ClockKey::read(Values { constants: &constants, arena: &arena }, key).is_err());

        let mut shared = Value::Int(1);
        for _ in 0..4 {
            shared = arena.list(&[shared; 32]).unwrap();
        }
        assert!(ClockKey::read(Values { constants: &constants, arena: &arena }, shared).is_err());
    }

    #[test]
    fn anchor_clock_follows_curve_and_continues_after_duration() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let record = Input::Record(&[
            ("since", Input::Double(10.0)),
            ("from", Input::Double(1.0)),
            ("to", Input::Double(3.0)),
            ("duration", Input::Double(2.0)),
            ("curve", Input::Text("linear")),
        ])
        .value(&constants, &mut arena)
        .unwrap();
        let spec = ClockSpec::read(Values { constants: &constants, arena: &arena }, record)
            .unwrap()
            .unwrap();
        let anchor = spec.anchor.unwrap();
        assert!((anchor.time(11.0) - 2.0).abs() < 1e-9);
        assert!(anchor.has_pending_transition(11.0));
        assert!((anchor.time(13.5) - 4.5).abs() < 1e-9);
        assert!(!anchor.has_pending_transition(13.5));
    }

    #[test]
    fn a_texture_names_another_element_with_its_wrap_and_filter() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let mut read = |fields: &[(&str, Input<'_>)], trusted| {
            let list = Input::List(&[Input::Record(fields)]).value(&constants, &mut arena).unwrap();
            let ([first, _], _, partial) = read_textures(Values { constants: &constants, arena: &arena }, list, trusted).unwrap();
            (first, partial)
        };
        let base = ("element", Input::Text("base"));
        let made = |wrap, filter| ShaderTexture { source: TextureSource::Element("base".into()), grid: None, wrap, filter };
        assert_eq!(read(&[base], true), (Some(made(TextureWrap::Clamp, TextureFilter::Linear)), false));
        let full = [base, ("wrap", Input::Text("zero")), ("filter", Input::Text("trilinear"))];
        assert_eq!(read(&full, true), (Some(made(TextureWrap::Zero, TextureFilter::Trilinear)), false));
        assert_eq!(read(&full, false), (None, false));
        let long = "e".repeat(201);
        for wrong in [
            vec![("element", Input::Text(""))],
            vec![("element", Input::Text(&long))],
            vec![("element", Input::Int(1))],
            vec![base, ("noise", Input::Int(1))],
            vec![base, ("asset", Input::Text("photo"))],
            vec![base, ("filter", Input::Text("smooth"))],
            vec![("noise", Input::Int(1)), ("width", Input::Int(2)), ("height", Input::Int(2)), ("filter", Input::Text("trilinear"))],
        ] {
            assert_eq!(read(&wrong, true), (None, true));
        }
    }

    #[test]
    fn a_texture_names_a_picture_of_the_app() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let mut read = |fields: &[(&str, Input<'_>)], trusted| {
            let list = Input::List(&[Input::Record(fields)]).value(&constants, &mut arena).unwrap();
            let ([first, _], _, partial) = read_textures(Values { constants: &constants, arena: &arena }, list, trusted).unwrap();
            (first, partial)
        };
        let gift = [("asset", Input::Text("giftSymbol:7")), ("wrap", Input::Text("repeat")), ("filter", Input::Text("trilinear"))];
        let made = ShaderTexture {
            source: TextureSource::Asset("giftSymbol:7".into()),
            grid: None,
            wrap: TextureWrap::Repeat,
            filter: TextureFilter::Trilinear,
        };
        assert_eq!(read(&gift, true), (Some(made), false));
        assert_eq!(read(&gift, false), (None, false));
        let sheet = [gift[0], ("grid", Input::List(&[Input::Int(256), Input::Double(2.)]))];
        assert_eq!(read(&sheet, true).0.unwrap().grid.unwrap().map(NonZeroU16::get), [256, 2]);
        assert_eq!(read(&sheet, false), (None, false));
        assert_eq!(read(&[sheet[0], sheet[1], ("wrap", Input::Null), ("filter", Input::Null)], true), read(&sheet, true));
        for grid in [
            Input::Int(3),
            Input::List(&[Input::Int(2)]),
            Input::List(&[Input::Int(1), Input::Int(2), Input::Int(3)]),
            Input::List(&[Input::Int(0), Input::Int(1)]),
            Input::List(&[Input::Int(1), Input::Int(257)]),
            Input::List(&[Input::Double(2.5), Input::Int(1)]),
        ] {
            assert_eq!(read(&[gift[0], ("grid", grid)], true), (None, true));
        }
        let long = "e".repeat(201);
        for name in [Input::Text(""), Input::Text(&long), Input::Int(1)] {
            assert_eq!(read(&[("asset", name)], true), (None, true));
        }
        assert_eq!(read(&[gift[0], ("noise", Input::Int(1))], true), (None, true));
    }

    #[test]
    fn future_anchor_clock_does_not_mark_shader_moving_before_since() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let held = Input::Record(&[("since", Input::Double(1_000_000_000_000.0))])
            .value(&constants, &mut arena)
            .unwrap();
        let held_spec = ClockSpec::read(Values { constants: &constants, arena: &arena }, held)
            .unwrap()
            .unwrap();
        let soon = Input::Record(&[("since", Input::Double(12.5))])
            .value(&constants, &mut arena)
            .unwrap();
        let soon_spec = ClockSpec::read(Values { constants: &constants, arena: &arena }, soon)
            .unwrap()
            .unwrap();
        let frame = ShaderFrame { time: Some(10.0), media_offset: 0.0, reduces_motion: false, turn: 1 };
        let mut clock = ShaderClock::default();
        let (sec, moving, wake) = clock.sample(Some(&held_spec), frame, true, f64::NEG_INFINITY, 1.0);
        assert_eq!((sec, moving, wake), (0.0, false, None));
        let (sec, moving, wake) = clock.sample(Some(&soon_spec), frame, true, f64::NEG_INFINITY, 1.0);
        assert_eq!((sec, moving, wake), (0.0, false, Some(2.5)));
        let started = ShaderFrame { time: Some(13.0), ..frame };
        let (sec, moving, wake) = clock.sample(Some(&soon_spec), started, true, f64::NEG_INFINITY, 1.0);
        assert!((sec - 0.5).abs() < 1e-9 && moving && wake == Some(FRAME));
        let done = ShaderFrame { time: Some(14.0), ..frame };
        let (sec, moving, wake) = clock.sample(Some(&soon_spec), done, true, f64::NEG_INFINITY, 1.0);
        assert!((sec - 1.5).abs() < 1e-9 && !moving && wake.is_none());
    }

    #[test]
    fn mosaic_values_reads_trusted_grid_and_rejects_untrusted() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let list = Input::List(&[Input::Record(&[
            ("values", Input::List(&[Input::Double(0.1), Input::Double(0.2), Input::Double(0.3), Input::Double(0.4)])),
            ("width", Input::Int(2)),
            ("height", Input::Int(2)),
        ])])
        .value(&constants, &mut arena)
        .unwrap();
        let values = Values { constants: &constants, arena: &arena };
        assert_eq!(mosaic_values(values, list, false).unwrap(), None);
        let (starts, cols) = mosaic_values(values, list, true).unwrap().unwrap();
        assert_eq!(cols, 2);
        assert_eq!(&*starts, &[0.1_f32, 0.2, 0.3, 0.4]);
    }

    #[test]
    fn instances_expand_trails_and_glyph_atlas_deduplicates_glyphs() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let list = Input::List(&[Input::Record(&[
            ("glyph", Input::Text("A")),
            ("x", Input::Double(10.0)),
            ("y", Input::Double(20.0)),
            ("width", Input::Double(12.0)),
            ("height", Input::Double(14.0)),
            ("opacity", Input::Double(1.0)),
            ("args", Input::List(&[Input::Double(4.0), Input::Double(5.0), Input::Double(1.0), Input::Double(255.0)])),
            (
                "trail",
                Input::Record(&[
                    ("move", Input::List(&[Input::Double(0.0), Input::Double(4.0)])),
                    ("grow", Input::Double(0.0)),
                    ("spread", Input::List(&[Input::Double(0.0), Input::Double(0.0)])),
                    ("soft", Input::Double(0.0)),
                    ("limit", Input::Double(10.0)),
                    ("frame", Input::Double(1.0 / 60.0)),
                    ("width", Input::Double(8.0)),
                ]),
            ),
        ])])
        .value(&constants, &mut arena)
        .unwrap();
        let textures = Input::List(&[Input::Record(&[
            ("glyphs", Input::Text("ABA1")),
            ("size", Input::Double(13.0)),
            ("weight", Input::Text("medium")),
            ("outline", Input::Bool(true)),
        ])])
        .value(&constants, &mut arena)
        .unwrap();
        let values = Values { constants: &constants, arena: &arena };
        let expanded = read_instances(values, list, 64).unwrap().unwrap();
        assert_eq!(expanded.len(), 4);
        assert_eq!(expanded[0].glyph.as_deref(), Some("A"));
        assert!((expanded[0].values[1] - 16.0).abs() < 1e-4);
        assert!((expanded[3].values[1] - 20.0).abs() < 1e-4);
        let (_, atlas, partial) = read_textures(values, textures, true).unwrap();
        assert!(!partial);
        let atlas = atlas.unwrap();
        let got: Vec<&str> = atlas.glyphs.iter().map(|s| &**s).collect();
        assert_eq!(got, ["A", "B", "1"]);
        assert_eq!(atlas.size, Some(13.0));
        assert_eq!(atlas.weight.as_deref(), Some("medium"));
        assert!(atlas.outline);
        let (_, untrusted_atlas, untrusted_partial) = read_textures(values, textures, false).unwrap();
        assert!(untrusted_atlas.is_none());
        assert!(untrusted_partial);
    }

    #[test]
    fn only_the_requested_argument_and_pass_receive_the_pose() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let seven = Input::List(&[Input::Int(7); 4]);
        let args = [seven; 2];
        let record = Input::Record(&[
            ("value", Input::Text("light")),
            ("fill", Input::Bool(true)),
            ("args", Input::List(&[seven; 3])),
            ("passes", Input::List(&[
                Input::Record(&[("shader", Input::Text("light")), ("args", Input::List(&args)), ("pointer", Input::Int(1))]),
                Input::Record(&[("shader", Input::Text("light")), ("args", Input::List(&args))]),
                Input::Record(&[("shader", Input::Text("swap")), ("pointer", Input::Int(2))]),
            ])),
        ]).value(&constants, &mut arena).unwrap();
        let fields = Fields { values: Values { constants: &constants, arena: &arena }, record };
        let mut theme = Theme::standard(false);
        let mut shader = Shader::read(&fields, record, Kind::Rect, &mut theme, &timing::MotionLimits::TRUSTED).unwrap().unwrap();
        let pose = [0., 0., 0., 0.5];
        assert_eq!(&shader.arguments[..3], &[[7.; 4]; 3]);
        shader.set_argument(1, pose);
        assert_eq!(&shader.arguments[..3], &[[7.; 4], pose, [7.; 4]]);
        assert_eq!(&shader.passes[0].arguments[..2], &[[7.; 4], pose]);
        assert_eq!(&shader.passes[1].arguments[..2], &[[7.; 4]; 2]);
        let mut expected = ShaderArguments::default();
        assert_eq!(shader.passes[2].arguments, expected);
        let pointer = [0.5, -0.5, 1., 0.];
        shader.set_argument(2, pointer);
        expected[2] = pointer;
        assert_eq!(shader.passes[2].arguments, expected);
        let before = shader.clone();
        shader.set_argument(SLOTS, pose);
        assert_eq!(shader, before);
    }

    #[test]
    fn shader_passes_preserve_shader_steps_and_update_pointer_slot() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let record = Input::Record(&[
            ("value", Input::Text("walletCardClear")),
            ("fill", Input::Bool(true)),
            (
                "passes",
                Input::List(&[
                    Input::Record(&[
                        ("shader", Input::Text("walletCardBevel")),
                        ("scale", Input::Double(0.25)),
                        (
                            "args",
                            Input::List(&[
                                Input::Double(1.0),
                                Input::Double(2.0),
                                Input::Double(0.0),
                                Input::Double(0.0),
                            ]),
                        ),
                        ("pointer", Input::Int(0)),
                    ]),
                    Input::Record(&[("blur", Input::Double(8.0))]),
                ]),
            ),
        ])
        .value(&constants, &mut arena)
        .unwrap();
        let values = Values { constants: &constants, arena: &arena };
        let fields = Fields { values, record };
        let mut theme = Theme::standard(false);
        let mut shader = Shader::read(&fields, record, Kind::Rect, &mut theme, &timing::MotionLimits { argument: 128.0, ..timing::MotionLimits::TRUSTED })
            .unwrap()
            .unwrap();
        assert_eq!(shader.passes.len(), 1);
        assert_eq!(shader.passes[0].name.as_deref(), Some("walletCardBevel"));
        assert_eq!(shader.passes[0].scale, [0.25, 0.25]);
        assert_eq!(shader.passes[0].pointer, Some(0));
        assert_eq!(shader.passes[0].arguments[0], [1.0, 0.0, 0.0, 0.0]);
        assert_eq!(shader.passes[0].arguments[1], [2.0, 0.0, 0.0, 0.0]);
        assert_eq!(shader.blurs.len(), 1);
        assert!(shader.needs_argument(0, [0.0, 0.0, 0.0, 0.0]));
        shader.set_argument(0, [0.4, -0.2, 0.0, 0.0]);
        assert_eq!(shader.passes[0].arguments[0], [0.4, -0.2, 0.0, 0.0]);
        assert!(!shader.needs_argument(0, [0.4, -0.2, 0.0, 0.0]));
    }

    #[test]
    fn builtin_quad_and_atlas_reject_passes_bad_samplers_and_untrusted_limits() {
        let constants = Constants::default();
        let read = |entries: &[(&str, Input<'_>)], limits: &timing::MotionLimits| {
            let mut arena = Arena::default();
            let record = Input::Record(entries).value(&constants, &mut arena).unwrap();
            let values = Values { constants: &constants, arena: &arena };
            let fields = Fields { values, record };
            let mut theme = Theme::standard(false);
            Shader::read(&fields, record, Kind::Rect, &mut theme, limits).unwrap()
        };
        let bar = Input::Record(&[
            ("x", Input::Double(26.0)),
            ("y", Input::Double(56.0)),
            ("width", Input::Double(16.0)),
            ("height", Input::Double(32.0)),
        ]);
        let glyph = Input::Record(&[
            ("glyph", Input::Text("$")),
            ("x", Input::Double(32.0)),
            ("y", Input::Double(64.0)),
        ]);

        let plain_quad = read(
            &[
                ("value", Input::Text("quad")),
                ("fill", Input::Bool(true)),
                ("instances", Input::List(&[bar])),
                ("passes", Input::List(&[])),
                ("textures", Input::List(&[])),
            ],
            &timing::MotionLimits::TRUSTED,
        );
        assert!(plain_quad.is_some());
        assert!(!plain_quad.unwrap().is_partial);

        let placed = read(
            &[
                ("value", Input::Text("halves")),
                ("fill", Input::Bool(true)),
                ("instances", Input::List(&[bar])),
                ("place", Input::Text("spot")),
            ],
            &timing::MotionLimits::TRUSTED,
        ).unwrap();
        assert!(!placed.is_partial);
        assert!(placed.instances.is_none());
        assert_eq!(placed.placed, Some(ShaderPlacement { name: "spot".into(), count: 0 }));

        let many = |count: f64, place: &str, limits: &timing::MotionLimits| {
            read(
                &[
                    ("value", Input::Text("halves")),
                    ("fill", Input::Bool(true)),
                    ("instances", Input::Double(count)),
                    ("place", Input::Text(place)),
                    ("textures", Input::List(&[Input::Record(&[("element", Input::Text("base"))])])),
                    ("passes", Input::List(&[Input::Record(&[("blur", Input::Double(2.0))])])),
                ],
                limits,
            ).unwrap()
        };
        for (count, limits, most) in [
            (2.9, &timing::MotionLimits::TRUSTED, 2),
            (-1.0, &timing::MotionLimits::TRUSTED, 0),
            (f64::NAN, &timing::MotionLimits::TRUSTED, 0),
            (1e9, &timing::MotionLimits::TRUSTED, MAX_APP_INSTANCES),
            (1e9, &timing::MotionLimits::UNTRUSTED, MAX_INSTANCES),
        ] {
            let shader = many(count, "spot", limits);
            assert_eq!(shader.placed.unwrap().count, most);
            assert_eq!(shader.textures, [None, None]);
            assert!(!shader.is_partial && shader.passes.is_empty() && shader.blurs.is_empty());
        }
        let plain = many(2.0, "", &timing::MotionLimits::TRUSTED);
        assert!(plain.placed.is_none());
        assert!(plain.textures[0].is_some());

        let blurred_quad = read(
            &[
                ("value", Input::Text("quad")),
                ("fill", Input::Bool(true)),
                ("instances", Input::List(&[bar])),
                ("passes", Input::List(&[Input::Record(&[("blur", Input::Double(2.0))])])),
            ],
            &timing::MotionLimits::TRUSTED,
        );
        assert!(blurred_quad.is_none());

        let textured_quad = read(
            &[
                ("value", Input::Text("quad")),
                ("fill", Input::Bool(true)),
                ("instances", Input::List(&[bar])),
                ("textures", Input::List(&[Input::Record(&[("glyphs", Input::Text("$"))])])),
            ],
            &timing::MotionLimits::TRUSTED,
        );
        assert!(textured_quad.is_none());

        let too_many: Vec<Input<'_>> = vec![bar; MAX_INSTANCES + 1];
        assert!(
            read(
                &[
                    ("value", Input::Text("quad")),
                    ("fill", Input::Bool(true)),
                    ("instances", Input::List(&too_many)),
                ],
                &timing::MotionLimits::UNTRUSTED,
            )
            .is_none()
        );
        assert!(
            read(
                &[
                    ("value", Input::Text("quad")),
                    ("fill", Input::Bool(true)),
                    ("instances", Input::List(&too_many)),
                ],
                &timing::MotionLimits::TRUSTED,
            )
            .is_some()
        );

        let linear_atlas = Input::List(&[Input::Record(&[
            ("glyphs", Input::Text("$")),
            ("size", Input::Double(34.0)),
            ("filter", Input::Text("linear")),
        ])]);
        let trilinear_atlas = Input::List(&[Input::Record(&[
            ("glyphs", Input::Text("$")),
            ("size", Input::Double(34.0)),
            ("filter", Input::Text("trilinear")),
        ])]);
        assert!(
            read(
                &[
                    ("value", Input::Text("atlas")),
                    ("fill", Input::Bool(true)),
                    ("instances", Input::List(&[glyph])),
                    ("textures", linear_atlas),
                ],
                &timing::MotionLimits::TRUSTED,
            )
            .is_some()
        );
        assert!(
            read(
                &[
                    ("value", Input::Text("atlas")),
                    ("fill", Input::Bool(true)),
                    ("instances", Input::List(&[glyph])),
                    ("textures", linear_atlas),
                ],
                &timing::MotionLimits::UNTRUSTED,
            )
            .is_none()
        );
        assert!(
            read(
                &[
                    ("value", Input::Text("atlas")),
                    ("fill", Input::Bool(true)),
                    ("instances", Input::List(&[glyph])),
                    ("textures", trilinear_atlas),
                ],
                &timing::MotionLimits::TRUSTED,
            )
            .is_none()
        );
    }

    #[test]
    fn limits_and_instance_clamping() {
        let constants = Constants::default();
        assert_eq!(timing::MotionLimits::UNTRUSTED.argument, 64.0);
        assert_eq!(timing::MotionLimits::USER.argument, 64.0);
        assert_eq!(BUILTIN_ARGUMENT, 1e6);
        assert_eq!(timing::MotionLimits::TRUSTED.argument, f32::MAX as f64);
        assert_eq!(MAX_INSTANCES, 512);
        assert_eq!(MAX_APP_INSTANCES, 16_384);

        let read_arg0 = |name: &str, fill: bool, value: f64, limits: &timing::MotionLimits| {
            let mut arena = Arena::default();
            let record = Input::Record(&[
                ("value", Input::Text(name)),
                ("fill", Input::Bool(fill)),
                ("args", Input::List(&[Input::Double(value)])),
            ])
            .value(&constants, &mut arena)
            .unwrap();
            let values = Values { constants: &constants, arena: &arena };
            let fields = Fields { values, record };
            let mut theme = Theme::standard(false);
            Shader::read(&fields, record, Kind::Rect, &mut theme, limits)
                .unwrap()
                .unwrap()
                .arguments[0][0]
        };
        assert_eq!(read_arg0("gradient", true, 1e30, &timing::MotionLimits::UNTRUSTED), 64.0);
        assert_eq!(read_arg0("custom", true, 1e30, &timing::MotionLimits::UNTRUSTED), 64.0);
        assert_eq!(read_arg0("gradient", true, 1e30, &timing::MotionLimits::TRUSTED), 1e6);
        assert_eq!(read_arg0("custom", true, 1e30, &timing::MotionLimits::TRUSTED), 1e30_f32);
        assert_eq!(read_arg0("custom", true, 1e300, &timing::MotionLimits::TRUSTED), f32::MAX);
    }

    #[test]
    fn pack_clamps_in_double_precision_before_float() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let list_values = [
            Input::Double(1e300),
            Input::Double(-1e300),
            Input::Double(f64::NAN),
            Input::Double(f64::INFINITY),
            Input::Bool(true),
            Input::List(&[
                Input::Double(1e300),
                Input::Double(f64::NAN),
                Input::Int(3),
                Input::Double(-99.0),
                Input::Int(999),
            ]),
            Input::Text("#1a334dff"),
            Input::Int(7),
            Input::Int(8),
        ];
        let record = Input::Record(&[("args", Input::List(&list_values))])
            .value(&constants, &mut arena)
            .unwrap();
        let values = Values { constants: &constants, arena: &arena };
        let fields = Fields { values, record };
        let mut theme = Theme::standard(false);

        let packed = arguments(&fields, &mut theme, timing::MotionLimits::UNTRUSTED.argument).unwrap();
        assert_eq!(packed.len(), 8);
        assert_eq!(packed[0], [64.0, 0.0, 0.0, 0.0]);
        assert_eq!(packed[1], [-64.0, 0.0, 0.0, 0.0]);
        assert_eq!(packed[2], [0.0; 4]);
        assert_eq!(packed[3], [0.0; 4]);
        assert_eq!(packed[4], [1.0, 0.0, 0.0, 0.0]);
        assert_eq!(packed[5], [64.0, 0.0, 3.0, -64.0]);
        assert_eq!(packed[6], [0x1a as f32 / 255.0, 0x33 as f32 / 255.0, 0x4d as f32 / 255.0, 1.0]);
        assert_eq!(packed[7], [7.0, 0.0, 0.0, 0.0]);

        let builtin = arguments(&fields, &mut theme, BUILTIN_ARGUMENT).unwrap();
        assert_eq!(builtin[0][0], 1e6);
        assert_eq!(builtin[1][0], -1e6);
        assert_eq!(builtin[2][0], 0.0);
        assert_eq!(builtin[3][0], 0.0);
    }

    #[test]
    fn spec_scatter_pass_and_mosaic_rules() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let record = Input::Record(&[
            ("value", Input::Text("wave")),
            ("fill", Input::Bool(true)),
            ("still", Input::Bool(true)),
            ("animatesArgs", Input::Bool(true)),
            ("fps", Input::Double(300.0)),
        ])
        .value(&constants, &mut arena)
        .unwrap();
        let values = Values { constants: &constants, arena: &arena };
        let fields = Fields { values, record };
        let mut theme = Theme::standard(false);
        let spec = Shader::read(&fields, record, Kind::Rect, &mut theme, &timing::MotionLimits::TRUSTED)
            .unwrap()
            .unwrap();
        assert_eq!(&*spec.name, "wave");
        assert!(spec.fills && spec.still && spec.animates_arguments);

        let bare = Input::Text("tint").value(&constants, &mut arena).unwrap();
        let bare_fields = Fields { values: Values { constants: &constants, arena: &arena }, record: bare };
        let tint = Shader::read(&bare_fields, bare, Kind::Rect, &mut theme, &timing::MotionLimits::TRUSTED)
            .unwrap()
            .unwrap();
        assert_eq!(&*tint.name, "tint");
        assert!(!tint.fills);

        assert_eq!((3602.5_f64 % LOOP) as f32, 2.5);

        let grid = scatter_grid(100.0, 100.0, 2.0, 100.0, false).unwrap();
        assert_eq!(grid[0] * grid[1], 100.0);

        let wide_items: Vec<Input<'_>> = vec![Input::Double(0.5); 300];
        let wide = Input::List(&[Input::Record(&[
            ("values", Input::List(&wide_items)),
            ("width", Input::Int(300)),
            ("height", Input::Int(1)),
        ])])
        .value(&constants, &mut arena)
        .unwrap();
        let bad = Input::List(&[Input::Record(&[
            ("values", Input::List(&[Input::Text("bad")])),
            ("width", Input::Int(1)),
            ("height", Input::Int(1)),
        ])])
        .value(&constants, &mut arena)
        .unwrap();
        let values = Values { constants: &constants, arena: &arena };
        assert_eq!(mosaic_values(values, wide, true).unwrap().map(|(_, cols)| cols), Some(300));
        assert_eq!(mosaic_values(values, wide, false).unwrap(), None);
        assert_eq!(mosaic_values(values, bad, true).unwrap(), None);
    }

    #[test]
    fn instance_parses_defaults_and_clamps_numeric_and_argument_bounds() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let empty = Input::Record(&[]).value(&constants, &mut arena).unwrap();
        let defaults = read_instance(Values { constants: &constants, arena: &arena }, empty)
            .unwrap()
            .unwrap();
        assert_eq!(defaults.values, [0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0]);
        assert_eq!(defaults.cell, 0);
        assert_eq!(defaults.glyph, None);
        assert_eq!(defaults.key, None);

        let raw = Input::Record(&[
            ("x", Input::Double(5_000_000.0)),
            ("y", Input::Double(-5_000_000.0)),
            ("opacity", Input::Double(2.5)),
            ("args", Input::List(&[Input::Double(20_000_000.0), Input::Double(-20_000_000.0), Input::Double(3.0)])),
            ("cell", Input::Double(70_000.0)),
            ("glyph", Input::Text("A")),
            ("key", Input::Text("star")),
        ])
        .value(&constants, &mut arena)
        .unwrap();
        let clamped = read_instance(Values { constants: &constants, arena: &arena }, raw)
            .unwrap()
            .unwrap();
        assert_eq!(clamped.values[0], INSTANCE_LIMIT as f32);
        assert_eq!(clamped.values[1], -(INSTANCE_LIMIT as f32));
        assert_eq!(clamped.values[6], 1.0);
        assert_eq!(clamped.values[7], INSTANCE_ARG_LIMIT as f32);
        assert_eq!(clamped.values[8], -(INSTANCE_ARG_LIMIT as f32));
        assert_eq!(clamped.values[9], 3.0);
        assert_eq!(clamped.values[10], 0.0);
        assert_eq!(clamped.cell, 65535);
        assert_eq!(clamped.glyph.as_deref(), Some("A"));
        assert_eq!(clamped.key.as_deref(), Some("star"));
    }

    #[test]
    fn trail_keeps_atlas_cells_and_counts_copies_against_the_limit() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let input = Input::List(&[Input::Record(&[
            ("glyph", Input::Text("$")),
            ("cell", Input::Int(3)),
            ("x", Input::Int(8)),
            ("opacity", Input::Double(0.5)),
            ("args", Input::List(&[Input::Int(8), Input::Int(64), Input::Int(1)])),
            ("trail", Input::Record(&[("move", Input::List(&[Input::Double(1.5), Input::Int(0)]))])),
        ])])
        .value(&constants, &mut arena)
        .unwrap();
        let values = Values { constants: &constants, arena: &arena };
        assert_eq!(read_instances(values, input, 2).unwrap(), None);
        let copies = read_instances(values, input, 3).unwrap().unwrap();
        let xs: Vec<f32> = copies.iter().map(|c| c.values[0]).collect();
        assert_eq!(xs, [6.5, 7.25, 8.0]);
        assert!(copies.iter().all(|c| c.glyph.as_deref() == Some("$") && c.cell == 3));
        let total_opacity: f32 = copies.iter().map(|c| c.values[6]).sum();
        assert!((total_opacity - 0.5).abs() <= 0.00001);
    }

    #[test]
    fn instance_rejects_invalid_inputs() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let long = "a".repeat(33);
        let cases = [
            Input::Int(1),
            Input::Record(&[("x", Input::Double(f64::NAN))]),
            Input::Record(&[("args", Input::List(&[Input::Int(1), Input::Int(2), Input::Int(3), Input::Int(4), Input::Int(5)]))]),
            Input::Record(&[("cell", Input::Double(f64::INFINITY))]),
            Input::Record(&[("glyph", Input::Text(&long))]),
            Input::Record(&[("glyph", Input::Int(42))]),
        ];
        for input in cases {
            let value = input.value(&constants, &mut arena).unwrap();
            assert_eq!(read_instance(Values { constants: &constants, arena: &arena }, value).unwrap(), None);
        }
    }

    #[test]
    fn arguments_of_an_instance_keep_whole_numbers_up_to_24_bits() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let packed = 33.0 * 65536.0 + 153.0 * 256.0 + 73.0;
        let raw = Input::Record(&[(
            "args",
            Input::List(&[Input::Double(packed), Input::Double(-20_000_000.0), Input::Double(0.5)]),
        )])
        .value(&constants, &mut arena)
        .unwrap();
        let instance = read_instance(Values { constants: &constants, arena: &arena }, raw).unwrap().unwrap();
        assert_eq!(instance.values[7..10], [2_201_929.0, -16_777_216.0, 0.5]);
    }

    #[test]
    fn a_list_of_instances_keeps_its_limit_and_reads_the_cell_and_the_key() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let mut instances = |items: &[Input<'_>]| {
            let list = Input::List(items).value(&constants, &mut arena).unwrap();
            read_instances(Values { constants: &constants, arena: &arena }, list, 2).unwrap()
        };
        let plain = Input::Record(&[]);
        assert_eq!(instances(&[plain, plain]).unwrap().len(), 2);
        assert!(instances(&[plain, plain, plain]).is_none());
        assert!(instances(&[Input::Int(3)]).is_none());
        let one = instances(&[Input::Record(&[("cell", Input::Int(-3)), ("key", Input::Int(7))])]).unwrap();
        assert_eq!((one[0].cell, one[0].key.as_deref()), (0, Some("7")));
    }

    #[test]
    fn trails_are_bounded_and_validated() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let args = ("args", Input::List(&[Input::Int(1), Input::Int(2), Input::Int(1), Input::Int(0)]));
        let mut copies = |fields: &[(&str, Input<'_>)], trail: &[(&str, Input<'_>)], count: usize| {
            let record = [fields, &[("trail", Input::Record(trail))]].concat();
            let list = Input::List(&vec![Input::Record(&record); count]).value(&constants, &mut arena).unwrap();
            read_instances(Values { constants: &constants, arena: &arena }, list, 100).unwrap()
        };
        let far = |count| [("move", Input::List(count)), ("frame", Input::Double(1.0 / 120.0))];
        assert_eq!(copies(&[args], &far(&[Input::Int(200), Input::Int(0)]), 1).unwrap().len(), TRAIL_MAX_COPIES);
        assert!(copies(&[args], &far(&[Input::Int(200), Input::Int(0)]), 6).is_none());
        assert!(copies(&[], &[], 1).is_none());
        assert!(copies(&[args], &far(&[Input::Double(f64::NAN), Input::Int(0)]), 1).is_none());
        assert_eq!(copies(&[args], &[], 1).unwrap().len(), 1);
        let extreme = [
            ("move", Input::List(&[Input::Double(1e20), Input::Int(0)])),
            ("limit", Input::Double(1e20)),
            ("width", Input::Int(100)),
        ];
        let extreme = copies(&[args], &extreme, 1).unwrap();
        assert!((1..=TRAIL_MAX_COPIES).contains(&extreme.len()));
        assert!(
            extreme
                .iter()
                .flat_map(|copy| copy.values)
                .all(|value| value.is_finite() && value.abs() <= INSTANCE_LIMIT as f32)
        );
    }

    #[test]
    fn inject_updates_valid_slot_and_ignores_out_of_bounds() {
        let constants = Constants::default();
        let mut arena = Arena::default();
        let record = Input::Record(&[("value", Input::Text("tint"))]).value(&constants, &mut arena).unwrap();
        let values = Values { constants: &constants, arena: &arena };
        let fields = Fields { values, record };
        let mut theme = Theme::standard(false);
        let mut shader = Shader::read(&fields, record, Kind::Rect, &mut theme, &timing::MotionLimits::TRUSTED)
            .unwrap()
            .unwrap();
        assert!(shader.needs_argument(1, [1.0, 2.0, 3.0, 4.0]));
        shader.set_argument(1, [1.0, 2.0, 3.0, 4.0]);
        assert!(!shader.needs_argument(1, [1.0, 2.0, 3.0, 4.0]));
        assert_eq!(shader.arguments[1], [1.0, 2.0, 3.0, 4.0]);
        let before = shader.arguments;
        shader.set_argument(8, [9.0, 9.0, 9.0, 9.0]);
        assert_eq!(shader.arguments, before);
    }
}
