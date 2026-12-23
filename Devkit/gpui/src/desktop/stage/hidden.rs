use super::{Fill, Item, Shape};
use crate::desktop::blur::REACH;
use gpui::{Bounds, CornerCurve, Corners, Edges, Pixels, point, px};

const ARC_INSET: f32 = 0.3;

impl Item {
    pub(super) fn hidden_by(&self, next: &Item, scale: f32) -> Option<Bounds<Pixels>> {
        let Shape::Shadow(casts, _, shadow) = &self.shape else { return None };
        let Shape::Quad(bounds, radii, Fill::Solid(color), edges, _) = &next.shape else { return None };
        if shadow.inset || color.a < 1. {
            return None;
        }
        let Corners { top_left, top_right, bottom_right, bottom_left } = *radii;
        let Edges { top, right, bottom, left } = *edges;
        let radius = top_left.max(top_right).max(bottom_right).max(bottom_left);
        let border = top.max(right).max(bottom).max(left);
        let corner = if next.curve == CornerCurve::Circular { radius * ARC_INSET } else { radius };
        let inner = bounds.dilate(-(corner + border + px(1. / scale))).intersect(&next.clip).intersect(&self.clip);
        let near = |at: Pixels| px((f32::from(at) * scale).ceil() / scale);
        let far = |at: Pixels| px((f32::from(at) * scale).floor() / scale);
        let (left, top, right, bottom) = (near(inner.left()), near(inner.top()), far(inner.right()), far(inner.bottom()));
        let hidden = (right > left && bottom > top).then(|| Bounds::from_corners(point(left, top), point(right, bottom)))?;
        let drawn = (*casts + shadow.offset).dilate(shadow.spread_radius + shadow.blur_radius * REACH).intersect(&self.clip);
        (area(hidden) * 2. >= area(drawn)).then_some(hidden)
    }
}

fn area(bounds: Bounds<Pixels>) -> f32 {
    f32::from(bounds.size.width) * f32::from(bounds.size.height)
}

pub(super) fn around(whole: Bounds<Pixels>, hidden: Bounds<Pixels>) -> impl Iterator<Item = Bounds<Pixels>> {
    let (left, top, right, bottom) = (whole.left(), whole.top(), whole.right(), whole.bottom());
    let strips = [
        (left, top, right, hidden.top()),
        (left, hidden.top(), hidden.left(), hidden.bottom()),
        (hidden.right(), hidden.top(), right, hidden.bottom()),
        (left, hidden.bottom(), right, bottom),
    ];
    strips.into_iter().filter(|(left, top, right, bottom)| right > left && bottom > top).map(|(a, b, c, d)| Bounds::from_corners(point(a, b), point(c, d)))
}

#[cfg(all(test, feature = "capture"))]
mod tests {
    use super::*;
    use super::super::{STAGE, Scene, begin, end, loom_clip_pop, loom_clip_push, loom_gradient, loom_gradient_stop, loom_quad, loom_shadow, loom_smooth_corners, rect, reset};
    use crate::desktop::media::tests::exclusive;
    use gpui::{AppContext, Context, HeadlessAppContext, IntoElement, Render, Styled, Window, canvas, size};
    use std::sync::Arc;

    const SCALES: [f32; 6] = [1., 1.1, 1.25, 1.5, 1.75, 2.];
    const WIDE: f32 = 180.;
    const HIGH: f32 = 150.;
    const SIDES: (f32, f32) = (140., 110.);

    #[derive(Clone, Copy)]
    struct Card {
        at: (f32, f32),
        radius: f32,
        smooth: bool,
        border: f32,
        color: u32,
        gradient: &'static [u32],
        clip: Option<[f32; 4]>,
        inset: bool,
        blur: f32,
    }

    const CARD: Card = Card { at: (20., 16.), radius: 12., smooth: false, border: 0., color: 0x3390ecff, gradient: &[], clip: None, inset: false, blur: 2. };

    struct Shown(Scene);

