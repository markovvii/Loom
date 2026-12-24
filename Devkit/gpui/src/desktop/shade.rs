use super::{
    passes,
    shader::{Arguments, Color, mix, number, positive, premultiplied},
    silhouette,
};
use std::{array::from_fn, f32::consts::TAU};

const WHITE: Color = [1.; 4];
const CLEAR: Color = [0.; 4];
const GRAY: [f32; 3] = [0.2126, 0.7152, 0.0722];
const RINGS: usize = 3;
const RAYS: usize = 12;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Kind {
    Grayscale,
    Tint,
    Shimmer,
    Noise,
    Wave,
    Ripple,
    Pixellate,
    Mosaic,
    Glow,
    Silhouette,
    Identity,
    Scatter,
}

impl Kind {
    pub fn new(index: u32) -> Option<Self> {
        use Kind::*;
        [Grayscale, Tint, Shimmer, Noise, Wave, Ripple, Pixellate, Mosaic, Glow, Silhouette, Identity, Scatter].get(index as usize).copied()
    }
}

pub struct Shade<'a> {
    pub kind: Kind,
    pub time: f32,
    pub size: [f32; 2],
    pub arguments: Arguments,
    pub starts: &'a [f32],
    pub columns: usize,
    pub passes: &'a [f32],
}

pub struct Content<'a> {
    pub pixels: &'a [[u8; 4]],
    pub columns: usize,
    pub rows: usize,
    pub origin: [f32; 2],
    pub density: [f32; 2],
}

fn floor(v: f32) -> f32 {
    let whole = v as i32 as f32;
    if whole > v { whole - 1. } else { whole }
}

fn random(x: f32, y: f32) -> f32 {
    let v = (x * 12.9898 + y * 78.233).sin() * 43_758.547;
    v - floor(v)
}

fn length([x, y]: [f32; 2]) -> f32 {
    (x * x + y * y).sqrt()
}

fn smoothstep(from: f32, to: f32, x: f32) -> f32 {
    let t = ((x - from) / (to - from)).clamp(0., 1.);
    t * t * (3. - 2. * t)
}

fn scatter_hash(n: u32) -> f32 {
    let n = (n << 13) ^ n;
    let n = n.wrapping_mul(n.wrapping_mul(n).wrapping_mul(15731).wrapping_add(789_221)).wrapping_add(1_376_312_589);
    (n & 0x7fff_ffff) as f32 / 0x7fff_ffff as f32
}

fn scatter_noise(x: f32, salt: u32) -> f32 {
    let cell = floor(x);
    let f = x - cell;
    let i = (cell as i32).wrapping_add(4096) as u32;
    let (a, b) = (scatter_hash(i.wrapping_mul(7).wrapping_add(salt)), scatter_hash(i.wrapping_add(1).wrapping_mul(7).wrapping_add(salt)));
    a + (b - a) * (f * f * (3. - 2. * f))
}

struct Piece {
    center: [f32; 2],
    scale: f32,
    alpha: f32,
    glow: f32,
}

struct Scatter {
    grid: [u32; 2],
    block: f32,
    salt: u32,
    time: f32,
    size: [f32; 2],
    arguments: Arguments,
}

