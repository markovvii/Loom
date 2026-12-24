use super::{
    media::{self, Draw},
    stage::{self, corners, rect, soft::round_channel},
    text::finite,
};
use gpui::{BgraImage, ImageFrame, RenderImage};
use safer_ffi::prelude::*;
use std::{array::from_fn, cell::RefCell, collections::HashMap, mem::take, sync::Arc, time::Duration};

pub type Color = [f32; 4];
pub type Arguments = [Color; 8];

const SHARP_SIDE: u32 = 128;
const COARSE_SIDE: u32 = 16;
const SHARP_PER_FRAME: usize = 16;
const SHARP_LIMIT: usize = 256;

const INDIGO: Color = [0.36, 0.32, 0.96, 1.];
const MAGENTA: Color = [0.85, 0.3, 0.75, 1.];
const SKY: Color = [0.2, 0.7, 0.95, 1.];
const MESH_PATH: [[f32; 2]; 8] =
    [[0.8, 0.1], [0.6, 0.2], [0.35, 0.25], [0.25, 0.6], [0.2, 0.9], [0.4, 0.8], [0.65, 0.75], [0.75, 0.4]];

pub fn number(value: f32, fallback: f32) -> f32 {
    if value != 0. { value } else { fallback }
}

pub fn positive(value: f32, fallback: f32) -> f32 {
    if value > 0. { value } else { fallback }
}

pub fn premultiplied([r, g, b, a]: Color, fallback: Color) -> Color {
    if a > 0. { [r * a, g * a, b * a, a] } else { fallback }
}

pub fn mix<const N: usize>(from: [f32; N], to: [f32; N], amount: f32) -> [f32; N] {
    from_fn(|i| from[i] + (to[i] - from[i]) * amount)
}

fn gradient(arguments: &Arguments) -> impl Fn(f32, f32) -> Color {
    let (from, to) = (premultiplied(arguments[0], INDIGO), premultiplied(arguments[1], MAGENTA));
    let (across, up) = (number(arguments[2][0], 90.) * 0.0174533).sin_cos();
    move |x, y| mix(from, to, ((x - 0.5) * across - (y - 0.5) * up + 0.5).clamp(0., 1.))
}

fn aurora(arguments: &Arguments, time: f32) -> impl Fn(f32, f32) -> Color {
    let first = premultiplied(arguments[0], INDIGO);
    let second = premultiplied(arguments[1], MAGENTA);
    let third = premultiplied(arguments[2], SKY);
    let time = time * number(arguments[3][0], 0.4);
    move |x, y| {
        let across = 0.5 + 0.5 * (x * 3.1 + time * 1.3 + (y * 2.3 + time).sin()).sin();
        let down = 0.5 + 0.5 * (y * 3.7 - time * 0.9 + (x * 1.9 - time * 1.1).sin()).sin();
        mix(mix(first, second, across), third, down * 0.6)
    }
}

fn adjusted(color: [f32; 3], brightness: f32, saturation: f32) -> [f32; 3] {
    let high = color[0].max(color[1]).max(color[2]);
    let spread = high - color[0].min(color[1]).min(color[2]);
    let value = (high * brightness).clamp(0., 1.);
    if spread <= 0. {
        return [value; 3];
    }
    let gain = (spread / high * saturation).clamp(0., 1.) * high / spread;
    color.map(|channel| value * (1. - gain * (1. - channel / high)))
}