    impl Render for Shown {
        fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
            let scene = self.0.clone();
            canvas(|_, _, _| {}, move |_, _, window: &mut Window, _: &mut gpui::App| scene.paint(window)).size_full()
        }
    }

    fn record(card: Card, scale: f32, apart: bool) {
        reset();
        begin(rect(0., 0., WIDE, HIGH), scale);
        loom_quad(0., 0., WIDE, HIGH, 0., 0., 0., 0., 0xe8e2d0ff, 0., 0);
        let ((x, y), (w, h), r) = (card.at, SIDES, card.radius);
        loom_smooth_corners(card.smooth);
        loom_shadow(x, y, w, h, r, r, r, r, 1., 3., card.blur, 0., card.inset, 0x000000a0);
        if apart {
            loom_quad(0., 0., 1., 1., 0., 0., 0., 0., 0, 0., 0);
            STAGE.with_borrow(|s| assert_eq!(s.frame.items.len(), 3));
        }
        if let Some([x, y, w, h]) = card.clip {
            loom_clip_push(x, y, w, h);
        }
        if !card.gradient.is_empty() {
            loom_gradient(60.);
        }
        for (i, color) in card.gradient.iter().enumerate() {
            loom_gradient_stop(i as f32 / (card.gradient.len() - 1) as f32, *color);
        }
        loom_smooth_corners(card.smooth);
        loom_quad(x, y, w, h, r, r, r, r, card.color, card.border, 0xff000080);
        if card.clip.is_some() {
            loom_clip_pop();
        }
    }

    fn picture(card: Card, scale: f32, apart: bool) -> Vec<u8> {
        record(card, scale, apart);
        let scene = end();
        let mut cx = HeadlessAppContext::with_platform(gpui_platform::current_text_system(), Arc::new(()), gpui_platform::current_headless_renderer);
        let window = cx.open_window(size(px(WIDE), px(HIGH)), |_, cx| cx.new(|_| Shown(scene))).unwrap();
        cx.simulate_window_scale_factor_change(window.into(), scale);
        cx.update_window(window.into(), |_, window, cx| {
            assert_eq!(window.scale_factor(), scale);
            window.draw(cx).clear(cx);
        }).unwrap();
        cx.capture_screenshot(window.into()).unwrap().into_bytes()
    }

    fn hidden(card: Card, scale: f32) -> Option<Bounds<Pixels>> {
        record(card, scale, false);
        STAGE.with_borrow(|s| {
            let [_, shadow, quad] = s.frame.items.as_slice() else { panic!("{}", s.frame.items.len()) };
            shadow.hidden_by(quad, scale)
        })
    }

    #[test]
    fn a_shadow_without_its_hidden_part_looks_the_same() {
        let _guard = exclusive();
        let cards = [
            CARD,
            Card { at: (20.3, 16.7), ..CARD },
            Card { radius: 0., ..CARD },
            Card { radius: 24., at: (19.6, 15.45), ..CARD },
            Card { smooth: true, radius: 10., ..CARD },
            Card { blur: 0., ..CARD },
            Card { blur: 14., ..CARD },
            Card { border: 2., ..CARD },
            Card { gradient: &[0x3390ecff, 0xec5533ff], ..CARD },
            Card { clip: Some([24.4, 20.6, 122.2, 97.3]), ..CARD },
            Card { color: 0x3390ec80, ..CARD },
            Card { color: 0, ..CARD },
            Card { gradient: &[0x3390ecff, 0xec553300, 0xec5533ff], ..CARD },
            Card { inset: true, color: 0x3390ec80, ..CARD },
        ];
        for (i, card) in cards.into_iter().enumerate() {
            for scale in SCALES {
                let (whole, cut) = (picture(card, scale, true), picture(card, scale, false));
                let different = whole.chunks(4).zip(cut.chunks(4)).filter(|(a, b)| a != b).count();
                assert_eq!((whole.len(), different), (cut.len(), 0), "card {i} at {scale}");
            }
        }
        assert_ne!(picture(CARD, 1., false), picture(Card { inset: true, ..CARD }, 1., false));
        reset();
    }

    #[test]
    fn only_a_solid_view_right_after_a_shadow_hides_it() {
        let _guard = exclusive();
        for scale in SCALES {
            let whole = hidden(CARD, scale).unwrap();
            assert!(whole.left() > px(20.) && whole.right() < px(160.) && whole.top() > px(16.) && whole.bottom() < px(126.));
            assert!(whole.size.width > px(129.) && whole.size.height > px(99.), "{whole:?}");
            for card in [Card { smooth: true, radius: 8., ..CARD }, Card { border: 2., ..CARD }, Card { radius: 20., ..CARD }, Card { clip: Some([30., 24., 120., 95.]), ..CARD }] {
                let less = hidden(card, scale).unwrap();
                assert!(less.size.width < whole.size.width && less.size.height < whole.size.height);
            }
            for card in [
                Card { color: 0x3390ecfe, ..CARD },
                Card { gradient: &[0x3390ecff, 0xec5533ff], ..CARD },
                Card { inset: true, ..CARD },
                Card { clip: Some([20., 16., 140., 1.]), ..CARD },
                Card { clip: Some([20., 16., 60., 60.]), ..CARD },
                Card { blur: 14., ..CARD },
            ] {
                assert_eq!(hidden(card, scale), None);
            }
        }
        reset();
    }

    #[test]
    fn strips_around_a_hidden_part_meet_without_overlap() {
        let _guard = exclusive();
        for scale in SCALES {
            for step in 0..40 {
                let card = Card { at: (17. + step as f32 * 0.37, 14. + step as f32 * 0.23), ..CARD };
                let (whole, hidden) = (rect(0., 0., WIDE, HIGH), hidden(card, scale).unwrap());
                let pixels = |b: Bounds<Pixels>| {
                    let [a, c] = [b.left(), b.right()].map(|v| (f32::from(v) * scale).round() as i32);
                    let [b, d] = [b.top(), b.bottom()].map(|v| (f32::from(v) * scale).round() as i32);
                    (a, b, c, d)
                };
                for edge in [hidden.left(), hidden.top(), hidden.right(), hidden.bottom()] {
                    let device = f32::from(edge) * scale;
                    assert!((device - device.round()).abs() < 0.001, "{device}");
                }
                let mut seen = vec![0; (WIDE * scale * HIGH * scale * 1.2) as usize];
                let wide = (WIDE * scale).round() as i32;
                for (a, b, c, d) in around(whole, hidden).chain([hidden]).map(pixels) {
                    (b..d).flat_map(|y| (a..c).map(move |x| (y * wide + x) as usize)).for_each(|at| seen[at] += 1);
                }
                let count = (wide * (HIGH * scale).round() as i32) as usize;
                assert!(seen[..count].iter().all(|times| *times == 1), "{scale} {step}");
            }
        }
        let whole = rect(10., 10., 20., 20.);
        assert_eq!(around(whole, whole).count(), 0);
        reset();
    }
}
