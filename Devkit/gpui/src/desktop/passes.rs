use super::shader::Color;
use std::{array::from_fn, sync::OnceLock};

pub const VALUES: usize = 7;
const EXTENDS: u32 = 1;
const LINEAR: u32 = 2;
const WITHIN: u32 = 4;
const SMALLEST: f32 = 0.01;
const SHARPEST: f32 = 8.;
const SOFTEST: f32 = 16.;
const LEVELS: usize = 4096;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Pass {
    sigma: [f32; 2],
    extends: bool,
    linear: bool,
    within: Option<[f32; 4]>,
}

pub fn read(values: &[f32]) -> Vec<Pass> {
    values.as_chunks::<VALUES>().0.iter().map(|[across, down, flags, x, y, w, h]| {
        let flags = *flags as u32;
        Pass { sigma: [*across, *down], extends: flags & EXTENDS != 0, linear: flags & LINEAR != 0, within: (flags & WITHIN != 0).then_some([*x, *y, *w, *h]) }
    }).collect()
}

pub fn finest(passes: &[Pass], sharp: bool) -> f32 {
    let widest: [f32; 2] = from_fn(|axis| passes.iter().map(|pass| pass.sigma[axis]).fold(0., f32::max));
    let [least, most] = [widest[0].min(widest[1]), widest[0].max(widest[1])];
    let limit = |cells: f32, sigma: f32| if sigma > 0. { cells / sigma } else { f32::INFINITY };
    limit(SOFTEST, most).min(if sharp { f32::INFINITY } else { limit(SHARPEST, least) })
}

fn table(curve: impl Fn(f32) -> f32) -> Vec<f32> {
    (0..=LEVELS + 1).map(|level| curve(level.min(LEVELS) as f32 / LEVELS as f32)).collect()
}

fn read_table(table: &[f32], value: f32) -> f32 {
    let at = value.clamp(0., 1.) * LEVELS as f32;
    let level = at as usize;
    table[level] + (table[level + 1] - table[level]) * (at - level as f32)
}

fn relight(cells: &mut [Color], table: &[f32]) {
    for [r, g, b, a] in cells {
        if *a > 0. {
            [*r, *g, *b] = [*r, *g, *b].map(|channel| read_table(table, channel / *a) * *a);
        }
    }
}

fn to_linear() -> &'static [f32] {
    static TABLE: OnceLock<Vec<f32>> = OnceLock::new();
    TABLE.get_or_init(|| table(|v| if v <= 0.04045 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) }))
}

fn to_gamma() -> &'static [f32] {
    static TABLE: OnceLock<Vec<f32>> = OnceLock::new();
    TABLE.get_or_init(|| table(|v| if v <= 0.003_130_8 { v * 12.92 } else { 1.055 * v.powf(1. / 2.4) - 0.055 }))
}

fn kernel(sigma: f32) -> Vec<f32> {
    if sigma <= SMALLEST {
        return vec![1.];
    }
    let reach = ((sigma * 3.).ceil() as i32).max(1);
    let weights: Vec<f32> = (-reach..=reach).map(|i| (-((i * i) as f32) / (2. * sigma * sigma)).exp()).collect();
    let total: f32 = weights.iter().sum();
    weights.into_iter().map(|weight| weight / total).collect()
}

fn add(sums: &mut [Color], cells: &[Color], weight: f32) {
    for (sum, cell) in sums.as_flattened_mut().iter_mut().zip(cells.as_flattened()) {
        *sum += cell * weight;
    }
}

fn across(cells: &mut [Color], columns: usize, kernel: &[f32], extends: bool) {
    let reach = kernel.len() / 2;
    if reach == 0 {
        for cell in cells.as_flattened_mut() {
            *cell = 0. + *cell * kernel[0];
        }
        return;
    }
    let mut padded = vec![[0.; 4]; columns + 2 * reach];
    for row in cells.chunks_exact_mut(columns) {
        padded[reach..reach + columns].copy_from_slice(row);
        if extends {
            padded[..reach].fill(row[0]);
            padded[reach + columns..].fill(row[columns - 1]);
        }
        for (sum, value) in row.as_flattened_mut().iter_mut().zip(padded.as_flattened()) {
            *sum = 0. + value * kernel[0];
        }
        for (i, &[a, b]) in kernel[1..].as_chunks::<2>().0.iter().enumerate() {
            let input = padded[2 * i + 1..].as_flattened();
            for ((sum, first), second) in row.as_flattened_mut().iter_mut().zip(input).zip(&input[4..]) {
                *sum += first * a;
                *sum += second * b;
            }
        }
    }
}

