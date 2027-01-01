use super::fills::FillImage;
use loom_raster_3d::{Filter, Texture, WrapMode, metal};
use loom_runtime::display::{ShaderTexture, TextureFilter, TextureSource, TextureWrap};
use loom_shader_program::Detail;
use std::{array::from_fn, sync::{Arc, OnceLock}};

const MAX_SIDE: usize = 2048;
const MAX_PIXELS: usize = 1 << 20;

type Color = [f32; 4];

#[derive(Debug)]
struct Level {
    columns: usize,
    rows: usize,
    colors: Arc<[[u8; 4]]>,
    texture: OnceLock<Option<Texture>>,
}

impl Level {
    fn smaller(&self) -> Option<Self> {
        if self.columns.max(self.rows) == 1 {
            return None;
        }
        let [columns, rows] = [self.columns, self.rows].map(|side| (side / 2).max(1));
        let across = halves(self.columns, columns);
        let mut lines: Vec<Color> = Vec::with_capacity(columns * self.rows);
        for row in self.colors.chunks_exact(self.columns) {
            lines.extend(across.iter().map(|(first, weights)| -> Color {
                from_fn(|i| weights.iter().zip(&row[*first..]).map(|(weight, color)| weight * f32::from(color[i])).sum())
            }));
        }
        let mut colors = Vec::with_capacity(columns * rows);
        for (first, weights) in halves(self.rows, rows) {
            let lines = &lines[first * columns..];
            colors.extend((0..columns).map(|x| -> [u8; 4] {
                from_fn(|i| {
                    let column = lines[x..].iter().step_by(columns);
                    let value: f32 = weights.iter().zip(column).map(|(weight, line)| weight * line[i]).sum();
                    if value < 0.5 { 0 } else { (value + 0.5) as u8 }
                })
            }));
        }
        Some(Self { columns, rows, colors: colors.into(), texture: OnceLock::new() })
    }
}

fn halves(from: usize, to: usize) -> Vec<(usize, Vec<f32>)> {
    if from == to {
        return (0..to).map(|at| (at, vec![1.])).collect();
    }
    let step = from as f32 / to as f32;
    (0..to)
        .map(|at| {
            let (start, end) = (at as f32 * step, (at + 1) as f32 * step);
            let first = (start as usize).min(from - 1);
            let last = (end.ceil() as usize).clamp(first + 1, from);
            let covered = (first..last).map(|i| (end.min((i + 1) as f32) - start.max(i as f32)).max(0.));
            let sum: f32 = covered.clone().sum();
            (first, covered.map(|part| part / sum).collect())
        })
        .collect()
}

#[derive(Clone, Debug)]
pub struct FillPicture(Arc<[Level]>);

impl PartialEq for FillPicture {
    fn eq(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.0, &other.0)
    }
}

impl FillPicture {
    pub fn asked(size: [f64; 2], magnitude: f64) -> [f64; 2] {
        let [across, down] = size.map(|side| (side * magnitude).ceil().max(1.));
        let pixels = ((MAX_PIXELS - 4096) as f64 / (across * down)).min(1.).sqrt();
        let fit = pixels.min(MAX_SIDE as f64 / across.max(down));
        size.map(|side| side * fit)
    }

    pub fn fits(columns: usize, rows: usize) -> bool {
        let sides = 1..=MAX_SIDE;
        sides.contains(&columns) && sides.contains(&rows) && columns * rows <= MAX_PIXELS
    }

    pub fn new(columns: usize, rows: usize, rgba: &[u8], is_reduced: bool) -> Option<Self> {
        if !Self::fits(columns, rows) || rgba.len() != columns * rows * 4 {
            return None;
        }
        let mut levels = vec![Level { columns, rows, colors: rgba.as_chunks::<4>().0.into(), texture: OnceLock::new() }];
        while is_reduced && let Some(next) = levels.last().and_then(Level::smaller) {
            levels.push(next);
        }
        Some(Self(levels.into()))
    }

    pub fn bytes(&self) -> usize {
        self.0.iter().map(|level| level.colors.len() * 4).sum()
    }