impl Scatter {
    fn piece(&self, index: u32) -> Option<Piece> {
        let a = &self.arguments;
        let cell = [(index % self.grid[0]) as f32, (index / self.grid[0]) as f32];
        let origin = cell.map(|v| v * self.block);
        let n: [f32; 2] = from_fn(|i| (cell[i] + 0.5) / self.grid[i] as f32);
        let key = index.wrapping_mul(8).wrapping_add(self.salt);
        let r: [f32; 6] = from_fn(|i| scatter_hash(key.wrapping_add(i as u32)));
        let speck = scatter_hash(key.wrapping_add(6)) >= 1. - a[7][0];
        let (sweep, ragged, jitter, sway) = (a[1][0].max(0.), a[1][1].max(0.), a[1][2].max(0.), a[1][3]);
        let (kick, floor_share) = (a[3][0], a[3][1].clamp(0., 1.));
        let (spread, drag) = (a[4][2].clamp(0., 2.), a[4][3].max(0.));
        let low = positive(a[5][0], 0.5);
        let (high, fade_from, ramp) = (a[5][1].max(low), a[5][2].clamp(0., 0.99), a[5][3].max(0.));
        let (scale_from, scale_to, glow_amount, glow_until) = (positive(a[6][0], 1.), positive(a[6][1], 1.), a[6][2], positive(a[6][3], 1.));
        let (front, wave, wind, bias) = if a[2][2] > 0. {
            let middle = [a[2][0], a[2][1]];
            let rel: [f32; 2] = from_fn(|i| (cell[i] + 0.5) * self.block - middle[i]);
            let [w, h] = self.size;
            let far = [[0., 0.], [w, 0.], [0., h], [w, h]].iter().map(|corner| length([middle[0] - corner[0], middle[1] - corner[1]])).fold(0., f32::max);
            let distance = length(rel);
            let outward = if distance > 0.001 { rel.map(|v| v / distance) } else { [0., 1.] };
            let turn = rel[1].atan2(rel[0]) / TAU + 0.5;
            let front = distance / far.max(1.);
            let wave = scatter_noise(turn * 11., self.salt.wrapping_add(41)) * 0.6 + scatter_noise(turn * 37. + front * 4., self.salt.wrapping_add(53)) * 0.4 - 0.5;
            (front, wave, outward.map(|v| v * a[4][0]), outward.map(|v| v * a[3][2]))
        } else {
            let given = length([a[2][0], a[2][1]]);
            let direction = if given > 0. { [a[2][0] / given, a[2][1] / given] } else { [1., 0.] };
            let front = (((n[0] - 0.5) * direction[0] + (n[1] - 0.5) * direction[1]) / (0.5 * (direction[0].abs() + direction[1].abs())) + 1.) * 0.5;
            let (across, along) = (1. - front, n[0] * direction[1].abs() + n[1] * direction[0].abs());
            let wave = scatter_noise((along + across * 0.35) * 5., self.salt.wrapping_add(11)) * 0.65 + scatter_noise(along * 19. - across * 3., self.salt.wrapping_add(29)) * 0.35 - 0.5;
            (front, wave, [a[4][0], a[4][1]], [a[3][2], a[3][3]])
        };
        let moment = ((0.64 * front + ragged * (wave + 0.5) + jitter * r[0]) / (0.64 + ragged + jitter)).clamp(0., 1.);
        let age = self.time - sweep * moment;
        let own = if age <= 0. { 0. } else if ramp > 0. && age < ramp { age * age / (2. * ramp) } else { age - ramp * 0.5 };
        let mut center = origin.map(|v| v + 0.5 * self.block);
        if own > 0. && speck {
            let progress = own / (a[7][1].max(0.001) * (0.7 + 0.6 * r[1]));
            if progress >= 1. {
                return None;
            }
            let pull = length(wind);
            if pull > 0. {
                for i in 0..2 {
                    center[i] += wind[i] / pull * 4. * progress * progress;
                }
            }
            return Some(Piece { center, scale: 1. - progress * progress, alpha: 1. - progress, glow: (1. - progress) * glow_amount * 0.55 });
        }
        if own <= 0. {
            return Some(Piece { center, scale: 1., alpha: 1., glow: 0. });
        }
        let progress = own / (low + (high - low) * r[1]);
        if progress >= 1. {
            return None;
        }
        let (sin, cos) = (r[2] * TAU).sin_cos();
        let strength = kick * (floor_share + (1. - floor_share) * r[3]);
        let push = [cos * strength + bias[0] * kick, sin * strength + bias[1] * kick];
        let pull = wind.map(|v| v * (1. - spread * 0.5 + spread * r[4]));
        let swing = sway * progress * progress;
        let swing = [(own * 5.3 + r[5] * TAU).sin() * swing, (own * 4.1 + r[1] * TAU).cos() * swing];
        for i in 0..2 {
            center[i] += swing[i] + if drag > 0.0001 {
                let terminal = pull[i] / drag;
                terminal * own + (push[i] - terminal) * ((1. - (-drag * own).exp()) / drag)
            } else {
                push[i] * own + 0.5 * pull[i] * own * own
            };
        }
        let scale = scale_from + (scale_to - scale_from) * smoothstep(0., 1., progress);
        Some(Piece { center, scale, alpha: 1. - smoothstep(fade_from, 1., progress), glow: (1. - smoothstep(0., glow_until, progress)) * glow_amount })
    }
}

fn lit([r, g, b, a]: Color, change: impl Fn(usize) -> f32) -> Color {
    let channels = [r, g, b];
    let [r, g, b] = from_fn(|i| (channels[i] + change(i)).max(0.).min(a));
    [r, g, b, a]
}

impl Content<'_> {
    fn texel(&self, x: i32, y: i32) -> Color {
        let inside = x >= 0 && y >= 0 && (x as usize) < self.columns;
        let pixel = if inside { self.pixels.get(y as usize * self.columns + x as usize) } else { None };
        pixel.map_or(CLEAR, |pixel| pixel.map(f32::from))
    }

    fn sample(&self, position: [f32; 2]) -> Color {
        let x = position[0] * self.density[0] + self.origin[0] - 0.5;
        let y = position[1] * self.density[1] + self.origin[1] - 0.5;
        if !(x > -1. && y > -1. && x < self.columns as f32 && y < self.rows as f32) {
            return CLEAR;
        }
        let (left, top) = ((x + 1.) as i32 - 1, (y + 1.) as i32 - 1);
        let (right, bottom) = (x - left as f32, y - top as f32);
        let (above, below) = ((1. - bottom) / 255., bottom / 255.);
        let mut color = CLEAR;
        for (pixel, share) in [
            (self.texel(left, top), (1. - right) * above),
            (self.texel(left + 1, top), right * above),
            (self.texel(left, top + 1), (1. - right) * below),
            (self.texel(left + 1, top + 1), right * below),
        ] {
            for (sum, v) in color.iter_mut().zip(pixel) {
                *sum += v * share;
            }
        }
        color
    }

    fn each(&self, color: impl Fn([f32; 2], Color) -> Color) -> Vec<u8> {
        let point = |index: usize, axis: usize| (index as f32 + 0.5 - self.origin[axis]) / self.density[axis];
        let mut out = vec![0; self.pixels.len() * 4];
        let rows = out.as_chunks_mut::<4>().0.chunks_exact_mut(self.columns);
        for (y, (out, row)) in rows.zip(self.pixels.chunks_exact(self.columns)).enumerate() {
            for (x, (out, pixel)) in out.iter_mut().zip(row).enumerate() {
                let [r, g, b, a] = color([point(x, 0), point(y, 1)], pixel.map(|v| f32::from(v) / 255.)).map(|v| (v * 255. + 0.5) as u8);
                *out = [r.min(a), g.min(a), b.min(a), a];
            }
        }
        out
    }
}