fn mesh(arguments: &Arguments, time: f32) -> impl Fn(f32, f32) -> Color {
    let [left, top, width, height] = arguments[6];
    let [left, top, width, height] = if width > 0. && height > 0. { [left, top, width, height] } else { [0., 0., 1., 1.] };
    let phase = (time + arguments[4][0]).rem_euclid(8.);
    let step = phase.floor();
    let points: [_; 4] = from_fn(|i| {
        let from = 2 * i + step as usize;
        (mix(MESH_PATH[from % 8], MESH_PATH[(from + 1) % 8], phase - step), arguments[i])
    });
    let [brightness, saturation, white, _] = arguments[5];
    let (brightness, saturation) = (positive(brightness, 1.), positive(saturation, 1.));
    move |x, y| {
        let (dx, dy) = ((x - left) / width - 0.5, 0.5 - (y - top) / height);
        let (sin, cos) = (0.784 * (dx * dx + dy * dy)).sin_cos();
        let (x, y) = ((0.5 + dx * cos - dy * sin).clamp(0., 1.), (0.5 + dx * sin + dy * cos).clamp(0., 1.));
        let (mut color, mut total) = ([0.; 3], 0.);
        for ([px, py], [r, g, b, _]) in points {
            let weight = (0.92 - ((x - px) * (x - px) + (y - py) * (y - py)).sqrt()).max(0.).powi(3);
            total += weight;
            color = [color[0] + weight * r, color[1] + weight * g, color[2] + weight * b];
        }
        let color = color.map(|channel| channel / total.max(0.00001));
        let color = if brightness == 1. && saturation == 1. { color } else { adjusted(color, brightness, saturation) };
        let [r, g, b] = color.map(|channel| (channel + white).min(1.));
        [r, g, b, 1.]
    }
}

fn raster(side: u32, opacity: f32, color: impl Fn(f32, f32) -> Color) -> Vec<u8> {
    let at = |i: u32| (i as f32 + 0.5) / side as f32;
    let mut pixels = Vec::with_capacity((side * side * 4) as usize);
    for y in 0..side {
        for x in 0..side {
            let [r, g, b, a] = color(at(x), at(y));
            pixels.extend([b, g, r, a].map(|channel| round_channel(channel * opacity * 255.)));
        }
    }
    pixels
}

#[inline(never)]
fn raster_aurora(side: u32, opacity: f32, arguments: &Arguments, time: f32) -> Vec<u8> {
    let first = premultiplied(arguments[0], INDIGO);
    let second = premultiplied(arguments[1], MAGENTA);
    let third = premultiplied(arguments[2], SKY);
    let time = time * number(arguments[3][0], 0.4);
    let at = |i: u32| (i as f32 + 0.5) / side as f32;
    let mut phases = [[0.; 2]; SHARP_SIDE as usize];
    let phases = &mut phases[..side as usize];
    for (x, phase) in phases.iter_mut().enumerate() {
        let x = at(x as u32);
        *phase = [x * 3.1 + time * 1.3, (x * 1.9 - time * 1.1).sin()];
    }
    let mut pixels = Vec::with_capacity((side * side * 4) as usize);
    for y in 0..side {
        let y = at(y);
        let row_sin = (y * 2.3 + time).sin();
        let row_phase = y * 3.7 - time * 0.9;
        for &[column_phase, column_sin] in phases.iter() {
            let across = 0.5 + 0.5 * (column_phase + row_sin).sin();
            let down = 0.5 + 0.5 * (row_phase + column_sin).sin();
            let [r, g, b, a] = mix(mix(first, second, across), third, down * 0.6);
            pixels.extend([b, g, r, a].map(|channel| round_channel(channel * opacity * 255.)));
        }
    }
    pixels
}

#[derive(Clone, PartialEq, Eq, Hash)]
struct Key {
    kind: u32,
    time: u32,
    opacity: u8,
    arguments: [[u32; 4]; 8],
}

impl Key {
    fn pixels(&self, side: u32) -> Option<Vec<u8>> {
        let (time, opacity) = (f32::from_bits(self.time), f32::from(self.opacity) / 255.);
        let arguments = self.arguments.map(|argument| argument.map(f32::from_bits));
        match self.kind {
            0 => Some(raster(side, opacity, gradient(&arguments))),
            1 => Some(if matches!(side, COARSE_SIDE | SHARP_SIDE) {
                raster_aurora(side, opacity, &arguments, time)
            } else {
                raster(side, opacity, aurora(&arguments, time))
            }),
            2 => Some(raster(side, opacity, mesh(&arguments, time))),
            _ => None,
        }
    }
}