fn down(cells: &mut Vec<Color>, columns: usize, kernel: &[f32], extends: bool) {
    let (reach, rows) = (kernel.len() / 2, cells.len() / columns);
    if reach == 0 {
        for cell in cells.as_flattened_mut() {
            *cell = 0. + *cell * kernel[0];
        }
        return;
    }
    if reach > 1 && reach + 1 < rows / 2 {
        down_rows(cells, columns, kernel, extends);
        return;
    }
    let mut out = vec![[0.; 4]; cells.len()];
    for (y, row) in out.chunks_exact_mut(columns).enumerate() {
        for (i, weight) in kernel.iter().enumerate() {
            let from = (y + i) as isize - reach as isize;
            let near = from.clamp(0, rows as isize - 1);
            if extends || near == from {
                add(row, &cells[near as usize * columns..], *weight);
            }
        }
    }
    *cells = out;
}

fn down_rows(cells: &mut [Color], columns: usize, kernel: &[f32], extends: bool) {
    let (reach, rows) = (kernel.len() / 2, cells.len() / columns);
    let mut previous = vec![[0.; 4]; reach * columns];
    for y in 0..rows {
        let slot_index = y % reach;
        let (before, tail) = previous.split_at_mut(slot_index * columns);
        let (out, after) = tail.split_at_mut(columns);
        let start = if y >= reach {
            for sum in out.as_flattened_mut() {
                *sum = 0. + *sum * kernel[0];
            }
            1
        } else {
            out.fill([0.; 4]);
            0
        };
        for (i, weight) in kernel.iter().enumerate().skip(start) {
            let from = (y + i) as isize - reach as isize;
            let near = from.clamp(0, rows as isize - 1);
            if extends || near == from {
                let near = near as usize;
                let row = if near < y {
                    let index = near % reach;
                    if index < slot_index {
                        &before[index * columns..][..columns]
                    } else {
                        &after[(index - slot_index - 1) * columns..][..columns]
                    }
                } else {
                    &cells[near * columns..][..columns]
                };
                add(out, row, *weight);
            }
        }
        let row = &mut cells[y * columns..][..columns];
        row.swap_with_slice(out);
    }
}

fn extend_row(row: &mut [Color], left: usize, right: usize) {
    let (first, last) = (row[left], row[right]);
    row[..left].fill(first);
    row[right + 1..].fill(last);
}

fn hold(cells: &mut [Color], columns: usize, [left, top, right, bottom]: [f32; 4]) -> (usize, usize) {
    let span = |low: f32, high: f32, count: usize| {
        let low = low.round().clamp(0., count as f32 - 1.) as usize;
        (low, ((high - 0.5).floor().clamp(0., count as f32 - 1.) as usize).max(low))
    };
    let ((left, right), (top, bottom)) = (span(left, right, columns), span(top, bottom, cells.len() / columns));
    if left > 0 || right + 1 < columns {
        for row in cells.chunks_exact_mut(columns).take(bottom + 1).skip(top) {
            extend_row(row, left, right);
        }
    }
    for y in 0..top {
        cells.copy_within(top * columns..(top + 1) * columns, y * columns);
    }
    for y in bottom + 1..cells.len() / columns {
        cells.copy_within(bottom * columns..(bottom + 1) * columns, y * columns);
    }
    (left, right + 1)
}