impl Shade<'_> {
    fn number(&self, index: usize, fallback: f32) -> f32 {
        number(self.arguments[index][0], fallback)
    }

    fn tick(&self) -> f32 {
        (self.time * 24.).floor()
    }

    pub fn sign(&self, key: &mut Vec<u32>) {
        let time = if self.kind == Kind::Noise { self.tick() } else { self.time };
        key.extend([self.kind as u32, time.to_bits(), self.columns as u32, self.starts.len() as u32, self.passes.len() as u32]);
        key.extend(self.size.iter().chain(self.arguments.as_flattened()).chain(self.starts).chain(self.passes).map(|v| v.to_bits()));
    }

    pub fn moves(&self) -> bool {
        self.time != 0.
    }

    pub fn moves_in_steps(&self) -> bool {
        self.moves() && self.kind == Kind::Noise
    }

    pub fn finest(&self) -> f32 {
        let blurred = passes::finest(&passes::read(self.passes), self.kind != Kind::Identity);
        match self.kind {
            Kind::Silhouette => silhouette::finest(&self.arguments),
            _ => blurred,
        }
    }

    pub fn draw(&self, content: &Content<'_>) -> Option<Vec<u8>> {
        let usable = content.columns > 0 && content.pixels.len() == content.columns * content.rows;
        if !usable || !content.density.iter().chain(&self.size).all(|v| v.is_finite() && *v > 0.) || !content.origin.iter().all(|v| v.is_finite()) {
            return None;
        }
        let shaded = match self.kind {
            Kind::Grayscale => {
                let amount = self.arguments[0][0].clamp(0., 1.);
                content.each(|_, [r, g, b, a]| {
                    let gray = r * GRAY[0] + g * GRAY[1] + b * GRAY[2];
                    mix([r, g, b, a], [gray, gray, gray, a], amount)
                })
            }
            Kind::Tint => {
                let ([r, g, b, _], amount) = (premultiplied(self.arguments[0], CLEAR), self.number(1, 1.).clamp(0., 1.));
                content.each(|_, color| mix(color, [r * color[3], g * color[3], b * color[3], color[3]], amount))
            }
            Kind::Shimmer => self.shimmer(content),
            Kind::Noise => {
                let (amount, tick) = (self.number(0, 0.08).clamp(0., 1.), self.tick());
                content.each(|position, color| {
                    let [x, y]: [f32; 2] = from_fn(|i| floor(position[i] * content.density[i]) + tick);
                    let grain = (random(x, y) - 0.5) * amount * color[3];
                    lit(color, |_| grain)
                })
            }
            Kind::Wave if content.pixels.len() == 1 => self.wave_pixel(content),
            Kind::Wave if content.rows >= 2 => self.wave_columns(content),
            Kind::Wave => {
                let (height, length, speed) = (self.number(0, 4.), self.number(1, 40.), self.number(2, 2.));
                content.each(|[x, y], _| content.sample([x, y + (x / length * TAU + self.time * speed).sin() * height]))
            }
            Kind::Ripple => self.ripple(content),
            Kind::Pixellate if content.pixels.len() == 1 => {
                let cell = self.number(0, 6.);
                let position = from_fn(|axis| (0.5 - content.origin[axis]) / content.density[axis]);
                let [r, g, b, a] = content.sample(position.map(|v| (floor(v / cell) + 0.5) * cell)).map(|v| (v * 255. + 0.5) as u8);
                vec![r.min(a), g.min(a), b.min(a), a]
            }
            Kind::Pixellate => {
                let cell = self.number(0, 6.);
                if content.columns >= 4 && content.rows >= 4 && cell.is_finite() && cell > 0.
                    && content.density.iter().all(|density| cell * density >= 3.)
                {
                    Self::pixellate_blocks(content, cell)
                } else {
                    content.each(|position, _| content.sample(position.map(|v| (floor(v / cell) + 0.5) * cell)))
                }
            }
            Kind::Mosaic => self.mosaic(content),
            Kind::Glow => self.glow(content),
            Kind::Silhouette => silhouette::draw(content, &self.arguments),
            Kind::Identity => content.pixels.as_flattened().to_vec(),
            Kind::Scatter => self.scatter(content),
        };
        let passes = passes::read(self.passes);
        if passes.is_empty() {
            return Some(shaded);
        }
        Some(passes::draw(shaded.as_chunks().0, content.columns, content.origin, content.density, self.size, &passes))
    }

    fn wave_pixel(&self, content: &Content<'_>) -> Vec<u8> {
        let (height, length, speed) = (self.number(0, 4.), self.number(1, 40.), self.number(2, 2.));
        let [x, y] = from_fn(|axis| (0.5 - content.origin[axis]) / content.density[axis]);
        let y = y + (x / length * TAU + self.time * speed).sin() * height;
        let [r, g, b, a] = content.sample([x, y]).map(|v| (v * 255. + 0.5) as u8);
        vec![r.min(a), g.min(a), b.min(a), a]
    }

    fn wave_columns(&self, content: &Content<'_>) -> Vec<u8> {
        let (height, length, speed) = (self.number(0, 4.), self.number(1, 40.), self.number(2, 2.));
        let column = |x: usize| {
            let x = (x as f32 + 0.5 - content.origin[0]) / content.density[0];
            (x, (x / length * TAU + self.time * speed).sin() * height)
        };
        let mut local = [(0., 0.); 64];
        let heap;
        let columns = if content.columns <= local.len() {
            let columns = &mut local[..content.columns];
            for (x, value) in columns.iter_mut().enumerate() {
                *value = column(x);
            }
            &*columns
        } else {
            heap = (0..content.columns).map(column).collect::<Vec<_>>();
            &heap
        };
        let mut out = vec![0; content.pixels.len() * 4];
        for (y, row) in out.as_chunks_mut::<4>().0.chunks_exact_mut(content.columns).enumerate() {
            let y = (y as f32 + 0.5 - content.origin[1]) / content.density[1];
            for (pixel, &(x, dy)) in row.iter_mut().zip(columns) {
                let [r, g, b, a] = content.sample([x, y + dy]).map(|v| (v * 255. + 0.5) as u8);
                *pixel = [r.min(a), g.min(a), b.min(a), a];
            }
        }
        out
    }

    #[inline(never)]
    fn pixellate_blocks(content: &Content<'_>, cell: f32) -> Vec<u8> {
        let center = |v: f32| (floor(v / cell) + 0.5) * cell;
        let at = |index: usize, axis: usize| center((index as f32 + 0.5 - content.origin[axis]) / content.density[axis]);
        let mut out = vec![0; content.pixels.len() * 4];
        let pixels = out.as_chunks_mut::<4>().0;
        let mut previous = None;
        for row in 0..content.rows {
            let y = at(row, 1);
            let start = row * content.columns;
            if previous == Some(y.to_bits()) {
                pixels.copy_within(start - content.columns..start, start);
            } else {
                let line = &mut pixels[start..start + content.columns];
                let mut from = 0;
                while from < line.len() {
                    let x = at(from, 0);
                    let mut to = from + 1;
                    while to < line.len() && at(to, 0).to_bits() == x.to_bits() {
                        to += 1;
                    }
                    let [r, g, b, a] = content.sample([x, y]).map(|v| (v * 255. + 0.5) as u8);
                    line[from..to].fill([r.min(a), g.min(a), b.min(a), a]);
                    from = to;
                }
                previous = Some(y.to_bits());
            }
        }
        out
    }

    fn shimmer(&self, content: &Content<'_>) -> Vec<u8> {
        const SLANT: f32 = 0.3;
        let (light, width, period) = (premultiplied(self.arguments[0], WHITE), self.number(1, 0.35), self.number(2, 1.6));
        let span = (self.size[0] + self.size[1] * SLANT).max(1.);
        let turn = self.time / period;
        let band = (turn - turn.floor()) * (1. + 2. * width) - width;
        content.each(|[x, y], color| {
            let far = (((x + y * SLANT) / span - band).abs() / width).clamp(0., 1.);
            let share = (1. - far * far * (3. - 2. * far)) * 0.6 * color[3];
            lit(color, |i| light[i] * share)
        })
    }

    fn ripple(&self, content: &Content<'_>) -> Vec<u8> {
        let [x, y, given, _] = self.arguments[0];
        let origin = if given > 0. { [x, y] } else { self.size.map(|v| v / 2.) };
        let (height, frequency, decay) = (self.number(1, 12.), self.number(2, 15.), self.number(3, 8.));
        let (speed, elapsed) = (self.number(4, 1200.), self.time % self.number(5, 1.2));
        content.each(|position, color| {
            let away: [f32; 2] = from_fn(|i| position[i] - origin[i]);
            let far = length(away);
            let t = elapsed - far / speed;
            if t <= 0. {
                return color;
            }
            let rise = (frequency * t).sin() * (-decay * t).exp();
            let push = if far > 0. { height * rise / far } else { 0. };
            let color = content.sample(from_fn(|i| position[i] + away[i] * push));
            lit(color, |_| 0.3 * rise * color[3])
        })
    }

    fn mosaic(&self, content: &Content<'_>) -> Vec<u8> {
        let grid: [f32; 2] = from_fn(|i| self.arguments[0][i].floor().max(1.));
        let (step, coarse, fine) = (self.number(1, 0.08), positive(self.arguments[2][0], 2.), positive(self.arguments[2][1], 4.));
        let cell: [f32; 2] = from_fn(|i| self.size[i] / grid[i]);
        let rows = self.starts.len().checked_div(self.columns).unwrap_or(0);
        let width = content.columns;
        let point = |index: usize, axis: usize| (index as f32 + 0.5 - content.origin[axis]) / content.density[axis];
        let mut out = vec![0; content.pixels.len() * 4];
        let pixels = out.as_chunks_mut::<4>().0;
        let clamp = |[r, g, b, a]: [u8; 4]| [r.min(a), g.min(a), b.min(a), a];
        let reveal = |line: &mut [[u8; 4]], start: usize| {
            for (pixel, &source) in line.iter_mut().zip(&content.pixels[start..]) {
                *pixel = clamp(source);
            }
        };
        let at = |v: f32, i: usize, count: usize| {
            let index = floor(v / cell[i]).max(0.).min(grid[i] - 1.);
            (((index + 0.5) / grid[i] * count as f32) as usize).min(count - 1)
        };
        let stage = self.time / step;
        let mut runs = Vec::new();
        if rows == 0 {
            if stage < 0. {
                return out;
            }
            if stage >= 2. {
                reveal(pixels, 0);
                return out;
            }
            runs.push((0, width, 0));
        } else {
            let mut from = 0;
            let mut column = at(point(0, 0), 0, self.columns);
            for x in 1..width {
                let next = at(point(x, 0), 0, self.columns);
                if next != column {
                    runs.push((from, x, column));
                    from = x;
                    column = next;
                }
            }
            runs.push((from, width, column));
        }
        let center = |v: f32, i: usize, parts: f32| {
            let block = cell[i] / parts;
            let shift = self.arguments[3][i] * block;
            (floor((v - shift) / block) + 0.5) * block + shift
        };
        let mut centers: [Option<Vec<f32>>; 2] = [None, None];
        let mut previous: Option<(usize, [u32; 2])> = None;
        for y in 0..content.rows {
            let py = point(y, 1);
            let row = if rows == 0 { 0 } else { at(py, 1, rows) };
            let cy = [coarse, fine].map(|parts| center(py, 1, parts));
            for &(from, to, column) in &runs {
                let stage = if rows == 0 { stage } else { (self.time - self.starts[row * self.columns + column]) / step };
                if stage < 0. {
                    continue;
                }
                let start = y * width + from;
                let end = y * width + to;
                if stage >= 2. {
                    reveal(&mut pixels[start..end], start);
                    continue;
                }
                let kind = if stage < 1. { 0 } else { 1 };
                if let Some((last, ys)) = previous && last == row && ys[kind] == cy[kind].to_bits() {
                    pixels.copy_within(start - width..end - width, start);
                } else {
                    let xs = centers[kind].get_or_insert_with(|| {
                        let parts = [coarse, fine][kind];
                        (0..width).map(|x| center(point(x, 0), 0, parts)).collect()
                    });
                    let mut offset = start;
                    for span in xs[from..to].chunk_by(|a, b| a.to_bits() == b.to_bits()) {
                        let sample = content.sample([span[0], cy[kind]]).map(|v| (v * 255. + 0.5) as u8);
                        pixels[offset..offset + span.len()].fill(clamp(sample));
                        offset += span.len();
                    }
                }
            }
            previous = Some((row, cy.map(f32::to_bits)));
        }
        out
    }

    fn scatter(&self, content: &Content<'_>) -> Vec<u8> {
        let mut sum = vec![CLEAR; content.pixels.len()];
        let &[columns, rows, block, ..] = self.starts else { return vec![0; content.pixels.len() * 4] };
        let (columns, rows) = (columns.max(0.).min(4096. * 4096.) as u32, rows.max(0.).min(4096. * 4096.) as u32);
        let count = columns.saturating_mul(rows);
        if count == 0 || count > 1 << 22 || !(block > 0. && block.is_finite()) {
            return vec![0; content.pixels.len() * 4];
        }
        let given = self.arguments[0][1];
        let salt = if given != 0. { given.max(0.) as u32 } else { columns.wrapping_mul(257).wrapping_add(rows.wrapping_mul(131)) % 60_000 };
        let scatter = Scatter { grid: [columns, rows], block, salt, time: self.time, size: self.size, arguments: self.arguments };
        let pixels = [content.columns as f32, content.rows as f32];
        for index in 0..count {
            let origin = [(index % columns) as f32 * block, (index / columns) as f32 * block];
            let empty = [[0.5, 0.5], [0.25, 0.25], [0.75, 0.25], [0.25, 0.75], [0.75, 0.75]].iter().all(|at| content.sample([origin[0] + at[0] * block, origin[1] + at[1] * block])[3] <= 0.);
            let Some(piece) = (!empty).then(|| scatter.piece(index)).flatten() else { continue };
            let half = block * piece.scale * 0.5;
            if !(half > 0.) || piece.alpha <= 0. {
                continue;
            }
            let span = |axis: usize| {
                let edge = |v: f32| (v * content.density[axis] + content.origin[axis]).round().clamp(0., pixels[axis]);
                let (from, to) = (edge(piece.center[axis] - half), edge(piece.center[axis] + half));
                (from as usize, (to.max(from + 1.)).min(pixels[axis]) as usize)
            };
            let ((left, right), (top, bottom)) = (span(0), span(1));
            for y in top..bottom {
                let point_y = (y as f32 + 0.5 - content.origin[1]) / content.density[1];
                let source_y = origin[1] + ((point_y - piece.center[1] + half) / (2. * half)).clamp(0., 1.) * block;
                for x in left..right {
                    let point_x = (x as f32 + 0.5 - content.origin[0]) / content.density[0];
                    let source_x = origin[0] + ((point_x - piece.center[0] + half) / (2. * half)).clamp(0., 1.) * block;
                    let color = content.sample([source_x, source_y]);
                    let glow = piece.glow * color[3];
                    let color: Color = from_fn(|i| if i < 3 { (color[i] + glow).min(color[3]) * piece.alpha } else { color[3] * piece.alpha });
                    let under = &mut sum[y * content.columns + x];
                    *under = from_fn(|i| color[i] + under[i] * (1. - color[3]));
                }
            }
        }
        sum.iter().flat_map(|color| {
            let [r, g, b, a] = color.map(|v| (v.clamp(0., 1.) * 255. + 0.5) as u8);
            [r.min(a), g.min(a), b.min(a), a]
        }).collect()
    }

    fn glow(&self, content: &Content<'_>) -> Vec<u8> {
        let (light, radius, strength) = (premultiplied(self.arguments[0], WHITE), self.number(1, 6.).clamp(1., 24.), self.number(2, 0.8).clamp(0., 2.));
        let mut taps = Vec::with_capacity(RINGS * RAYS * 4);
        let mut total = 0.;
        for ring in 1..=RINGS {
            let (reach, weight) = (radius * ring as f32 / RINGS as f32, 1. - (ring - 1) as f32 * 0.3);
            for ray in 0..RAYS {
                let (sin, cos) = ((ray as f32 + ring as f32 * 0.5) * TAU / RAYS as f32).sin_cos();
                let (x, y) = (cos * reach * content.density[0], sin * reach * content.density[1]);
                let (left, top) = (floor(x), floor(y));
                let (across, down) = (x - left, y - top);
                for (dx, dy, share) in [(0, 0, (1. - across) * (1. - down)), (1, 0, across * (1. - down)), (0, 1, (1. - across) * down), (1, 1, across * down)] {
                    taps.push((left as isize + dx, top as isize + dy, share * weight));
                }
                total += weight;
            }
        }
        let alphas: Vec<_> = content.pixels.iter().map(|pixel| f32::from(pixel[3])).collect();
        let mut near = vec![0.; content.columns];
        let mut out = Vec::with_capacity(content.pixels.len() * 4);
        for (y, row) in content.pixels.chunks_exact(content.columns).enumerate() {
            near.fill(0.);
            for (dx, dy, share) in &taps {
                let Some(from) = y.checked_add_signed(*dy).filter(|from| *from < content.rows) else { continue };
                let source = &alphas[from * content.columns..][..content.columns];
                let (skip, start) = ((-dx).max(0) as usize, (*dx).max(0) as usize);
                for (sum, alpha) in near.iter_mut().skip(skip).zip(source.iter().skip(start)) {
                    *sum += alpha * share;
                }
            }
            for (pixel, near) in row.iter().zip(&near) {
                let halo = (near / total * strength * 1.5).min(255.) * (1. - f32::from(pixel[3]) / 255.);
                let [r, g, b, a]: [u8; 4] = from_fn(|i| (f32::from(pixel[i]) + light[i] * halo + 0.5) as u8);
                out.extend([r.min(a), g.min(a), b.min(a), a]);
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const RED: [u8; 4] = [200, 0, 0, 255];
    const BLUE: [u8; 4] = [0, 0, 200, 255];
    const EMPTY: [u8; 4] = [0; 4];

    fn arguments(given: &[[f32; 4]]) -> Arguments {
        from_fn(|i| given.get(i).copied().unwrap_or_default())
    }

    fn draw(kind: Kind, time: f32, given: &[[f32; 4]], starts: &[f32], side: usize, pixel: impl Fn(usize, usize) -> [u8; 4]) -> Vec<[u8; 4]> {
        let pixels: Vec<_> = (0..side * side).map(|i| pixel(i % side, i / side)).collect();
        let content = Content { pixels: &pixels, columns: side, rows: side, origin: [0.; 2], density: [1.; 2] };
        let shade = Shade { kind, time, size: [side as f32; 2], arguments: arguments(given), starts, columns: starts.len(), passes: &[] };
        shade.draw(&content).unwrap().as_chunks::<4>().0.to_vec()
    }

    #[test]
    fn color_effects_keep_the_coverage() {
        let half = |_, _| [100, 0, 0, 128];
        assert_eq!(draw(Kind::Grayscale, 0., &[[1., 0., 0., 0.]], &[], 2, half), [[21, 21, 21, 128]; 4]);
        assert_eq!(draw(Kind::Grayscale, 0., &[], &[], 2, half), [[100, 0, 0, 128]; 4]);
        assert_eq!(draw(Kind::Tint, 0., &[[0., 0., 1., 1.]], &[], 2, half), [[0, 0, 128, 128]; 4]);
        assert_eq!(draw(Kind::Tint, 0., &[[0., 0., 1., 1.], [0.5, 0., 0., 0.]], &[], 2, half), [[50, 0, 64, 128]; 4]);
        for pixel in draw(Kind::Noise, 0.3, &[[1., 0., 0., 0.]], &[], 16, half) {
            assert!(pixel[3] == 128 && pixel[..3].iter().all(|v| *v <= 128), "{pixel:?}");
        }
        assert_eq!(draw(Kind::Noise, 0.3, &[], &[], 8, |_, _| EMPTY), [EMPTY; 64]);
    }

    #[test]
    fn a_shimmer_crosses_the_view_and_leaves_it() {
        let bright = |time: f32| {
            let row = draw(Kind::Shimmer, time, &[[0.; 4], [0.2, 0., 0., 0.], [1., 0., 0., 0.]], &[], 40, |_, _| RED);
            (0..40).filter(|x| row[*x][1] > 60).collect::<Vec<_>>()
        };
        let (early, late) = (bright(0.4), bright(0.7));
        assert!(!early.is_empty() && !late.is_empty() && early[0] < late[0], "{early:?} {late:?}");
        assert!(bright(0.).is_empty());
        assert_eq!(bright(0.4), bright(5.4));
    }

    #[test]
    fn a_wave_moves_rows_and_shows_nothing_outside_the_content() {
        let given = [[4., 0., 0., 0.], [1e6, 0., 0., 0.], [1., 0., 0., 0.]];
        let row = |_, y| if y == 10 { RED } else { EMPTY };
        let shown = draw(Kind::Wave, TAU / 4., &given, &[], 20, row);
        assert_eq!((shown[6 * 20 + 5], shown[10 * 20 + 5]), (RED, EMPTY));
        let full = draw(Kind::Wave, TAU / 4., &given, &[], 20, |_, _| RED);
        assert_eq!((full[15 * 20 + 5], full[17 * 20 + 5]), (RED, EMPTY));
    }

    #[test]
    fn wave_columns_match_per_pixel_sampling() {
        let mut rng = 43u32;
        for (columns, rows) in [(1, 1), (1, 2), (3, 5), (8, 8), (12, 17), (63, 2), (64, 3), (65, 2), (1024, 1), (16, 16), (1, 300), (127, 51)] {
            let pixels: Vec<_> = (0..columns * rows).map(|_| {
                rng = rng.wrapping_mul(1664525).wrapping_add(1013904223);
                let [r, g, b, a] = rng.to_le_bytes();
                [r.min(a), g.min(a), b.min(a), a]
            }).collect();
            for density in [[0.75, 1.25], [1., 1.], [2., 2.], [0.03125, 9.25]] {
                for origin in [[0., 0.], [0.3, -1.7], [73.25, -8.5]] {
                    let content = Content { pixels: &pixels, columns, rows, origin, density };
                    for (height, length, speed, time) in [(4., 40., 2., 0.3), (13., 19., 1.5, 0.8), (-4., -40., -2., 1.5), (1e-38, 1e-38, 1e-38, 1e-38), (1e6, 1e6, 1e6, 1e6)] {
                        let given = [[height, 0., 0., 0.], [length, 0., 0., 0.], [speed, 0., 0., 0.]];
                        let shade = Shade { kind: Kind::Wave, time, size: [columns as f32, rows as f32], arguments: arguments(&given), starts: &[], columns: 0, passes: &[] };
                        let expected = content.each(|[x, y], _| content.sample([x, y + (x / length * TAU + time * speed).sin() * height]));
                        assert_eq!(shade.draw(&content).unwrap(), expected);
                    }
                }
            }
        }
    }

    #[test]
    fn a_ripple_starts_at_its_origin_and_repeats() {
        let given = [[5.5, 5.5, 1., 0.], [3., 0., 0., 0.], [15., 0., 0., 0.], [1., 0., 0., 0.], [100., 0., 0., 0.], [1., 0., 0., 0.]];
        let shown = |time: f32| draw(Kind::Ripple, time, &given, &[], 40, |_, _| RED);
        assert_eq!(shown(0.), vec![RED; 1600]);
        let early = shown(0.1);
        assert!(early[5 * 40 + 5][1] > 30);
        assert_eq!(early[5 * 40 + 35], RED);
        assert_eq!(early, shown(1.1).iter().zip(&early).map(|(a, b)| if (0..4).all(|i| a[i].abs_diff(b[i]) <= 1) { *b } else { *a }).collect::<Vec<_>>());
    }

    #[test]
    fn blocks_show_the_content_at_their_centre() {
        let halves = |x, _| if x < 2 { RED } else { BLUE };
        let shown = draw(Kind::Pixellate, 0., &[[4., 0., 0., 0.]], &[], 8, halves);
        assert_eq!(shown[0], [100, 0, 100, 255]);
        assert!(shown.iter().enumerate().all(|(i, pixel)| *pixel == if i % 8 < 4 { shown[0] } else { BLUE }));
    }

    #[test]
    fn pixellate_spans_match_per_pixel_sampling() {
        let mut rng = 43u32;
        for (columns, rows) in [(1, 1), (1, 300), (3, 5), (4, 4), (7, 9), (12, 17), (63, 2), (64, 3), (65, 8), (1024, 1), (16, 16), (127, 51)] {
            let pixels: Vec<_> = (0..columns * rows).map(|_| {
                rng = rng.wrapping_mul(1664525).wrapping_add(1013904223);
                let [r, g, b, a] = rng.to_le_bytes();
                [r.min(a), g.min(a), b.min(a), a]
            }).collect();
            for density in [[0.75, 1.25], [1., 1.], [2., 2.], [0.03125, 9.25], [f32::MIN_POSITIVE, 2.], [f32::MAX, f32::MAX]] {
                for origin in [[0., 0.], [0.3, -1.7], [73.25, -8.5], [f32::MAX, -f32::MAX]] {
                    let content = Content { pixels: &pixels, columns, rows, origin, density };
                    for given in [0., 0.25, 1., 2., 3., 6., 7.25, 64., -7., f32::MIN_POSITIVE, f32::MAX, f32::INFINITY, f32::NAN] {
                        let shade = Shade { kind: Kind::Pixellate, time: 0., size: [columns as f32, rows as f32], arguments: arguments(&[[given, 0., 0., 0.]]), starts: &[], columns: 0, passes: &[] };
                        let cell = shade.number(0, 6.);
                        let expected = content.each(|position, _| content.sample(position.map(|v| (floor(v / cell) + 0.5) * cell)));
                        assert_eq!(shade.draw(&content).unwrap(), expected, "{columns}x{rows}, {origin:?}, {density:?}, {given}");
                    }
                }
            }
        }
    }

    #[test]
    fn pixellate_preserves_following_blur_passes() {
        let (columns, rows) = (32, 24);
        let pixels: Vec<_> = (0..columns * rows).map(|i| {
            let a = (i * 13 + 19) as u8;
            [(i as u8).min(a), ((i * 3) as u8).min(a), ((i * 7) as u8).min(a), a]
        }).collect();
        let content = Content { pixels: &pixels, columns, rows, origin: [0.3, -1.7], density: [1., 2.] };
        let size = [32., 12.];
        let reference = content.each(|position, _| content.sample(position.map(|v| (floor(v / 6.) + 0.5) * 6.)));
        for given in [&[1.2, 0.8, 0., 0., 0., 0., 0.][..], &[2., 1., 3., 0., 0., 0., 0., 1., 2., 4., 1., 1., 20., 8.][..]] {
            let shade = Shade { kind: Kind::Pixellate, time: 0., size, arguments: arguments(&[[6., 0., 0., 0.]]), starts: &[], columns: 0, passes: given };
            let expected = passes::draw(reference.as_chunks().0, columns, content.origin, content.density, size, &passes::read(given));
            assert_eq!(shade.draw(&content).unwrap(), expected);
        }
    }

    #[test]
    fn a_mosaic_reveals_each_cell_from_its_own_start() {
        let given = [[2., 1., 0., 0.], [1., 0., 0., 0.]];
        let stripes = |x, _| if x % 4 < 2 { RED } else { BLUE };
        let shown = |time: f32| draw(Kind::Mosaic, time, &given, &[0., 5.], 16, stripes);
        let first = shown(0.5);
        assert!(first[..4].iter().all(|pixel| *pixel == first[0]) && first[0] != RED);
        assert_eq!(first[8..16], [EMPTY; 8]);
        let sharp = shown(2.);
        assert_eq!((sharp[0], sharp[2], sharp[12]), (RED, BLUE, EMPTY));
        assert_eq!(shown(7.)[8..12], [RED, RED, BLUE, BLUE]);
    }

    fn scatter(time: f32, given: &[[f32; 4]], side: usize, pixel: impl Fn(usize, usize) -> [u8; 4]) -> Vec<[u8; 4]> {
        let block = given.first().map_or(2., |first| first[0]);
        let cells = (side as f32 / block).ceil();
        draw(Kind::Scatter, time, given, &[cells, cells, block], side, pixel)
    }

    #[test]
    fn a_scatter_holds_the_content_before_the_front_reaches_it() {
        let given = [[4., 1., 0., 0.], [1., 0., 0., 0.], [1., 0., 0., 0.], [0.; 4], [0.; 4], [0.1, 0.1, 0., 0.]];
        let halves = |x, _| if x < 16 { RED } else { BLUE };
        assert_eq!(scatter(0., &given, 32, halves), (0..32 * 32).map(|i| halves(i % 32, 0)).collect::<Vec<_>>());
        let early = scatter(0.3, &given, 32, halves);
        assert!(early[..8].iter().all(|pixel| *pixel == EMPTY), "{:?}", &early[..8]);
        assert!(early[24..32].iter().all(|pixel| *pixel == BLUE));
        assert!(scatter(2., &given, 32, halves).iter().all(|pixel| *pixel == EMPTY));
    }

    #[test]
    fn scattered_blocks_fly_with_the_wind_and_fade() {
        let given = [[4., 1., 0., 0.], [0.; 4], [1., 0., 0., 0.], [0.; 4], [0., -40., 0., 0.], [1., 1., 0.2, 0.]];
        let dot = |x: usize, y: usize| if (12..16).contains(&x) && (16..20).contains(&y) { RED } else { EMPTY };
        let shown = scatter(0.5, &given, 32, dot);
        let ink: Vec<_> = (0..32 * 32).filter(|i| shown[*i][3] > 0).collect();
        assert!(!ink.is_empty() && ink.iter().all(|i| i / 32 >= 11 && i / 32 < 15), "{ink:?}");
        assert!(ink.iter().all(|i| shown[*i][3] < 255 && shown[*i][0] <= shown[*i][3]));
    }

    #[test]
    fn a_radial_scatter_leaves_the_centre_first() {
        let given = [[4., 1., 0., 0.], [1., 0., 0., 0.], [16., 16., 1., 0.], [0.; 4], [0.; 4], [0.1, 0.1, 0., 0.]];
        let shown = scatter(0.3, &given, 32, |_, _| RED);
        assert_eq!((shown[16 * 32 + 16], shown[0]), (EMPTY, RED));
    }

    #[test]
    fn a_scatter_without_a_grid_draws_nothing() {
        let shown = draw(Kind::Scatter, 0., &[], &[], 8, |_, _| RED);
        assert_eq!(shown, [EMPTY; 64]);
    }

    #[test]
    fn a_glow_surrounds_the_content() {
        let square = |x: usize, y: usize| if (12..20).contains(&x) && (12..20).contains(&y) { BLUE } else { EMPTY };
        let shown = draw(Kind::Glow, 0., &[[1., 0., 0., 1.], [6., 0., 0., 0.], [1., 0., 0., 0.]], &[], 32, square);
        assert_eq!((shown[16 * 32 + 16], shown[0]), (BLUE, EMPTY));
        let (near, far) = (shown[16 * 32 + 10], shown[16 * 32 + 7]);
        assert!(near[3] > far[3] && far[3] > 0 && near[0] == near[3] && near[2] == 0, "{near:?} {far:?}");
    }

    #[test]
    fn hostile_arguments_are_drawn() {
        for value in [-1e6, -1., 1e-38, 1e6] {
            for index in 0..12 {
                let shown = draw(Kind::new(index).unwrap(), value, &[[value; 4]; 8], &[value], 8, |_, _| RED);
                assert!(shown.iter().all(|[r, g, b, a]| r.max(g).max(b) <= a), "{index} {value}");
            }
        }
        assert!(Kind::new(12).is_none());
    }

    #[test]
    fn unusable_content_is_refused() {
        let pixels = [RED; 4];
        let shade = Shade { kind: Kind::Tint, time: 0., size: [2.; 2], arguments: arguments(&[]), starts: &[], columns: 0, passes: &[] };
        let content = |columns, density: f32, origin: f32| Content { pixels: &pixels, columns, rows: 2, origin: [origin; 2], density: [density; 2] };
        assert!(shade.draw(&content(2, 1., 0.)).is_some());
        for (columns, density, origin) in [(0, 1., 0.), (3, 1., 0.), (2, 0., 0.), (2, f32::NAN, 0.), (2, 1., f32::INFINITY)] {
            assert!(shade.draw(&content(columns, density, origin)).is_none());
        }
    }
}