    pub fn levels(&self) -> impl Iterator<Item = (usize, usize, Arc<[[u8; 4]]>)> + '_ {
        self.0.iter().map(|level| (level.columns, level.rows, level.colors.clone()))
    }

    fn texture(&self) -> Option<&Texture> {
        let levels = || self.0.iter().map(|level| ([level.columns, level.rows], level.colors.as_flattened().to_vec()));
        self.0[0].texture.get_or_init(|| Texture::levelled(levels()).ok()).as_ref()
    }

    pub(super) fn is_reduced(&self) -> bool {
        self.0.len() > 1
    }

    fn level(&self, detail: Detail) -> f32 {
        let level = match detail {
            _ if !self.is_reduced() => 0.,
            Detail::Level(level) => level,
            Detail::Step { across, down } => {
                let sides = [self.0[0].columns as f32, self.0[0].rows as f32];
                let length = |step: [f32; 2]| (step[0] * sides[0]).powi(2) + (step[1] * sides[1]).powi(2);
                0.5 * length(across).max(length(down)).log2()
            }
        };
        level.max(0.).min((self.0.len() - 1) as f32)
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct FillPictures {
    pub shown: [Option<FillPicture>; 2],
    pub is_moving: bool,
}

fn turn(wrap: TextureWrap, v: f32) -> f32 {
    match wrap {
        TextureWrap::Clamp | TextureWrap::Zero => v.clamp(-1., 2.),
        TextureWrap::Repeat => v - v.floor(),
        TextureWrap::Mirror => v - 2. * (v / 2.).floor(),
    }
}

fn place(wrap: TextureWrap, at: i32, side: i32) -> Option<usize> {
    let at = match wrap {
        TextureWrap::Clamp => at.clamp(0, side - 1),
        TextureWrap::Repeat => at.rem_euclid(side),
        TextureWrap::Mirror => {
            let at = at.rem_euclid(2 * side);
            at.min(2 * side - 1 - at)
        }
        TextureWrap::Zero => (0..side).contains(&at).then_some(at)?,
    };
    Some(at as usize)
}

fn filtered(
    wrap: TextureWrap,
    filter: TextureFilter,
    [columns, rows]: [usize; 2],
    uv: [f32; 2],
    texel: impl Fn(Option<usize>) -> Color,
) -> Color {
    let at = |x: i32, y: i32| {
        let place = place(wrap, x, columns as i32).zip(place(wrap, y, rows as i32));
        texel(place.map(|(x, y)| y * columns + x))
    };
    let [x, y] = [turn(wrap, uv[0]) * columns as f32, turn(wrap, uv[1]) * rows as f32];
    if filter == TextureFilter::Nearest {
        return at(x.floor() as i32, y.floor() as i32);
    }
    let (x, y) = (x - 0.5, y - 0.5);
    let (left, top) = (x.floor(), y.floor());
    let row = |y: i32| blended(at(left as i32, y), at(left as i32 + 1, y), x - left);
    blended(row(top as i32), row(top as i32 + 1), y - top)
}

fn blended(a: Color, b: Color, part: f32) -> Color {
    from_fn(|i| a[i] + (b[i] - a[i]) * part)
}

pub(super) fn sample_rgba(columns: usize, rows: usize, rgba: &[u8], uv: [f32; 2]) -> Color {
    if !uv.iter().all(|v| v.is_finite()) || columns == 0 || rows == 0 || rgba.len() < columns * rows * 4 {
        return [0.; 4];
    }
    filtered(TextureWrap::Clamp, TextureFilter::Linear, [columns, rows], uv, |at| {
        at.map_or([0.; 4], |at| {
            let i = at * 4;
            [0, 1, 2, 3].map(|c| f32::from(rgba[i + c]) / 255.)
        })
    })
}

pub(super) fn sample_layer(image: &FillImage, at: [f32; 2], size: [f32; 2]) -> Color {
    let density = [image.width as f32 / size[0], image.height as f32 / size[1]];
    let [x, y] = from_fn(|i| at[i] * density[i] - 0.5);
    if !(x > -1. && y > -1. && x < image.width as f32 && y < image.height as f32) {
        return [0.; 4];
    }
    let (left, top) = ((x + 1.) as i32 - 1, (y + 1.) as i32 - 1);
    let (right, bottom) = (x - left as f32, y - top as f32);
    let (above, below) = ((1. - bottom) / 255., bottom / 255.);
    let texel = |x: i32, y: i32| {
        let place = place(TextureWrap::Zero, x, image.width as i32).zip(place(TextureWrap::Zero, y, image.height as i32));
        place.map_or([0; 4], |(x, y)| image.pixels.as_chunks::<4>().0[y * image.width + x])
    };
    let mut color = [0.; 4];
    for (pixel, share) in [
        (texel(left, top), (1. - right) * above),
        (texel(left + 1, top), right * above),
        (texel(left, top + 1), (1. - right) * below),
        (texel(left + 1, top + 1), right * below),
    ] {
        for (sum, v) in color.iter_mut().zip(pixel) {
            *sum += f32::from(v) * share;
        }
    }
    color
}

pub(crate) fn bound(texture: &ShaderTexture, numbers: Option<&metal::Numbers>, picture: Option<&FillPicture>) -> Option<metal::Bound> {
    let image = match numbers {
        Some(numbers) => metal::Resource::Numbers(numbers.clone()),
        None => metal::Resource::Texture(picture?.texture()?.clone()),
    };
    let wrap = match texture.wrap {
        TextureWrap::Clamp => WrapMode::Clamp,
        TextureWrap::Repeat => WrapMode::Repeat,
        TextureWrap::Mirror => WrapMode::Mirror,
        TextureWrap::Zero => WrapMode::Zero,
    };
    let filter = match texture.filter {
        TextureFilter::Nearest => Filter::Nearest,
        TextureFilter::Linear => Filter::Linear,
        TextureFilter::Trilinear => Filter::Trilinear,
    };
    Some(metal::Bound { image, sampler: metal::Sampler::map(wrap, filter) })
}

pub(crate) fn sample(texture: Option<&ShaderTexture>, picture: Option<&FillPicture>, uv: [f32; 2], detail: Detail) -> Color {
    let Some(texture) = texture.filter(|_| uv.iter().all(|v| v.is_finite())) else { return [0.; 4] };
    match &texture.source {
        TextureSource::Numbers { width, height, values } if *width > 0 && *height > 0 => {
            let number = |at: Option<usize>| at.and_then(|at| values.get(at).copied()).unwrap_or(0.);
            filtered(texture.wrap, texture.filter, [*width as usize, *height as usize], uv, |at| [number(at), 0., 0., 1.])
        }
        TextureSource::Numbers { .. } => [0.; 4],
        TextureSource::Element(_) | TextureSource::Asset(_) => {
            let Some(picture) = picture else { return [0.; 4] };
            let sampled = |level: &Level| {
                let color = |at: Option<usize>| at.map_or([0.; 4], |at| level.colors[at].map(|v| f32::from(v) / 255.));
                filtered(texture.wrap, texture.filter, [level.columns, level.rows], uv, color)
            };
            let level = picture.level(detail);
            let (whole, part) = (level as usize, level.fract());
            let near = sampled(&picture.0[whole]);
            if part == 0. { near } else { blended(near, sampled(&picture.0[whole + 1]), part) }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn element(wrap: TextureWrap, filter: TextureFilter) -> ShaderTexture {
        ShaderTexture { source: TextureSource::Element("base".into()), grid: None, wrap, filter }
    }

    #[test]
    fn a_reduced_picture_halves_its_sides_and_blends_two_levels() {
        let rgba: Vec<u8> = [[255, 0, 0, 255], [0, 0, 0, 0], [0, 255, 0, 255]].concat();
        let picture = FillPicture::new(3, 1, &rgba, true).unwrap();
        assert_eq!(picture.0.iter().map(|level| [level.columns, level.rows]).collect::<Vec<_>>(), [[3, 1], [1, 1]]);
        assert_eq!(&*picture.0[1].colors, [[85, 85, 0, 170]]);
        assert_eq!(picture.bytes(), 16);
        let texture = element(TextureWrap::Clamp, TextureFilter::Trilinear);
        let at = |detail| sample(Some(&texture), Some(&picture), [0., 0.5], detail);
        assert_eq!(at(Detail::Level(0.)), [1., 0., 0., 1.]);
        assert_eq!(at(Detail::Level(0.5))[0], (255. + 85.) / 510.);
        assert_eq!(at(Detail::Level(9.)), [85, 85, 0, 170].map(|v: u8| f32::from(v) / 255.));
        assert_eq!(at(Detail::Step { across: [2. / 3., 0.], down: [0.; 2] }), at(Detail::Level(1.)));
        assert_eq!(at(Detail::Step { across: [0.1, 0.], down: [0.; 2] }), at(Detail::Level(0.)));
    }

    #[test]
    fn a_picture_is_asked_for_in_points_and_never_larger_than_a_texture() {
        assert_eq!(FillPicture::asked([64., 40.], 2.), [64., 40.]);
        assert_eq!(FillPicture::asked([0.2, 0.1], 1.), [0.2, 0.1]);
        assert_eq!(FillPicture::asked([4096., 10.], 1.), [2048., 5.]);
        let [width, height] = FillPicture::asked([2000., 1000.], 2.);
        assert_eq!(width, 2000. * (1_044_480_f64 / 8_000_000.).sqrt());
        assert!(FillPicture::fits((width * 2.).ceil() as usize, (height * 2.).ceil() as usize));
    }

    #[test]
    fn a_picture_is_clear_outside_its_edges_only_with_a_zero_wrap() {
        let picture = FillPicture::new(1, 1, &[255, 255, 255, 255], false).unwrap();
        let at = |wrap, uv| sample(Some(&element(wrap, TextureFilter::Linear)), Some(&picture), uv, Detail::Level(3.));
        assert_eq!(at(TextureWrap::Zero, [0.5, 0.5]), [1.; 4]);
        assert_eq!(at(TextureWrap::Zero, [1., 0.5]), [0.5; 4]);
        assert_eq!(at(TextureWrap::Zero, [2., 0.5]), [0.; 4]);
        assert_eq!(at(TextureWrap::Clamp, [2., 0.5]), [1.; 4]);
        assert_eq!(at(TextureWrap::Clamp, [f32::NAN, 0.5]), [0.; 4]);
        assert_eq!(sample(Some(&element(TextureWrap::Clamp, TextureFilter::Linear)), None, [0.5; 2], Detail::Level(0.)), [0.; 4]);
        assert!(FillPicture::new(2049, 1, &[0; 2049 * 4], false).is_none());
        assert!(FillPicture::new(2, 1, &[0; 4], false).is_none());
    }
}
