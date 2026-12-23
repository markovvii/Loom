use super::{Fill, Group, Item, LoomSpeck, Shape, Stage, corners, group::MAX_DEPTH, loom_glass_supported, on_pixels, rect, stage, text};
use crate::desktop::{blend::Blend, blur::REACH};
use gpui::{Bounds, CornerCurve, Corners, Edges, Hsla, Pixels, Point, point, px, size};
use safer_ffi::prelude::*;

const MAX_COMPARED: usize = 32;
const EDGE_PIXELS: f32 = 2.;
const MAX_BEHIND: usize = 1024;
const SMOOTH_REACH: f32 = 1.6;
const OFF_GRID: f32 = 1. / 512.;
const LEAST_SPARED: f32 = 16_384.;

#[derive(Default)]
pub(super) struct Open {
    fades: Vec<usize>,
    rounds: Vec<usize>,
}

impl Open {
    pub(super) fn clear(&mut self) {
        self.fades.clear();
        self.rounds.clear();
    }
}

struct Reach {
    drawn: Bounds<Pixels>,
    ink: Bounds<Pixels>,
}

fn reach(item: &Item) -> Option<Reach> {
    let same = |bounds: Bounds<Pixels>| Some(Reach { drawn: bounds, ink: bounds });
    let Reach { drawn, ink } = match &item.shape {
        Shape::Quad(bounds, ..) => same(*bounds)?,
        Shape::Specks(specks) => same(specks.iter().map(LoomSpeck::bounds).reduce(|whole, speck| whole.union(&speck))?)?,
        Shape::Shadow(bounds, _, shadow) if shadow.inset => same(*bounds)?,
        Shape::Shadow(bounds, _, shadow) => same((*bounds + shadow.offset).dilate(shadow.spread_radius + shadow.blur_radius * REACH))?,
        Shape::Path(outline, _) => same(outline.area)?,
        Shape::Text(id, line, x, baseline, scale, ..) => {
            let block = text::block(*id)?;
            Reach { drawn: block.area(*line as usize, *x, *baseline, *scale)?, ink: block.ink(*line as usize, *x, *baseline, *scale)? }
        }
        Shape::Image(draw) => same(draw.bounds.intersect(&draw.image))?,
        Shape::Turned(turned) => same(turned.bounds())?,
        Shape::Masked(..) | Shape::Pattern(_) | Shape::Glass(_) | Shape::Blend(..) | Shape::Backdrop(_) | Shape::Group(..) => return None,
    };
    Some(Reach { drawn: drawn.intersect(&item.clip), ink: ink.intersect(&item.clip) })
}

fn is_bordered(shape: &Shape) -> bool {
    matches!(shape, Shape::Quad(_, _, fill, border, color) if *border != Edges::default() && color.a > 0. && !matches!(fill, Fill::Solid(fill) if fill.a == 0.))
}

fn covered(items: &[Item]) -> Option<(Bounds<Pixels>, bool)> {
    let (mut overlaps, mut whole, mut inks) = (false, None::<Bounds<Pixels>>, Vec::new());
    let mut meets = |ink: Bounds<Pixels>| {
        let met = inks.len() == MAX_COMPARED || inks.iter().any(|other: &Bounds<Pixels>| other.intersects(&ink));
        inks.push(ink);
        met
    };
    for item in items {
        if let Shape::Group(group, bounds) = &item.shape {
            if matches!(group, Group::Mix(..)) {
                return None;
            }
            overlaps = true;
            whole = Some(whole.map_or(*bounds, |whole| whole.union(bounds)));
            continue;
        }
        if matches!(item.shape, Shape::Text(..)) && reach(item).is_none() {
            continue;
        }
        let Reach { drawn, ink } = reach(item)?;
        if drawn.is_empty() {
            continue;
        }
        whole = Some(whole.map_or(drawn, |whole| whole.union(&drawn)));
        if !overlaps && !ink.is_empty() {
            overlaps = match &item.shape {
                Shape::Specks(specks) => specks.iter().any(|speck| meets(speck.bounds().intersect(&item.clip))),
                shape => is_bordered(shape) || meets(ink),
            };
        }
    }
    whole.map(|whole| (whole, overlaps))
}

struct Corner {
    square: Bounds<Pixels>,
    center: Point<Pixels>,
    radius: fn(&Corners<Pixels>) -> Pixels,
}

impl Corner {
    fn all(clip: &Bounds<Pixels>, radii: &Corners<Pixels>) -> impl Iterator<Item = Self> {
        let (clip, radii) = (*clip, *radii);
        let corners: [(bool, bool, fn(&Corners<Pixels>) -> Pixels); 4] =
            [(false, false, |c| c.top_left), (true, false, |c| c.top_right), (true, true, |c| c.bottom_right), (false, true, |c| c.bottom_left)];
        corners.into_iter().filter_map(move |(right, bottom, radius)| {
            let side = radius(&radii);
            let (x, left) = if right { (clip.right() - side, clip.right() - side) } else { (clip.left() + side, clip.left()) };
            let (y, top) = if bottom { (clip.bottom() - side, clip.bottom() - side) } else { (clip.top() + side, clip.top()) };
            (side > Pixels::ZERO).then(|| Self { square: Bounds::new(point(left, top), size(side, side)), center: point(x, y), radius })
        })
    }

