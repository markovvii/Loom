use super::{Fill, Frame, Group, Item, Shape, Stage, stage};
use crate::desktop::{media::Draw, window::loom_host_redraw};
use gpui::{Bounds, Pixels, Point, point, px};
use safer_ffi::prelude::*;
use std::{rc::Rc, sync::Arc};

#[derive(Default)]
pub(super) struct Replay {
    number: u32,
    last: Option<Rc<Frame>>,
    open: Option<Open>,
}

struct Open {
    start: usize,
    depth: usize,
    outer: Bounds<Pixels>,
    is_whole: bool,
}

#[derive_ReprC]
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LoomStretch {
    pub start: u32,
    pub end: u32,
    pub whole: bool,
}

impl Replay {
    pub(super) fn begin(&mut self) {
        self.number = self.number.wrapping_add(1);
        self.open = None;
    }

    pub(super) fn keep(&mut self, frame: Option<Rc<Frame>>) -> Option<Rc<Frame>> {
        self.open = None;
        std::mem::replace(&mut self.last, frame)
    }

    pub(super) fn lose(&mut self) {
        if let Some(open) = &mut self.open {
            open.is_whole = false;
        }
    }

    pub(super) fn look_behind(&mut self, item: usize) {
        if self.open.as_ref().is_some_and(|open| item < open.start) {
            self.lose();
        }
    }

    pub(super) fn cut(&mut self, whole: &Bounds<Pixels>, clip: &Bounds<Pixels>) {
        if self.open.as_ref().is_some_and(|open| *clip == open.outer) && (!is_within(whole, clip) || whole == clip) {
            self.lose();
        }
    }

    pub(super) fn cull(&mut self, clip: Option<&Bounds<Pixels>>) {
        if self.open.as_ref().is_some_and(|open| clip.is_none_or(|clip| *clip == open.outer)) {
            self.lose();
        }
    }
}

fn is_within(inner: &Bounds<Pixels>, outer: &Bounds<Pixels>) -> bool {
    inner.left() >= outer.left() && inner.top() >= outer.top() && inner.right() <= outer.right() && inner.bottom() <= outer.bottom()
}

fn moves(item: &Item) -> bool {
    match &item.shape {
        Shape::Quad(..) | Shape::Shadow(..) | Shape::Text(..) | Shape::Image(_) => true,
        Shape::Group(group, _) => matches!(group, Group::Keep { .. } | Group::Mask),
        _ => false,
    }
}

fn moved(shape: &Shape, by: Point<Pixels>, stops: impl FnOnce(u32, u16) -> u32) -> Option<Shape> {
    Some(match shape {
        Shape::Quad(bounds, radii, fill, border, color) => {
            let fill = match *fill {
                Fill::Gradient { angle, start, len } => Fill::Gradient { angle, start: stops(start, len), len },
                solid => solid,
            };
            Shape::Quad(*bounds + by, *radii, fill, *border, *color)
        }
        Shape::Shadow(bounds, radii, shadow) => Shape::Shadow(*bounds + by, *radii, shadow.clone()),
        Shape::Text(id, line, x, baseline, scale, zooms, opacity, ink) => {
            Shape::Text(*id, *line, x + f32::from(by.x), baseline + f32::from(by.y), *scale, *zooms, *opacity, *ink)
        }
        Shape::Image(draw) => Shape::Image(Draw { bounds: draw.bounds + by, image: draw.image + by, radii: draw.radii, opacity: draw.opacity, data: Arc::clone(&draw.data) }),
        Shape::Group(group, bounds) => Shape::Group(*group, *bounds + by),
        _ => return None,
    })
}

impl Stage {
    fn is_layered(&self) -> bool {
        self.depth() > 0 || self.layers.is_open()
    }