pub fn draw(pixels: &[[u8; 4]], columns: usize, origin: [f32; 2], density: [f32; 2], size: [f32; 2], passes: &[Pass]) -> Vec<u8> {
    let mut cells: Vec<Color> = pixels.iter().map(|pixel| pixel.map(|v| f32::from(v) / 255.)).collect();
    for pass in passes {
        let sigma: [f32; 2] = from_fn(|axis| pass.sigma[axis] * density[axis]);
        if sigma[0].max(sigma[1]) <= SMALLEST {
            continue;
        }
        let horizontal = kernel(sigma[0]);
        let mut offset = 0;
        let mut width = columns;
        if let Some([x, y, w, h]) = pass.within.or(pass.extends.then_some([0., 0., size[0], size[1]])) {
            let at = |v: f32, axis: usize| v * density[axis] + origin[axis];
            let (left, end) = hold(&mut cells, columns, [at(x, 0), at(y, 1), at(x + w, 0), at(y + h, 1)]);
            if pass.extends {
                let reach = horizontal.len() / 2;
                offset = left.saturating_sub(reach);
                width = (end + reach).min(columns) - offset;
            }
        }
        let rows = cells.len() / columns;
        if width < columns {
            for y in 0..rows {
                let start = y * columns + offset;
                cells.copy_within(start..start + width, y * width);
            }
            cells.truncate(rows * width);
        }
        if pass.linear {
            relight(&mut cells, to_linear());
        }
        across(&mut cells, width, &horizontal, pass.extends);
        down(&mut cells, width, &kernel(sigma[1]), pass.extends);
        if pass.linear {
            relight(&mut cells, to_gamma());
        }
        if width < columns {
            cells.resize(rows * columns, [0.; 4]);
            for y in (0..rows).rev() {
                cells.copy_within(y * width..(y + 1) * width, y * columns + offset);
                let row = &mut cells[y * columns..(y + 1) * columns];
                extend_row(row, offset, offset + width - 1);
            }
        }
    }
    cells.into_iter().flat_map(|cell| {
        let [r, g, b, a] = cell.map(|v| (v * 255. + 0.5) as u8);
        [r.min(a), g.min(a), b.min(a), a]
    }).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const RED: [u8; 4] = [255, 0, 0, 255];
    const WHITE: [u8; 4] = [255; 4];
    const BLACK: [u8; 4] = [0, 0, 0, 255];
    const EMPTY: [u8; 4] = [0; 4];

    fn shown(side: usize, values: &[f32], pixel: impl Fn(usize, usize) -> [u8; 4]) -> Vec<[u8; 4]> {
        let pixels: Vec<_> = (0..side * side).map(|i| pixel(i % side, i / side)).collect();
        draw(&pixels, side, [0.; 2], [1.; 2], [side as f32; 2], &read(values)).as_chunks::<4>().0.to_vec()
    }

    #[test]
    fn a_clear_edge_fades_and_an_extended_one_stays() {
        let faded = shown(40, &[4., 4., 0., 0., 0., 0., 0.], |_, _| RED);
        assert_eq!(faded[20 * 40 + 20], RED);
        assert!((120..=150).contains(&faded[20 * 40][3]) && (55..=80).contains(&faded[0][3]), "{:?} {:?}", faded[20 * 40], faded[0]);
        assert_eq!(shown(40, &[4., 4., 1., 0., 0., 0., 0.], |_, _| RED), [RED; 1600]);
    }

    #[test]
    fn each_direction_has_its_own_radius() {
        let half = |x: usize, _: usize| if x < 20 { WHITE } else { BLACK };
        let upright = shown(40, &[0., 6., 1., 0., 0., 0., 0.], half);
        assert_eq!((upright[19], upright[20]), (WHITE, BLACK));
        let level = shown(40, &[6., 0., 1., 0., 0., 0., 0.], half);
        assert!(level[19][0] < 150 && level[20][0] > 105 && level[0][0] > 250, "{:?}", &level[..40]);
    }

    #[test]
    fn content_outside_the_band_is_replaced_by_its_edge() {
        let pixel = |_: usize, y: usize| if y < 10 { WHITE } else if y < 20 { RED } else { EMPTY };
        assert_eq!(shown(40, &[2., 2., 5., 0., 10., 40., 10.], pixel), [RED; 1600]);
    }

    #[test]
    fn linear_light_keeps_the_middle_of_an_edge_brighter() {
        let half = |x: usize, _: usize| if x < 20 { WHITE } else { BLACK };
        let middle = |flags: f32| {
            let row = shown(40, &[5., 5., flags, 0., 0., 0., 0.], half);
            (u32::from(row[19][0]) + u32::from(row[20][0])) / 2
        };
        assert!((126..=129).contains(&middle(1.)), "{}", middle(1.));
        assert!((185..=190).contains(&middle(3.)), "{}", middle(3.));
    }

    #[test]
    fn a_small_radius_changes_nothing() {
        let grid = |x: usize, y: usize| if (x + y) % 2 == 0 { RED } else { EMPTY };
        let plain: Vec<_> = (0..64).map(|i| grid(i % 8, i / 8)).collect();
        assert_eq!(shown(8, &[0.005, 0., 7., 0., 0., 1., 1.], grid), plain);
        assert_eq!(shown(8, &[], grid), plain);
    }

    #[test]
    fn a_wide_blur_needs_fewer_pixels() {
        let limit = |across: f32, down: f32, sharp: bool| finest(&read(&[across, down, 0., 0., 0., 0., 0.]), sharp);
        assert_eq!((limit(40., 40., false), limit(40., 40., true)), (0.2, 0.4));
        assert_eq!((limit(20., 0., false), limit(0., 0., false)), (0.8, f32::INFINITY));
    }

    fn reference_down(cells: &[Color], columns: usize, kernel: &[f32], extends: bool) -> Vec<Color> {
        let (reach, rows) = (kernel.len()/2, cells.len()/columns);
        let mut out = vec![[0.;4];cells.len()];
        for (y,row) in out.chunks_exact_mut(columns).enumerate() {
            for (i,weight) in kernel.iter().enumerate() {
                let from=(y+i) as isize-reach as isize;
                let near=from.clamp(0,rows as isize-1);
                if extends || near==from {
                    add(row, &cells[near as usize*columns..], *weight);
                }
            }
        }
        out
    }
    fn reference_hold(cells: &[Color], columns: usize,[left,top,right,bottom]:[f32;4])->Vec<Color>{
        let span=|low:f32,high:f32,count:usize| {
            let low=low.round().clamp(0.,count as f32-1.) as usize;
            (low,((high-0.5).floor().clamp(0.,count as f32-1.) as usize).max(low))
        };
        let ((left,right),(top,bottom))=(span(left,right,columns),span(top,bottom,cells.len()/columns));
        (0..cells.len()).map(|i| cells[(i/columns).clamp(top,bottom)*columns+(i%columns).clamp(left,right)]).collect()
    }
    fn pixels(w:usize,h:usize)->Vec<Color>{
        let mut rng=43u32;
        (0..w*h).map(|_|{rng=rng.wrapping_mul(1664525).wrapping_add(1013904223);let [r,g,b,a]=rng.to_le_bytes();[r.min(a),g.min(a),b.min(a),a].map(|v| f32::from(v)/255.)}).collect()
    }
    #[test]
    fn rolling_rows_and_in_place_hold_match_the_original(){
        for (w,h) in [(1,1),(1,25),(2,2),(4,16),(16,4),(64,3),(64,33),(127,65),(32,64),(17,97)] {
            let original=pixels(w,h);
            for s in [0.,0.005,0.1,0.5,1.5,3.,6.,12.,32.] {
                for fill in [false,true] {
                    let k=kernel(s);let mut actual=original.clone();
                    down(&mut actual,w,&k,fill);
                    let expected=reference_down(&original,w,&k,fill);
                    assert!(actual.iter().zip(&expected).all(|(a,b)|a.map(f32::to_bits)==b.map(f32::to_bits)),"{w} {h} {s} {fill}");
                    if k.len() == 1 {
                        let mut horizontal=original.clone();
                        across(&mut horizontal,w,&k,fill);
                        assert!(horizontal.iter().zip(&expected).all(|(a,b)|a.map(f32::to_bits)==b.map(f32::to_bits)));
                    }
                }
            }
            for b in [[0.,0.,w as f32,h as f32],[1.3,1.7,w as f32-1.1,h as f32-2.7],[-2.,-3.,w as f32+2.,h as f32+3.],[0.2,0.1,0.5,0.5],[1e6,1e6,1e6,1e6],[f32::NAN,f32::NAN,f32::NAN,f32::NAN],[3.,5.,1.,1.]] {
                let mut actual=original.clone();
                hold(&mut actual,w,b);
                assert_eq!(actual,reference_hold(&original,w,b));
            }
        }
    }
}
