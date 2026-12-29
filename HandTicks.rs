
pub(super) const HAND_INPUT: &str = "4c4f4f4d06000b000468616e6401780179056375727665086475726174696f6e0672657065617408726f746174696f6e0573696e63650574696d6573066c696e65617202020203060405060708090000000000010400051d0005010a0003300b0003305500080004000000000000e03f04000000000000e03f48000801050a0302020602030003d005030206020300030200000000070000";
const HAND: Page = Page { document: HAND_INPUT, ..PAGE };

thread_local!(pub(super) static BUNDLED_HAND: Cell<bool> = const { Cell::new(true) });
struct HandImage;

impl HandImage {
    fn install() -> Self {
        extern "C" fn image(
            _: safer_ffi::prelude::char_p::Raw, _: safer_ffi::prelude::char_p::Raw,
            _: f64, _: f64, _: f64, _: u32,
        ) -> media::named_pictures::HostPicture {
            let mut pixels = [0u8; 24 * 24 * 4];
            for y in 2..14 {
                let left = (y * 24 + 11) * 4;
                pixels[left..left + 8].fill(255);
            }
            let made = media::loom_image_derive(pixels.as_slice().into(), 24);
            media::named_pictures::HostPicture { id: made.id, ticket: made.ticket, width: 24., height: 24., ..Default::default() }
        }
        media::named_pictures::loom_host_page_image_source(Some(image));
        Self
    }
}

impl Drop for HandImage {
    fn drop(&mut self) {
        BUNDLED_HAND.set(true);
        REFUSES.set(false);
        media::named_pictures::loom_host_page_image_source(None);
    }
}

#[test]
fn a_clock_hand_of_a_rust_page_turns_without_calling_the_app() {
    let _guard = exclusive();
    let _image = HandImage::install();
    for refuses in [true, false] {
        REFUSES.set(refuses);
        let mut stand = PageStand::new(HAND, 2.);
        stand.0.pass(moment(1));
        let mut last = stand.0.pixels();
        let (staged, advanced) = (STAGED.get(), ADVANCED.get());
        for step in 2..=26 {
            stand.0.pass(moment(step));
            let shown = stand.0.pixels();
            assert!(shown != last, "hand stopped at step {step}, refuses {refuses}");
            last = shown;
        }
        let calls = (STAGED.get() - staged, ADVANCED.get() - advanced);
        if refuses {
            assert!(calls.0 >= 25 && calls.1 >= 25, "25 turns with full frames, staged and advanced {calls:?}");
        } else {
            assert_eq!(calls, (0, 0), "25 turns in one second, staged and advanced");
        }
    }
}

#[test]
fn a_clock_hand_of_a_rust_page_shows_what_a_whole_frame_shows() {
    let _guard = exclusive();
    let _image = HandImage::install();
    let times = [10.125, 10.25, 10.417, 10.5, 10.75, 10.999_999, 12., 13.000_001, 13.381];
    for (page, scale) in [
        (HAND, 1.),
        (Page { at: [3.25, 7.5, 1., 1.], ..HAND }, 1.5),
        (Page { at: [-4., 1., 1., 0.5], back: 0x2040_60ff, ..HAND }, 2.),
    ] {
        let mut stand = PageStand::new(page, scale);
        let frames = times.map(|time| {
            stand.0.pass(time);
            stand.0.pixels()
        });
        drop(stand);
        assert!(frames[0] != frames[1] && frames[1] != frames[3], "hand did not move at scale {scale}");
        for (time, shown) in times.into_iter().zip(frames) {
            assert!(page_without_turns(page, scale, time) == shown, "clock hand at {time}, scale {scale}");
        }
    }
}

#[test]
fn a_clock_hand_of_a_rust_page_keeps_the_limit_on_a_user_loop() {
    let _guard = exclusive();
    let _image = HandImage::install();
    BUNDLED_HAND.set(false);
    let mut stand = PageStand::new(HAND, 1.);
    stand.0.pass(moment(1));
    let before = ADVANCED.get();
    for step in 2..12 { stand.0.pass(moment(step)); }
    assert!(ADVANCED.get() > before);
}