    fn replay(&mut self, start: usize, end: usize, by: Point<Pixels>) -> Option<LoomStretch> {
        let outer = *self.clips.last()?;
        let last = self.replay.last.clone()?;
        let items = last.items.get(start..end)?;
        if self.is_layered() || self.replay.open.is_some() || self.blend.is_some() || self.frame.items.len() + items.len() > super::MAX_ITEMS {
            return None;
        }
        let from = self.frame.items.len();
        for item in items {
            let mut shape = moved(&item.shape, by, |start, len| {
                let at = self.frame.stops.len() as u32;
                self.frame.stops.extend_from_slice(&last.stops[start as usize..start as usize + len as usize]);
                at
            })?;
            if let Shape::Text(_, _, _, _, scale, zooms, ..) = &mut shape {
                *zooms = self.zooms(*scale);
            }
            let clip = if item.clip == outer { outer } else { item.clip + by };
            if clip != outer && !is_within(&clip, &outer) {
                return None;
            }
            self.frame.items.push(Item { clip, shape, curve: item.curve });
        }
        Some(LoomStretch { start: from as u32, end: self.frame.items.len() as u32, whole: true })
    }
}

#[ffi_export]
pub fn loom_replay_number() -> u32 {
    stage(|s| s.replay.number)
}

#[ffi_export]
pub fn loom_record_begin() {
    stage(|s| {
        let outer = s.clips.last().copied().unwrap_or_default();
        let is_whole = !s.is_layered() && s.blend.is_none() && s.stops.is_empty() && !outer.is_empty();
        s.replay.open = Some(Open { start: s.frame.items.len(), depth: s.clips.len(), outer, is_whole });
    });
}

#[ffi_export]
pub fn loom_record_end() -> LoomStretch {
    stage(|s| {
        let Some(open) = s.replay.open.take() else { return LoomStretch::default() };
        let items = s.frame.items.get(open.start..).unwrap_or_default();
        let whole = open.is_whole && open.depth == s.clips.len() && s.clips.last() == Some(&open.outer) && !s.is_layered() && items.iter().all(moves);
        LoomStretch { start: open.start as u32, end: s.frame.items.len() as u32, whole }
    })
}