    fn holds(&self, ink: &Bounds<Pixels>, edge: f32) -> bool {
        let ink = ink.intersect(&self.square);
        let x = f32::from((self.center.x - ink.left()).max(ink.right() - self.center.x));
        let y = f32::from((self.center.y - ink.top()).max(ink.bottom() - self.center.y));
        x.hypot(y) <= f32::from(self.square.size.width) - edge
    }
}

fn sticks_out(item: &Item, clip: &Bounds<Pixels>, radii: &Corners<Pixels>, curve: CornerCurve, edge: f32) -> bool {
    match &item.shape {
        Shape::Quad(..) | Shape::Specks(_) | Shape::Glass(_) | Shape::Blend(..) | Shape::Backdrop(_) | Shape::Pattern(_) | Shape::Group(..) => return false,
        Shape::Turned(turned) if !turned.clips.is_empty() => return false,
        _ => {}
    }
    let Some(Reach { ink, .. }) = reach(item) else { return false };
    Corner::all(clip, radii).any(|corner| {
        corner.square.intersects(&ink)
            && !(curve == CornerCurve::Circular && corner.holds(&ink, edge))
            && !matches!(&item.shape, Shape::Image(draw) if (corner.radius)(&draw.radii) > Pixels::ZERO)
    })
}

fn touches(item: &Item, area: &Bounds<Pixels>) -> bool {
    reach(item).map_or(item.clip, |reach| reach.drawn).intersects(area)
}

fn whole_pixels(bounds: Bounds<Pixels>, scale: f32) -> Bounds<Pixels> {
    let start = bounds.origin.map(|v| px((f32::from(v) * scale + 0.001).floor() / scale));
    let end = bounds.bottom_right().map(|v| px((f32::from(v) * scale - 0.001).ceil() / scale));
    Bounds::from_corners(start, end)
}

fn plain_color(item: &Item, area: &Bounds<Pixels>) -> Option<Hsla> {
    let Shape::Quad(bounds, radii, Fill::Solid(color), border, _) = &item.shape else { return None };
    let holds = bounds.intersect(&item.clip).intersect(area) == *area;
    (holds && color.a >= 1. && *radii == Corners::default() && *border == Edges::default()).then_some(*color)
}

fn is_on_grid(bounds: &Bounds<Pixels>, scale: f32) -> bool {
    [bounds.left(), bounds.top(), bounds.right(), bounds.bottom()].into_iter().map(|edge| f32::from(edge) * scale).all(|edge| (edge - edge.round()).abs() < OFF_GRID)
}

fn bands(clip: Bounds<Pixels>, radii: &Corners<Pixels>, curve: CornerCurve, scale: f32) -> Vec<Bounds<Pixels>> {
    let reach = if curve == CornerCurve::Circular { 1. } else { SMOOTH_REACH };
    let [top, bottom] = [radii.top_left.max(radii.top_right), radii.bottom_left.max(radii.bottom_right)].map(|radius| radius * reach);
    let spared = f32::from(clip.size.width) * f32::from(clip.size.height - top - bottom) * scale * scale;
    if spared < LEAST_SPARED || !is_on_grid(&clip, scale) {
        return vec![clip];
    }
    let band = |from: Pixels, height: Pixels| Bounds::new(point(clip.left(), from), size(clip.size.width, height));
    [band(clip.top(), top), band(clip.bottom() - bottom, bottom)].into_iter().filter(|band| !band.is_empty()).collect()
}

fn placed(group: Group, bounds: Bounds<Pixels>) -> Item {
    Item { clip: bounds, shape: Shape::Group(group, bounds), curve: CornerCurve::Circular }
}

impl Stage {
    pub(super) fn depth(&self) -> usize {
        self.layering.fades.len() + self.layering.rounds.len() + self.groups.len()
    }

    fn keep(&mut self, start: usize, clears: bool, bounds: Bounds<Pixels>) {
        self.frame.items.insert(start, placed(Group::Keep { clears }, bounds));
        self.layers.shift(start);
    }

    fn close(&mut self, opacity: f32, group: impl FnOnce(bool) -> Option<Group>) -> bool {
        let Some(start) = self.layering.fades.pop() else { return false };
        let is_valid = opacity > 0. && opacity <= 1.;
        if start >= self.frame.items.len() {
            return is_valid;
        }
        let covered = if is_valid { covered(&self.frame.items[start..]) } else { None };
        let placing = covered.and_then(|(whole, overlaps)| Some((group(overlaps)?, self.region(whole)?)));
        let Some((group, region)) = placing else {
            self.frame.items.truncate(start);
            self.layers.forget(start);
            return false;
        };
        let area = whole_pixels(region, self.scale.max(1.));
        if let Group::Over(opacity) = group
            && let Some(color) = self.plain(start, &area)
        {
            let veil = Fill::Solid(Hsla { a: 1. - opacity, ..color });
            let shape = Shape::Quad(area, Corners::default(), veil, Edges::default(), Hsla::transparent_black());
            self.frame.items.push(Item { clip: area, shape, curve: CornerCurve::Circular });
            return true;
        }
        self.keep(start, true, region);
        self.frame.items.push(placed(group, region));
        true
    }

