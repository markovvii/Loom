
#[test]
fn the_sending_clock_can_travel_outside_and_back() {
    let _guard = exclusive();
    let _image = HandImage::install();
    let page = Page { document: "4c4f4f4d06000b000468616e6401780179056375727665086475726174696f6e0672657065617408726f746174696f6e0573696e63650574696d6573066c696e65617202020203060405060708090000000000010400051d0005010a0003300b0003305500080004000000000000d0bf030048000801050a0302020602030003d005030206020300030200000000070000", ..SENDING };
    let mut stand = PageStand::new(page, 2.);
    stand.0.pass(10.125);
    let first = STAGED.get();
    stand.0.pass(10.16);
    assert_eq!(STAGED.get(), first, "first motion used a whole frame");
    stand.change(|p| p.is_late = true);
    let times = [10.20, 10.375, 10.501, 10.75, 10.985, 11., 11.015, 11.125, 11.375];
    let frames = times.map(|t| {
        TEST_TIME.set(Some(t));
        stand.0.repaint();
        stand.0.pixels()
    });
    drop(stand);
    let reference = times.map(|t| page_without_turns(page, 2., t));
    let diff = |a: &[u8], b: &[u8]| a.iter().zip(b).filter(|(p,q)| p != q).count();
    for (i,t) in times.iter().enumerate() {
        eprintln!("clip {t}  diff {}  from_11 {}  expected_from_11 {}",diff(&frames[i],&reference[i]),diff(&frames[i],&frames[5]),diff(&reference[i],&reference[5]));
    }
    assert!(reference[1] != reference[5], "the validation needs a visible and a hidden sample");
    for (time, shown) in times.into_iter().zip(frames) {
        assert!(page_without_turns(page, 2., time) == shown, "clip at {time}");
    }
}

#[test]
fn the_sending_clock_respects_a_long_rest_and_finite_repeats() {
    let _guard = exclusive();
    let _image = HandImage::install();
    let pause = Page { document: "4c4f4f4d06000b000468616e6401780179056375727665086475726174696f6e0672657065617408726f746174696f6e0573696e63650574696d6573066c696e65617202020203060405060708090000000000010400051d0005010a0003300b0003305500080004000000000000e03f04000000000000e03f48000801050a0314020603033c033c038c0603020603030004cdccccccccccec3f030200000000070000", ..SENDING };
    let finite = Page { document: "4c4f4f4d06000b000468616e6401780179056375727665086475726174696f6e0672657065617408726f746174696f6e0573696e63650574696d6573066c696e65617202020203060405060708090000000000010400051d0005010a0003300b0003305500080004000000000000e03f04000000000000e03f48000801050a030203d00f0602030003d005030206020300030200000000070000", ..SENDING };
    for (page,rest) in [(pause,true), (finite,false)] {
        let mut stand = PageStand::new(page, 2.);
        stand.0.pass(11.25);
        stand.0.pass(11.35);
        let before = ADVANCED.get();
        let pixels = stand.0.pixels();
        for t in [11.45,11.50,11.75,12.25] { stand.0.pass(t); }
        assert_eq!(before == ADVANCED.get(), rest, "page advances, rest {rest}");
        if rest { assert!(pixels == stand.0.pixels()); }
    }
}

#[test]
fn the_sending_clock_at_fractional_zoom_matches_every_full_draw() {
    let _guard = exclusive();
    let _image = HandImage::install();
    let mut failures = 0;
    for scale in [1., 1.5, 2.] {
        for zoom in [0.7, 1., 1.25, 1.299, 1.3, 1.4, 1.5, 2.] {
            let page = Page { at: [3.25, 1., zoom, 1.], ..SENDING };
            let mut stand = PageStand::new(page, scale);
            stand.0.pass(10.125);
            let before = ADVANCED.get();
            let times = [10.251,10.501,10.901,11.,11.25,15.95,16.,16.22];
            let frames = times.map(|t| {
                stand.0.pass(t);
                stand.0.pixels()
            });
            let advanced = ADVANCED.get() - before;
            drop(stand);
            for (time, shown) in times.into_iter().zip(frames) {
                let full = page_without_turns(page, scale, time);
                let changed = full.chunks_exact(4).zip(shown.chunks_exact(4)).filter(|(a,b)| a != b).count();
                if changed > 0 {
                    failures += 1;
                    eprintln!("changed {changed}, scale {scale} zoom {zoom} at {time}, advances {advanced}");
                }
            }
        }
    }
    assert_eq!(failures,0);
}

#[test]
fn the_sending_clock_stays_current_as_the_host_reuses_it_at_odd_scales() {
    let _guard = exclusive();
    let _image = HandImage::install();
    let mut stand = PageStand::new(SENDING, 2.);
    stand.0.pass(10.125);
    let moments = [(10.25, 1.25), (10.501, 1.3), (10.91, 1.25), (11., 1.3), (11.01, 1.), (11.125, 0.7)];
    let frames = moments.map(|(time, zoom)| {
        let page = Page { at: [3.25, 1., zoom, 1.], ..SENDING };
        stand.change(|p| { p.is_late = true; p.at = page.at; });
        TEST_TIME.set(Some(time));
        stand.0.repaint();
        (page, stand.0.pixels())
    });
    drop(stand);
    let mut bad = 0;
    for ((time, zoom), (page, shown)) in moments.into_iter().zip(frames) {
        let full = page_without_turns(page, 2., time);
        let wrong = full.chunks_exact(4).zip(shown.chunks_exact(4)).filter(|(a,b)| a != b).count();
        if wrong != 0 { bad += 1; eprintln!("changed {wrong} at {time} while zooming to {zoom}"); }
    }
    assert_eq!(bad, 0);
}