#[ffi_export]
pub fn loom_replay(number: u32, start: u32, end: u32, dx: f32, dy: f32) -> LoomStretch {
    let (shown, zooms) = stage(|s| {
        if s.replay.number != number.wrapping_add(1) {
            return (LoomStretch::default(), false);
        }
        let (items, stops, scales) = (s.frame.items.len(), s.frame.stops.len(), s.text_scales[0].len());
        let Some(shown) = s.replay(start as usize, end as usize, point(px(dx), px(dy))) else {
            s.frame.items.truncate(items);
            s.frame.stops.truncate(stops);
            s.text_scales[0].truncate(scales);
            return (LoomStretch::default(), false);
        };
        (shown, s.frame.items[items..].iter().any(|item| matches!(item.shape, Shape::Text(_, _, _, _, _, true, ..))))
    });
    if zooms {
        loom_host_redraw();
    }
    shown
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::desktop::stage::{Scene, begin, end, layer::{loom_fade_begin, loom_fade_end}, loom_clip_pop, loom_clip_push, loom_quad, rect, reset};

    fn frame(record: impl FnOnce()) -> Scene {
        begin(rect(0., 0., 200., 200.), 1.);
        loom_quad(0., 0., 200., 200., 0., 0., 0., 0., 0x101010ff, 0., 0);
        record();
        end()
    }

    fn row(y: f32) {
        loom_quad(10., y, 100., 40., 6., 6., 6., 6., 0x3390ecff, 0., 0);
        loom_clip_push(20., y + 5., 50., 20.);
        loom_quad(15., y, 80., 30., 0., 0., 0., 0., 0xff0000ff, 0., 0);
        loom_clip_pop();
    }

    fn recorded(paint: impl FnOnce()) -> LoomStretch {
        loom_record_begin();
        paint();
        loom_record_end()
    }

    fn places(scene: &Scene) -> Vec<(Bounds<Pixels>, Bounds<Pixels>)> {
        scene
            .items()
            .iter()
            .map(|item| match &item.shape {
                Shape::Quad(bounds, ..) => (item.clip, *bounds),
                _ => panic!("only quads are recorded here"),
            })
            .collect()
    }

    #[test]
    fn a_replayed_row_matches_a_painted_one() {
        reset();
        let (mut row_at, mut number) = (LoomStretch::default(), 0);
        frame(|| {
            row_at = recorded(|| row(50.));
            number = loom_replay_number();
        });
        assert!(row_at.whole);
        let replayed = frame(|| assert!(loom_replay(number, row_at.start, row_at.end, 0., -20.).whole));
        let painted = frame(|| row(30.));
        assert_eq!(places(&replayed), places(&painted));
        assert_eq!(places(&replayed).len(), 3);
        reset();
    }

    #[test]
    fn a_replayed_picture_keeps_its_opacity() {
        reset();
        let pixels = gpui::BgraImage::from_bgra(1, 1, vec![0, 0, 255, 255]).unwrap();
        let data = Arc::new(gpui::RenderImage::from_frames([gpui::ImageFrame { image: pixels, delay: std::time::Duration::ZERO }]));
        let picture = |y: f32| {
            let whole = rect(10., y, 40., 40.);
            crate::desktop::stage::image(Draw { opacity: 0.5, ..Draw::whole(whole, data.clone()) });
        };
        let (mut row_at, mut number) = (LoomStretch::default(), 0);
        frame(|| {
            row_at = recorded(|| picture(50.));
            number = loom_replay_number();
        });
        let replayed = frame(|| assert!(loom_replay(number, row_at.start, row_at.end, 0., -20.).whole));
        let painted = frame(|| picture(30.));
        assert!(replayed.items()[1].shape == painted.items()[1].shape);
        reset();
    }

    #[test]
    fn only_the_last_frame_is_replayed() {
        reset();
        let (mut row_at, mut number) = (LoomStretch::default(), 0);
        frame(|| {
            row_at = recorded(|| row(50.));
            number = loom_replay_number();
        });
        frame(|| {});
        let scene = frame(|| assert!(!loom_replay(number, row_at.start, row_at.end, 0., 0.).whole));
        assert_eq!(scene.items().len(), 1);
        reset();
    }

    #[test]
    fn a_row_cut_by_the_window_is_not_whole() {
        reset();
        frame(|| assert!(!recorded(|| row(-10.)).whole));
        frame(|| assert!(!recorded(|| row(300.)).whole));
        reset();
    }

    #[test]
    fn a_row_moved_across_the_edge_is_painted_again() {
        reset();
        let (mut row_at, mut number) = (LoomStretch::default(), 0);
        frame(|| {
            row_at = recorded(|| row(50.));
            number = loom_replay_number();
        });
        let scene = frame(|| assert!(!loom_replay(number, row_at.start, row_at.end, 0., -60.).whole));
        assert_eq!(scene.items().len(), 1);
        reset();
    }

    #[test]
    fn a_fade_that_takes_the_color_behind_the_row_is_not_whole() {
        let faded = || {
            assert!(loom_fade_begin());
            loom_quad(20., 50., 20., 20., 0., 0., 0., 0., 0xff0000ff, 0., 0);
            loom_quad(30., 60., 20., 20., 0., 0., 0., 0., 0xff0000ff, 0., 0);
            assert!(loom_fade_end(0.5));
        };
        reset();
        frame(|| assert!(!recorded(faded).whole));
        frame(|| {
            assert!(recorded(|| {
                loom_quad(10., 40., 100., 60., 0., 0., 0., 0., 0x203040ff, 0., 0);
                faded();
            }).whole);
        });
        reset();
    }

    #[test]
    fn a_picture_hidden_by_an_inner_clip_keeps_the_row_whole() {
        reset();
        frame(|| {
            let kept = recorded(|| {
                loom_clip_push(20., 50., 20., 20.);
                loom_quad(100., 50., 20., 20., 0., 0., 0., 0., 0xff0000ff, 0., 0);
                loom_clip_pop();
            });
            assert!(kept.whole);
        });
        reset();
    }
}