    fn plain(&mut self, start: usize, area: &Bounds<Pixels>) -> Option<Hsla> {
        let (behind, faded) = self.frame.items.split_at(start);
        if faded.iter().any(|item| matches!(item.shape, Shape::Group(Group::Erase | Group::Outside, _))) {
            return None;
        }
        let first = self.layering.fades.last().copied().max(self.layers.start()).unwrap_or(0);
        let at = first + behind.get(first..)?.iter().enumerate().rev().take(MAX_BEHIND).find(|(_, item)| touches(item, area))?.0;
        let color = plain_color(&behind[at], area)?;
        self.replay.look_behind(at);
        Some(color)
    }

    fn region(&mut self, bounds: Bounds<Pixels>) -> Option<Bounds<Pixels>> {
        let margin = px(1. / self.scale.max(1.));
        let (clip, whole) = (self.clips.last()?, on_pixels(bounds.dilate(margin), self.scale.max(1.)));
        self.replay.cut(&whole, clip);
        let region = whole.intersect(clip);
        (!region.is_empty()).then_some(region)
    }
}

#[ffi_export]
pub fn loom_fade_begin() -> bool {
    stage(|s| {
        let opens = loom_glass_supported() && s.depth() < MAX_DEPTH;
        if opens {
            s.layering.fades.push(s.frame.items.len());
        }
        opens
    })
}

#[ffi_export]
pub fn loom_fade_end(opacity: f32) -> bool {
    stage(|s| {
        s.close(opacity, |overlaps| overlaps.then_some(Group::Over(opacity)))
    })
}

#[ffi_export]
pub fn loom_mix_end(mode: u32, linear: bool, opacity: f32) -> bool {
    stage(|s| {
        let blend = Blend::new(mode, linear);
        s.close(opacity, |_| blend.map(|blend| Group::Mix(blend, opacity)))
    })
}

#[ffi_export]
pub fn loom_round_begin() {
    stage(|s| {
        let start = s.frame.items.len();
        s.layering.rounds.push(start);
    });
}