struct Entry {
    image: Arc<RenderImage>,
    side: u32,
    frame: u64,
}

#[derive(Default)]
struct Store {
    arguments: Vec<Color>,
    entries: HashMap<Key, Entry>,
    frame: u64,
    shown: usize,
    sharpened: usize,
}

impl Store {
    fn side(&self) -> u32 {
        if self.sharpened < SHARP_PER_FRAME && self.shown < SHARP_LIMIT { SHARP_SIDE } else { COARSE_SIDE }
    }

    fn image(&mut self, key: Key) -> Option<(Arc<RenderImage>, u32)> {
        let side = self.side();
        let known = self.entries.get_mut(&key);
        self.shown += usize::from(known.as_ref().is_none_or(|entry| entry.frame != self.frame));
        if let Some(entry) = known
            && entry.side >= side
        {
            entry.frame = self.frame;
            return Some((entry.image.clone(), entry.side));
        }
        let image = BgraImage::from_premultiplied_bgra(side, side, key.pixels(side)?).ok()?;
        let image = Arc::new(RenderImage::from_frames([ImageFrame { image, delay: Duration::ZERO }]));
        self.sharpened += usize::from(side == SHARP_SIDE);
        if let Some(coarse) = self.entries.insert(key, Entry { image: image.clone(), side, frame: self.frame }) {
            media::retire(coarse.image);
        }
        Some((image, side))
    }

    fn begin(&mut self) {
        self.shown = 0;
        self.sharpened = 0;
        self.arguments.clear();
        for (_, unused) in self.entries.extract_if(|_, entry| entry.frame != self.frame) {
            media::retire(unused.image);
        }
        self.frame += 1;
    }
}

thread_local! {
    static STORE: RefCell<Store> = RefCell::default();
}

pub fn begin() {
    STORE.with_borrow_mut(Store::begin);
}

pub fn arguments() -> Arguments {
    let given = STORE.with_borrow_mut(|s| take(&mut s.arguments));
    from_fn(|i| given.get(i).copied().unwrap_or_default())
}

pub fn reset() {
    STORE.with_borrow_mut(|s| *s = Store::default());
}

#[ffi_export]
pub fn loom_shader_argument(x: f32, y: f32, z: f32, w: f32) {
    STORE.with_borrow_mut(|s| {
        if s.arguments.len() < 8 {
            s.arguments.push([x, y, z, w].map(finite));
        }
    });
}