#[test]
fn a_clock_hand_of_a_rust_page_follows_a_moved_page_without_advancing_it() {
    let _guard = exclusive();
    let _image = HandImage::install();
    let page = Page { at: [3.25, 1., 1., 1.], ..HAND };
    let mut stand = PageStand::new(HAND, 2.);
    stand.0.pass(10.125);
    let times = [10.25, 10.501, 10.9999, 11., 11.0001, 11.125];
    stand.change(|p| { p.is_late = true; p.at = page.at; });
    let frames = times.map(|t| {
        TEST_TIME.set(Some(t));
        stand.0.repaint();
        stand.0.pixels()
    });
    drop(stand);
    for (time, shown) in times.into_iter().zip(frames) {
        assert!(page_without_turns(page, 2., time) == shown, "moved, late at {time}");
    }
}

pub(super) const PAIR_INPUT: &str = "4c4f4f4d06000c000468616e6401780179056375727665086475726174696f6e0672657065617408726f746174696f6e0573696e63650574696d6573066c696e6561720a746f704c656164696e6702020203060405060708090000000000030400071d0005010a0003160b0003162c0004000000000000e03f2d0004000000000000f83f5500080004000000000000e03f04000000000000e03f48000801050a030c020602030003d0050302060203000302000400071d0005010a0003180b0003182c0003002d0003025500080004000000000000e03f04000000000000e03f48000801050a0302020602030003d0050302060203000302000200050200050b0a00031c0b00031c2c000400000000002044402d00040000000000403440020001020000070000";

#[test]
fn a_clock_hand_of_a_rust_page_keeps_both_centres_and_both_periods() {
    let _guard = exclusive();
    let _image = HandImage::install();
    let page = Page { document: PAIR_INPUT, at: [3.25, 1., 1., 1.], ..PAGE };
    let mut stand = PageStand::new(page, 2.);
    stand.0.pass(10.125);
    let before = ADVANCED.get();
    let times = [10.25, 10.501, 10.9599, 11., 11.0401, 11.125, 12.125, 17.125];
    let frames = times.map(|t| {
        stand.0.pass(t);
        stand.0.pixels()
    });
    let count = ADVANCED.get() - before;
    eprintln!("two hands advanced {count} times");
    drop(stand);
    assert!(frames[0] != frames[1], "the fast hand");
    assert!(frames[5] != frames[6], "the slow hand");
    assert!(frames[5] == frames[7], "the common period");
    for (time, shown) in times.into_iter().zip(frames) {
        assert!(page_without_turns(page, 2., time) == shown, "pair at {time}");
    }
    assert_eq!(count, 0, "page advances for the pair");
}

#[test]
fn a_clock_hand_of_a_rust_page_follows_a_new_scale_at_each_paint() {
    let _guard = exclusive();
    let _image = HandImage::install();
    let mut stand = PageStand::new(HAND, 2.);
    stand.0.pass(10.125);
    let moments = [(10.25, 1.25), (10.501, 1.5), (10.9999, 1.25), (11., 1.5), (11.0001, 1.), (11.125, 1.25)];
    let frames = moments.map(|(t, zoom)| {
        let page = Page { at: [3.25, 1., zoom, 1.], ..HAND };
        stand.change(|p| { p.is_late = true; p.at = page.at; });
        TEST_TIME.set(Some(t));
        stand.0.repaint();
        (page, stand.0.pixels())
    });
    drop(stand);
    for ((time, zoom), (page, shown)) in moments.into_iter().zip(frames) {
        let expected = page_without_turns(page, 2., time);
        let diff = shown.iter().zip(&expected).filter(|(a,b)| a != b).count();
        assert_eq!(diff, 0, "zoom {zoom} late at {time}");
    }
}

#[test]
fn a_clock_hand_of_a_rust_page_at_the_boundary_samples_only_when_due() {
    let _guard = exclusive();
    let _image = HandImage::install();
    let page = Page { document: PAIR_INPUT, at: [3.25, 1., 1., 1.], ..PAGE };
    let times = [10.25, 10.501, 10.9999, 11., 11.0001, 11.125, 12.125, 17.125];
    let sample = |refuse: bool| {
        REFUSES.set(refuse);
        let mut stand = PageStand::new(page, 2.);
        stand.0.pass(10.125);
        times.map(|t| {
            stand.0.pass(t);
            stand.0.pixels()
        })
    };
    let full = sample(true);
    let shown = sample(false);
    for (i,t) in times.iter().enumerate() {
        let diff = full[i].iter().zip(&shown[i]).filter(|(a,b)| a != b).count();
        eprintln!("diff {t} same ticks: {diff} full changed {} replay changed {}",i==0 || full[i] != full[i-1],i==0 || shown[i] != shown[i-1]);
        assert_eq!(diff, 0, "same ticks at {t}");
    }
}