#[ffi_export]
pub fn loom_round_end(x: f32, y: f32, w: f32, h: f32, a: f32, b: f32, c: f32, d: f32, smooth: bool) {
    stage(|s| {
        let Some(start) = s.layering.rounds.pop() else { return };
        let (clip, radii) = (rect(x, y, w, h), corners(a, b, c, d));
        let curve = if smooth { CornerCurve::Continuous } else { CornerCurve::Circular };
        let edge = EDGE_PIXELS / s.scale.max(1.);
        if !loom_glass_supported() || s.depth() >= MAX_DEPTH || !s.frame.items[start.min(s.frame.items.len())..].iter().any(|item| sticks_out(item, &clip, &radii, curve, edge)) {
            return;
        }
        let bands = if s.layers.start().is_some() { vec![clip] } else { bands(clip, &radii, curve, s.scale) };
        let black = Fill::Solid(Hsla { h: 0., s: 0., l: 0., a: 1. });
        for band in bands {
            let Some(region) = s.region(band) else { continue };
            s.keep(start, false, region);
            let shape = Item { clip: region, shape: Shape::Quad(clip, radii, black, Edges::default(), Hsla::transparent_black()), curve };
            s.frame.items.extend([placed(Group::Keep { clears: true }, region), shape, placed(Group::Mask, region)]);
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use super::super::{STAGE, begin, loom_blend, loom_clip_pop, loom_clip_push, loom_gradient, loom_gradient_stop, loom_group_begin, loom_group_end, loom_path_begin, loom_path_close, loom_path_fill, loom_path_line, loom_path_move, loom_quad, loom_specks, reset};
    use super::super::soft::{loom_blur_begin, loom_blur_end};
    use crate::desktop::media::tests::exclusive;

    fn start() {
        begin(rect(0., 0., 400., 400.), 1.);
    }

    fn square(x: f32, y: f32) {
        loom_quad(x, y, 40., 40., 0., 0., 0., 0., 0xff0000ff, 0., 0);
    }

    fn block(x: f32, y: f32) {
        block_of(x, y, 40.);
    }

    fn block_of(x: f32, y: f32, side: f32) {
        loom_path_begin();
        loom_path_move(x, y);
        for (x, y) in [(x + side, y), (x + side, y + side), (x, y + side)] {
            loom_path_line(x, y);
        }
        loom_path_close();
        loom_path_fill(0x00ff00ff, false);
    }

    const PATH_MARGIN: f32 = 1.;

    fn is_cut(scale: f32, radii: [f32; 4], smooth: bool, (x, y): (f32, f32), side: f32) -> bool {
        reset();
        begin(rect(0., 0., 400., 400.), scale);
        loom_clip_push(100., 100., 100., 80.);
        loom_round_begin();
        block_of(x, y, side);
        let [a, b, c, d] = radii;
        loom_round_end(100., 100., 100., 80., a, b, c, d, smooth);
        !groups().is_empty()
    }

    fn groups() -> Vec<(usize, Group, Bounds<Pixels>)> {
        STAGE.with_borrow(|s| {
            s.frame.items.iter().enumerate().filter_map(|(i, item)| if let Shape::Group(group, bounds) = item.shape { Some((i, group, bounds)) } else { None }).collect()
        })
    }

    fn count() -> usize {
        STAGE.with_borrow(|s| s.frame.items.len())
    }

    #[test]
    fn only_overlapping_parts_fade_as_one_picture() {
        let _guard = exclusive();
        reset();
        start();
        square(200., 200.);
        for (second, opacity) in [(50., 0.5), (30., 0.), (30., f32::NAN), (30., 2.)] {
            assert!(loom_fade_begin());
            square(10., 10.);
            square(second, 10.);
            assert!(!loom_fade_end(opacity));
            assert_eq!(count(), 1);
        }
        assert!(loom_fade_begin());
        square(10., 10.);
        square(30., 20.);
        assert!(loom_fade_end(0.5));
        let area = rect(9., 9., 62., 52.);
        assert_eq!(groups(), [(1, Group::Keep { clears: true }, area), (4, Group::Over(0.5), area)]);
        assert!(!loom_fade_end(0.5));
        reset();
    }

    fn page(x: f32, y: f32, w: f32, h: f32) {
        loom_quad(x, y, w, h, 0., 0., 0., 0., 0x203040ff, 0., 0);
    }

    fn fade_pair() {
        assert!(loom_fade_begin());
        square(10., 10.);
        square(30., 20.);
        assert!(loom_fade_end(0.75));
    }

    fn keeps_a_group(behind: impl FnOnce()) -> bool {
        reset();
        start();
        behind();
        let before = groups().len();
        fade_pair();
        groups().len() == before + 2
    }

    #[test]
    fn a_fade_over_one_plain_color_is_covered_by_that_color() {
        let _guard = exclusive();
        reset();
        start();
        page(0., 0., 400., 400.);
        square(200., 200.);
        fade_pair();
        assert_eq!((count(), groups().len()), (5, 0));
        STAGE.with_borrow(|s| {
            let item = s.frame.items.last().unwrap();
            let area = rect(9., 9., 62., 52.);
            let Shape::Quad(bounds, _, Fill::Solid(color), ..) = item.shape else { panic!() };
            let Shape::Quad(_, _, Fill::Solid(page), ..) = s.frame.items[0].shape else { panic!() };
            assert_eq!((item.clip, bounds, color), (area, area, Hsla { a: 0.25, ..page }));
        });
        reset();
    }

    #[test]
    fn a_fade_over_anything_else_keeps_its_group() {
        let _guard = exclusive();
        let whole = || page(0., 0., 400., 400.);
        assert!(!keeps_a_group(whole));
        assert!(!keeps_a_group(|| page(9., 9., 62., 52.)));
        assert!(keeps_a_group(|| {}));
        assert!(keeps_a_group(|| page(0., 0., 400., 60.)));
        assert!(keeps_a_group(|| page(9.5, 0., 400., 400.)));
        assert!(keeps_a_group(|| loom_quad(0., 0., 400., 400., 8., 0., 0., 0., 0x203040ff, 0., 0)));
        assert!(keeps_a_group(|| loom_quad(0., 0., 400., 400., 0., 0., 0., 0., 0x203040fe, 0., 0)));
        assert!(keeps_a_group(|| loom_quad(0., 0., 400., 400., 0., 0., 0., 0., 0x203040ff, 1., 0xffffffff)));
        assert!(keeps_a_group(|| {
            loom_gradient(90.);
            loom_gradient_stop(0., 0xff0000ff);
            loom_gradient_stop(1., 0x0000ffff);
            whole();
        }));
        assert!(keeps_a_group(|| {
            loom_clip_push(0., 0., 400., 60.);
            whole();
            loom_clip_pop();
        }));
        assert!(keeps_a_group(|| {
            whole();
            block(60., 50.);
        }));
        assert!(keeps_a_group(|| {
            whole();
            loom_blend(1, false);
            square(60., 50.);
        }));
        assert!(keeps_a_group(|| {
            page(0., 0., 400., 30.);
            fade_pair();
        }));
        reset();
        start();
        whole();
        assert!(loom_fade_begin());
        square(10., 10.);
        assert!(loom_group_begin(10., 10., 30., 30., true));
        square(20., 20.);
        loom_group_end(2, 1.);
        assert!(loom_fade_end(0.5));
        assert!(matches!(groups().last(), Some((_, Group::Over(0.5), _))));
        reset();
    }

    #[test]
    fn a_fade_does_not_look_behind_the_layer_that_holds_it() {
        let _guard = exclusive();
        for is_inside in [false, true] {
            let blur: (fn(), fn()) = (|| loom_blur_begin(), || assert!(!loom_blur_end(0.)));
            let fade: (fn(), fn()) = (|| assert!(loom_fade_begin()), || assert!(loom_fade_end(0.5)));
            for (begin, end) in [blur, fade] {
                reset();
                start();
                page(0., 0., 400., 400.);
                begin();
                if is_inside {
                    page(0., 0., 400., 400.);
                }
                fade_pair();
                assert_eq!(groups().is_empty(), is_inside);
                end();
            }
        }
        reset();
    }

    #[test]
    fn a_border_over_a_fill_fades_as_one_and_a_blend_is_taken_back() {
        let _guard = exclusive();
        reset();
        start();
        assert!(loom_fade_begin());
        loom_quad(10., 10., 40., 40., 0., 0., 0., 0., 0xff0000ff, 2., 0xffffffff);
        assert!(loom_fade_end(0.5));
        assert_eq!(groups().len(), 2);
        assert!(loom_fade_begin());
        square(10., 10.);
        loom_blend(1, false);
        square(10., 10.);
        assert!(!loom_fade_end(0.5));
        assert_eq!(count(), 3);
        assert!(loom_fade_begin());
        assert!(loom_fade_end(0.5));
        reset();
    }

    #[test]
    fn a_mix_takes_a_view_without_overlaps_and_refuses_another_mix() {
        let _guard = exclusive();
        reset();
        start();
        assert!(loom_fade_begin());
        block(10., 10.);
        assert!(loom_mix_end(1, false, 1.));
        let mix = Group::Mix(Blend::new(1, false).unwrap(), 1.);
        assert_eq!(groups().iter().map(|group| group.1).collect::<Vec<_>>(), [Group::Keep { clears: true }, mix]);
        for (mode, opacity) in [(0, 1.), (1, 0.)] {
            assert!(loom_fade_begin());
            square(10., 10.);
            assert!(!loom_mix_end(mode, false, opacity));
        }
        assert!(loom_fade_begin());
        assert!(loom_fade_begin());
        square(10., 10.);
        assert!(loom_mix_end(1, false, 1.));
        assert!(!loom_mix_end(1, false, 1.));
        assert_eq!(count(), 3);
        reset();
    }

    #[test]
    fn a_round_clip_cuts_only_what_reaches_a_corner() {
        let _guard = exclusive();
        reset();
        start();
        let clipped = |x: f32, y: f32| {
            loom_clip_push(100., 100., 100., 80.);
            loom_round_begin();
            block(x, y);
            loom_round_end(100., 100., 100., 80., 20., 0., 0., 0., false);
            loom_clip_pop();
        };
        clipped(130., 100.);
        clipped(170., 150.);
        loom_round_begin();
        square(100., 100.);
        loom_round_end(100., 100., 100., 80., 20., 0., 0., 0., false);
        assert_eq!((count(), groups().len()), (3, 0));
        clipped(90., 90.);
        let area = rect(100., 100., 100., 80.);
        assert_eq!(groups(), [(3, Group::Keep { clears: false }, area), (5, Group::Keep { clears: true }, area), (7, Group::Mask, area)]);
        STAGE.with_borrow(|s| assert!(s.layering.rounds.is_empty() && s.layering.fades.is_empty()));
        reset();
    }

    #[test]
    fn a_part_inside_the_curve_of_a_corner_needs_no_cut() {
        let _guard = exclusive();
        let radii = [40., 30., 20., 10.];
        let corners = [(100., 100., 1., 1., 40.), (200., 100., -1., 1., 30.), (200., 180., -1., -1., 20.), (100., 180., 1., -1., 10.)];
        for scale in [1., 2.] {
            for (x, y, right, down, radius) in corners {
                let (mut kept, mut cut) = (0, 0);
                for i in 0..80 {
                    let (across, along) = ((i % 9) as f32 * radius / 8., (i / 9) as f32 * radius / 8.);
                    let side = 3.;
                    let place = |edge: f32, way: f32, gap: f32| if way > 0. { edge + gap } else { edge - gap - side };
                    let at = (place(x, right, across), place(y, down, along));
                    if is_cut(scale, radii, false, at, side) {
                        cut += 1;
                        assert!(across.max(along) < radius + PATH_MARGIN);
                        continue;
                    }
                    kept += 1;
                    let half = 0.5 / scale;
                    let depth = |gap: f32| (radius - gap + half).max(0.);
                    let inside = across >= radius || along >= radius || depth(across).hypot(depth(along)) <= radius - half;
                    assert!(inside, "{radius} {across} {along} {scale}");
                }
                assert!(kept > 0 && cut > 0, "{radius} {kept} {cut}");
            }
        }
        reset();
    }

    #[test]
    fn a_part_near_the_curve_is_cut_by_pixels_and_by_the_kind_of_curve() {
        let _guard = exclusive();
        let radii = [40.; 4];
        let near = (113. + PATH_MARGIN, 113. + PATH_MARGIN);
        assert!(is_cut(1., radii, false, near, 5.));
        assert!(!is_cut(2., radii, false, near, 5.));
        let deep = (120., 120.);
        assert!(!is_cut(1., radii, false, deep, 5.));
        assert!(is_cut(1., radii, true, deep, 5.));
        reset();
    }

    fn cut_bands(clip: [f32; 4], radii: [f32; 4], smooth: bool, scale: f32, captured: bool) -> Vec<Bounds<Pixels>> {
        reset();
        begin(rect(0., 0., 400., 400.), scale);
        if captured {
            loom_blur_begin();
        }
        let ([x, y, w, h], [a, b, c, d]) = (clip, radii);
        loom_clip_push(x, y, w, h);
        loom_round_begin();
        block_of(x, y, w);
        loom_round_end(x, y, w, h, a, b, c, d, smooth);
        let groups = groups();
        let count = groups.len() / 3;
        assert!(groups[..count].iter().all(|(_, group, _)| *group == Group::Keep { clears: false }));
        let (kept, cut) = (groups[..count].iter().rev(), groups[count..].as_chunks::<2>().0);
        assert_eq!(cut.len(), count);
        kept.zip(cut).map(|(kept, [content, mask])| {
            assert_eq!((content.1, mask.1), (Group::Keep { clears: true }, Group::Mask));
            assert!(kept.2 == content.2 && kept.2 == mask.2);
            mask.2
        }).collect()
    }

    #[test]
    fn a_large_view_is_cut_only_in_the_rows_of_its_corners() {
        let _guard = exclusive();
        let clip = [100., 50., 200., 300.];
        let whole = vec![rect(100., 50., 200., 300.)];
        let top = rect(100., 50., 200., 31.);
        assert_eq!(cut_bands(clip, [30., 20., 0., 0.], false, 1., false), [top]);
        assert_eq!(cut_bands(clip, [0., 30., 0., 40.], false, 1., false), [top, rect(100., 309., 200., 41.)]);
        assert_eq!(cut_bands(clip, [30., 20., 0., 0.], false, 2., false), [rect(100., 50., 200., 30.5)]);
        assert_eq!(cut_bands(clip, [30., 20., 0., 0.], true, 1., false), [rect(100., 50., 200., 49.)]);
        assert_eq!(cut_bands(clip, [30., 20., 0., 0.], false, 1., true), whole);
        assert_eq!(cut_bands(clip, [150.; 4], false, 1., false), whole);
        assert_eq!(cut_bands([100., 50., 60., 80.], [20.; 4], false, 1., false), [rect(100., 50., 60., 80.)]);
        assert_eq!(cut_bands([100.25, 50., 200., 300.], [30.; 4], false, 1., false).len(), 1);
        assert_eq!(cut_bands([100.5, 50., 200., 300.], [30.; 4], false, 2., false).len(), 2);
        reset();
    }

    #[test]
    fn specks_overlap_like_single_quads() {
        let _guard = exclusive();
        let row = |count: usize, step: f32| (0..count).map(|i| LoomSpeck { x: 5. + i as f32 * step, y: 7., w: 1., h: 1., color: 0xffffffff }).collect::<Vec<_>>();
        for (specks, meet) in [(row(2, 3.), false), (row(2, 0.5), true), (row(MAX_COMPARED, 3.), false), (row(MAX_COMPARED + 1, 3.), true)] {
            let whole = |record: &dyn Fn()| {
                reset();
                start();
                record();
                STAGE.with_borrow(|s| covered(&s.frame.items).filter(|covered| covered.1).map(|covered| covered.0))
            };
            let single = whole(&|| for s in &specks {
                loom_quad(s.x, s.y, s.w, s.h, 0., 0., 0., 0., s.color, 0., 0);
            });
            assert_eq!(single.is_some(), meet);
            assert_eq!(whole(&|| loom_specks(specks.as_slice().into())), single);
        }
        reset();
    }

    #[test]
    fn nested_layers_stop_at_the_deepest_level() {
        let _guard = exclusive();
        reset();
        start();
        for _ in 0..MAX_DEPTH {
            assert!(loom_fade_begin());
        }
        assert!(!loom_fade_begin());
        reset();
    }
}

#[cfg(all(test, feature = "capture"))]
mod shots {
    use super::*;
    use super::super::{STAGE, loom_blend, loom_clip_pop, loom_clip_push, loom_group_begin, loom_group_end, loom_group_next, loom_path_begin, loom_path_close, loom_path_fill, loom_path_line, loom_path_move, loom_quad, loom_smooth_corners, loom_text_paint};
    use super::super::soft::{loom_turn_begin, loom_turn_end};
    use crate::desktop::{blend::capture::{near, quad, shot, shot_at}, text::{loom_text_begin, loom_text_end, loom_text_line, loom_text_span}};
    use std::cell::Cell;

    fn card(badge: Option<f32>) {
        quad(0., 0., 60., 0xffffffff);
        loom_round_begin();
        loom_quad(10., 10., 40., 40., 16., 16., 16., 16., 0x3060c0ff, 0., 0);
        if let Some(place) = badge {
            loom_path_begin();
            loom_path_move(place, place);
            for (x, y) in [(place + 6., place), (place + 6., place + 6.), (place, place + 6.)] {
                loom_path_line(x, y);
            }
            loom_path_close();
            loom_path_fill(0xffff00ff, false);
        }
        loom_round_end(10., 10., 40., 40., 16., 16., 16., 16., false);
    }

    #[test]
    fn a_badge_inside_the_curve_leaves_the_edge_of_its_card_alone() {
        let plain = shot("card", 60., || card(None));
        for (name, place, badged) in [("deep", 24., shot("deep", 60., || card(Some(24.)))), ("near", 18., shot("near", 60., || card(Some(18.))))] {
            for (x, y, pixel) in badged.enumerate_pixels() {
                let covers = |at: u32| (place * 2. ..(place + 6.) * 2.).contains(&(at as f32));
                let expected = if covers(x) && covers(y) { [255, 255, 0, 255] } else { plain.get_pixel(x, y).0 };
                assert_eq!(pixel.0, expected, "{name} {x} {y}");
            }
        }
        let outside = shot("outside", 60., || card(Some(10.)));
        near(&outside, 10., 10., 0xffffff, 0).unwrap();
        near(&outside, 15.5, 15.5, 0xffff00, 0).unwrap();
    }

    thread_local! {
        static LOOK: Cell<(bool, u32, f32)> = const { Cell::new((false, 0, 0.)) };
    }

    fn faded_words() {
        let (is_whole, behind, opacity) = LOOK.get();
        let height = if is_whole { 60. } else { 30. };
        for top in (0..60).step_by(height as usize) {
            loom_quad(0., top as f32, 60., height, 0., 0., 0., 0., behind, 0., 0);
        }
        loom_text_begin();
        loom_text_span(c"Words".into(), c".SystemUIFont".into(), 14., 400., 0, 0x102030ff, 0., 0.);
        loom_text_line(0, 5, false, 0, 0);
        let words = loom_text_end();
        assert!(words != 0 && loom_fade_begin());
        loom_quad(6.25, 6.5, 44., 44., 9., 9., 9., 9., 0xf0c040ff, 1.5, 0x903010ff);
        loom_quad(30., 24., 26., 26., 13., 13., 13., 13., 0x2060e080, 0., 0);
        loom_text_paint(words, 0, 8., 28., 1., 1., false, 0);
        loom_text_paint(words, 0, 8., 56., 1., 1., false, 0);
        assert!(loom_fade_end(opacity));
        let is_grouped = STAGE.with_borrow(|s| s.frame.items.iter().any(|item| matches!(item.shape, Shape::Group(..))));
        assert_eq!(is_grouped, !is_whole);
    }

    #[test]
    fn a_fade_over_a_plain_color_looks_the_same_without_a_group() {
        for behind in [0xffffffff, 0x000000ff, 0x1c5a9eff] {
            for opacity in [0.03, 0.35, 0.7, 0.98] {
                let [plain, grouped] = [true, false].map(|is_whole| {
                    LOOK.set((is_whole, behind, opacity));
                    shot("fade", 60., faded_words)
                });
                let most = plain.pixels().zip(grouped.pixels()).flat_map(|(a, b)| a.0.into_iter().zip(b.0)).map(|(a, b)| a.abs_diff(b)).max().unwrap();
                assert!(most <= 1, "{behind:08x} {opacity} {most}");
                assert!(plain.pixels().any(|pixel| pixel != plain.get_pixel(0, 0)));
            }
        }
    }

    fn clipped_fade(edge: f32) {
        quad(0., 0., 60., 0x1c5a9eff);
        loom_clip_push(edge, edge, 30., 30.);
        assert!(loom_fade_begin());
        quad(5., 5., 50., 0xff2020ff);
        quad(9., 9., 20., 0x20ff20ff);
        assert!(loom_fade_end(0.004));
        loom_clip_pop();
    }

    #[test]
    fn a_fade_covers_a_clip_that_ends_between_two_pixels() {
        fn turned() {
            quad(0., 0., 60., 0x1c5a9eff);
            assert!(loom_turn_begin());
            clipped_fade(11.3);
            assert!(loom_turn_end(0., 1., -1., 0., 60., 0., 1.));
        }
        let scenes: [(f32, fn()); 5] = [(1., || clipped_fade(10.5)), (1.25, || clipped_fade(11.)), (1.5, || clipped_fade(11.)), (2., || clipped_fade(10.75)), (2., turned)];
        for (index, (scale, draw)) in scenes.into_iter().enumerate() {
            let shot = shot_at("clipped", 60., scale, draw);
            let page = image::Rgba([0x1c, 0x5a, 0x9e, 0xff]);
            let most = shot.pixels().flat_map(|pixel| pixel.0.into_iter().zip(page.0)).map(|(a, b)| a.abs_diff(b)).max().unwrap();
            assert!(most <= 2, "{index} {most}");
        }
    }

    const SHEET: [f32; 4] = [10., 20., 130., 120.];

    fn leaf(points: [(f32, f32); 3], color: u32) {
        loom_path_begin();
        loom_path_move(points[0].0, points[0].1);
        for (x, y) in &points[1..] {
            loom_path_line(*x, *y);
        }
        loom_path_close();
        loom_path_fill(color, false);
    }

    fn below() {
        for i in 0..8 {
            quad(i as f32 * 19., i as f32 * 19., 40., [0xffcc00ff, 0x2090e0ff, 0xffffffff][i % 3]);
        }
    }

    fn sheet(radii: [f32; 4]) {
        let ([x, y, w, h], [a, b, c, d]) = (SHEET, radii);
        loom_quad(x, y, w, h, a, b, c, d, 0xf0f0f0ff, 0., 0);
        leaf([(x, y), (x + w, y), (x, y + h)], 0xd03060c0);
        leaf([(x + w, y + h), (x + 40., y + h), (x + w, y + 30.)], 0x30a06080);
        assert!(loom_fade_begin());
        quad(x + 20., y + 40., 40., 0x00a0ffff);
        quad(x - 5., y + 50., 40., 0xff8000ff);
        assert!(loom_fade_end(0.5));
        loom_quad(x + w - 30., y, 30., h, 0., 0., 0., 0., 0x00000040, 1., 0x000000ff);
    }

    fn in_rows(radii: [f32; 4], smooth: bool) {
        let ([x, y, w, h], [a, b, c, d]) = (SHEET, radii);
        below();
        loom_clip_push(x, y, w, h);
        loom_round_begin();
        sheet(radii);
        loom_round_end(x, y, w, h, a, b, c, d, smooth);
        loom_clip_pop();
        quad(70., 5., 30., 0x8000ff80);
    }

    fn at_once(radii: [f32; 4], smooth: bool) {
        let ([x, y, w, h], [a, b, c, d]) = (SHEET, radii);
        below();
        assert!(loom_group_begin(x, y, w, h, false));
        sheet(radii);
        loom_group_next();
        loom_smooth_corners(smooth);
        loom_quad(x, y, w, h, a, b, c, d, 0x000000ff, 0., 0);
        loom_group_end(0, 1.);
        quad(70., 5., 30., 0x8000ff80);
    }

    #[test]
    fn rows_of_corners_are_cut_like_the_whole_view() {
        let pairs: [(fn(), fn()); 4] = [
            (|| in_rows([24.; 4], false), || at_once([24.; 4], false)),
            (|| in_rows([30., 12., 0., 0.], false), || at_once([30., 12., 0., 0.], false)),
            (|| in_rows([0., 0., 9.5, 21.25], false), || at_once([0., 0., 9.5, 21.25], false)),
            (|| in_rows([22., 0., 14., 0.], true), || at_once([22., 0., 14., 0.], true)),
        ];
        for (index, (rows, whole)) in pairs.into_iter().enumerate() {
            let (rows, whole) = (shot("rows", 150., rows), shot("whole", 150., whole));
            let different = rows.enumerate_pixels().zip(whole.pixels()).filter(|((.., a), b)| a != b).map(|((x, y, a), b)| (x, y, a.0, b.0));
            assert_eq!(different.take(3).collect::<Vec<_>>(), [], "{index}");
        }
    }

    #[test]
    fn a_view_is_mixed_like_a_box() {
        fn base() {
            quad(0., 0., 60., 0xffcc00ff);
        }
        let boxed = shot("mixed-box", 60., || {
            base();
            loom_blend(1, true);
            quad(10., 10., 40., 0x00a0ff80);
        });
        let whole = shot("mixed-view", 60., || {
            base();
            assert!(loom_fade_begin());
            quad(10., 10., 40., 0xff0000ff);
            quad(10., 10., 40., 0x00a0ffff);
            assert!(loom_mix_end(1, true, 128. / 255.));
        });
        let most = boxed.pixels().zip(whole.pixels()).flat_map(|(a, b)| a.0.into_iter().zip(b.0)).map(|(a, b)| a.abs_diff(b)).max().unwrap();
        assert!(most <= 3, "{most}");
        near(&whole, 5., 5., 0xffcc00, 1).unwrap();
    }

    #[test]
    fn a_faded_view_hides_what_its_parts_cover_under_a_round_clip() {
        let shot = shot("layers", 60., || {
            quad(0., 0., 60., 0xffffffff);
            loom_round_begin();
            assert!(loom_fade_begin());
            quad(10., 10., 30., 0xff0000ff);
            loom_path_begin();
            loom_path_move(20., 20.);
            for (x, y) in [(50., 20.), (50., 50.), (20., 50.)] {
                loom_path_line(x, y);
            }
            loom_path_close();
            loom_path_fill(0x0000ffff, false);
            assert!(loom_fade_end(0.5));
            loom_quad(0., 0., 5., 5., 0., 0., 0., 0., 0x00ff00ff, 0., 0);
            loom_round_end(10., 10., 40., 40., 0., 0., 20., 0., false);
        });
        for (x, y, color) in [(12., 12., 0xff8080), (30., 30., 0x8080ff), (48., 30., 0x8080ff), (49., 49., 0xffffff), (5., 30., 0xffffff), (2., 2., 0x00ff00)] {
            near(&shot, x, y, color, 2).unwrap();
        }
    }
}