#[ffi_export]
pub fn loom_shader_paint(
    kind: u32,
    time: f32,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    ix: f32,
    iy: f32,
    iw: f32,
    ih: f32,
    a: f32,
    b: f32,
    c: f32,
    d: f32,
    opacity: f32,
) -> bool {
    STORE.with_borrow_mut(|s| {
        let given = take(&mut s.arguments);
        let key = Key {
            kind,
            time: finite(time).to_bits(),
            opacity: (opacity.clamp(0., 1.) * 255.).round() as u8,
            arguments: from_fn(|i| given.get(i).copied().unwrap_or_default().map(f32::to_bits)),
        };
        let Some((data, side)) = s.image(key) else { return true };
        stage::image(Draw { bounds: rect(x, y, w, h), image: rect(ix, iy, iw, ih), radii: corners(a, b, c, d), opacity: 1., data });
        side == SHARP_SIDE || s.shown > SHARP_LIMIT
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const CLEAR: Color = [0.; 4];
    const TEXELS: [(usize, usize); 4] = [(0, 0), (100, 20), (40, 90), (127, 127)];

    fn color(rgba: u32) -> Color {
        rgba.to_be_bytes().map(|channel| f32::from(channel) / 255.)
    }

    fn check(pixels: &[u8], expected: [[u8; 4]; 4]) {
        for ((x, y), [r, g, b, a]) in TEXELS.into_iter().zip(expected) {
            let at = (y * SHARP_SIDE as usize + x) * 4;
            let drawn = &pixels[at..at + 4];
            assert!(drawn.iter().zip([b, g, r, a]).all(|(drawn, wanted)| drawn.abs_diff(wanted) <= 1), "{drawn:?} at {x}, {y}");
        }
    }

    fn key(kind: u32, time: f32, arguments: Arguments) -> Key {
        Key { kind, time: time.to_bits(), opacity: 255, arguments: arguments.map(|a| a.map(f32::to_bits)) }
    }

    fn call() -> Arguments {
        let [a, b, c, d] = [0x568fd6ff, 0x626ed5ff, 0xa667d5ff, 0x7664daff].map(color);
        [a, b, c, d, CLEAR, [1., 1., 0., 0.], [-0.1, -0.1, 1.2, 1.2], CLEAR]
    }

    #[test]
    fn fills_match_the_metal_functions() {
        let mut arguments = [CLEAR; 8];
        arguments[..3].copy_from_slice(&[color(0xff0000ff), color(0x0000ff80), [45., 0., 0., 0.]]);
        let gradient = key(0, 0., arguments).pixels(SHARP_SIDE).unwrap();
        check(&gradient, [[128, 0, 64, 192], [15, 0, 121, 135], [198, 0, 29, 227], [127, 0, 64, 191]]);
        arguments[..4].copy_from_slice(&[color(0x2481ccff), color(0xff2d55ff), color(0x34c75980), [0.5, 0., 0., 0.]]);
        let aurora = key(1, 3., arguments).pixels(SHARP_SIDE).unwrap();
        check(&aurora, [[154, 81, 126, 244], [55, 120, 183, 247], [108, 88, 96, 202], [34, 115, 129, 196]]);
        let mesh = key(2, 2.75, call()).pixels(SHARP_SIDE).unwrap();
        check(&mesh, [[93, 125, 213, 255], [128, 111, 213, 255], [110, 122, 215, 255], [139, 102, 216, 255]]);
        let mut arguments = call();
        arguments[4..7].copy_from_slice(&[[-3.5, 0., 0., 0.], [0.9, 1.1, 0.2, 0.], CLEAR]);
        let adjusted = key(2, 2., arguments).pixels(SHARP_SIDE).unwrap();
        check(&adjusted, [[162, 132, 246, 255], [132, 157, 245, 255], [171, 140, 243, 255], [127, 150, 243, 255]]);
    }

    #[test]
    fn shader_rasters_match_per_pixel_sampling() {
        fn reference(side: u32, opacity: f32, color: impl Fn(f32, f32) -> Color) -> Vec<u8> {
            let at = |i: u32| (i as f32 + 0.5) / side as f32;
            let mut pixels = Vec::with_capacity((side * side * 4) as usize);
            for y in 0..side {
                for x in 0..side {
                    let [r, g, b, a] = color(at(x), at(y));
                    pixels.extend([b, g, r, a].map(|channel| (channel * opacity * 255.).round() as u8));
                }
            }
            pixels
        }
        let mut rng = 43u32;
        for side in [0, 1, 7, COARSE_SIDE, 31, SHARP_SIDE, 129] {
            for opacity in [0, 1, 17, 128, 254, 255] {
                for time in [-1e6, -3.3, 0., 0.1, 2.75, 37., 1e6, f32::INFINITY, f32::NAN] {
                    for mode in 0..4 {
                        let mut arguments = [CLEAR; 8];
                        for row in arguments.iter_mut().take(4) {
                            for value in row {
                                rng = rng.wrapping_mul(1664525).wrapping_add(1013904223);
                                *value = match mode {
                                    0 => 0.,
                                    1 => rng as f32 / u32::MAX as f32,
                                    2 => rng as i32 as f32 / 1e9,
                                    _ => f32::from_bits(rng),
                                };
                            }
                        }
                        let alpha = f32::from(opacity) / 255.;
                        let expected = [
                            reference(side, alpha, gradient(&arguments)),
                            reference(side, alpha, aurora(&arguments, time)),
                            reference(side, alpha, mesh(&arguments, time)),
                        ];
                        for (kind, expected) in expected.into_iter().enumerate() {
                            let key = Key { opacity, ..key(kind as u32, time, arguments) };
                            assert_eq!(key.pixels(side).unwrap(), expected);
                        }
                    }
                }
            }
        }
    }

    #[test]
    fn a_scaled_grid_stays_within_two_levels() {
        let arguments = call();
        let color = mesh(&arguments, 5.3);
        let pixels = raster(SHARP_SIDE, 1., &color);
        let last = SHARP_SIDE as usize - 1;
        for step in 0..90_000 {
            let (x, y) = (((step % 300) as f32 + 0.5) / 300., ((step / 300) as f32 + 0.5) / 300.);
            let [u, v] = [x, y].map(|at| (at * SHARP_SIDE as f32 - 0.5).clamp(0., last as f32));
            let (left, top) = (u as usize, v as usize);
            let (right, bottom) = ((left + 1).min(last), (top + 1).min(last));
            let texel = |x: usize, y: usize| -> [f32; 3] { from_fn(|i| f32::from(pixels[(y * (last + 1) + x) * 4 + 2 - i])) };
            let above = mix(texel(left, top), texel(right, top), u.fract());
            let below = mix(texel(left, bottom), texel(right, bottom), u.fract());
            for (shown, wanted) in mix(above, below, v.fract()).into_iter().zip(color(x, y)) {
                assert!((shown - wanted * 255.).abs() <= 2., "{shown} instead of {} at {x}, {y}", wanted * 255.);
            }
        }
    }

    #[test]
    fn hostile_arguments_are_drawn() {
        for value in [-1e6, -1., 1e-38, 1e6] {
            for kind in 0..3 {
                assert_eq!(key(kind, value, [[value; 4]; 8]).pixels(COARSE_SIDE).unwrap().len(), 1024);
            }
        }
        assert!(key(3, 0., [CLEAR; 8]).pixels(COARSE_SIDE).is_none());
    }

    #[test]
    fn a_crowded_frame_sharpens_later_and_drops_unused_grids() {
        let mut store = Store::default();
        let mut frame = |count: usize| {
            store.begin();
            let sides: Vec<_> = (0..count).map(|i| store.image(key(0, i as f32, call())).unwrap().1).collect();
            (sides.iter().filter(|side| **side == SHARP_SIDE).count(), store.entries.len())
        };
        assert_eq!(frame(40), (16, 40));
        assert_eq!(frame(40), (32, 40));
        assert_eq!(frame(40), (40, 40));
        assert_eq!(frame(1), (1, 40));
        assert_eq!(frame(1), (1, 1));
        assert_eq!(frame(300), (17, 300));
    }

    #[test]
    fn a_new_fill_is_sharp_after_a_full_frame() {
        let mut store = Store::default();
        for _ in 0..=SHARP_LIMIT / SHARP_PER_FRAME {
            store.begin();
            for i in 0..SHARP_LIMIT + 10 {
                store.image(key(0, i as f32, [CLEAR; 8])).unwrap();
            }
        }
        assert_eq!(store.entries.values().filter(|entry| entry.side == SHARP_SIDE).count(), SHARP_LIMIT);
        store.begin();
        assert_eq!(store.image(key(0, -1., [CLEAR; 8])).unwrap().1, SHARP_SIDE);
    }

    #[test]
    fn an_unchanged_fill_keeps_its_image() {
        let mut store = Store::default();
        store.begin();
        let (first, _) = store.image(key(2, 0., call())).unwrap();
        store.begin();
        let (same, _) = store.image(key(2, 0., call())).unwrap();
        let (moved, _) = store.image(key(2, 0.1, call())).unwrap();
        assert!(Arc::ptr_eq(&first, &same));
        assert!(!Arc::ptr_eq(&first, &moved));
    }
}
