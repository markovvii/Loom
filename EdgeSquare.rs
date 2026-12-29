
#[test]
fn the_sending_clock_uncovers_the_background_after_a_full_turn() {
    let _guard = exclusive();
    extern "C" fn image(
        _: safer_ffi::prelude::char_p::Raw, _: safer_ffi::prelude::char_p::Raw,
        _: f64, _: f64, _: f64, _: u32,
    ) -> media::named_pictures::HostPicture {
        let pixels = [255u8; 24 * 24 * 4];
        let made = media::loom_image_derive(pixels.as_slice().into(), 24);
        media::named_pictures::HostPicture { id: made.id, ticket: made.ticket, width: 24., height: 24., ..Default::default() }
    }
    media::named_pictures::loom_host_page_image_source(Some(image));
    let _image = HandImage;
    let mut total = 0;
    for z in [0.8, 1., 1.18, 1.2, 1.22, 1.25, 1.28, 1.3, 1.32, 1.4, 1.42, 1.47, 1.5, 1.62, 1.7] {
    let page = Page {
        document: "4c4f4f4d06000b000468616e6401780179056375727665086475726174696f6e0672657065617408726f746174696f6e0573696e63650574696d6573066c696e65617202020203060405060708090000000000010400051d0005010a0003300b0003305500080004000000000000e03f04000000000000e03f48000801050a0302020602030003d005030206020300030200000000070000",
        at: [60.-100.*z, 45.-50.*z, z, 1.],
        ..SENDING
    };
    let retained = || SHOWN.with_borrow(|shown| shown.as_ref().unwrap().scene.has_parts());
    let mut stand = PageStand::new(page, 1.);
    stand.0.pass(10.125);
    let warm = retained();
    stand.change(|p| p.is_late = true);
    TEST_TIME.set(Some(11.));
    stand.0.repaint();
    let covered = retained();
    let white = stand.0.pixels();
    stand.change(|p| p.is_late = false);
    let before = (STAGED.get(), ADVANCED.get());
    stand.0.pass(11.125);
    let calls = (STAGED.get() - before.0, ADVANCED.get() - before.1);
    let shown = stand.0.pixels();
    drop(stand);
    let expected = page_without_turns(page, 1., 11.125);
    let wrong = shown.chunks_exact(4).zip(expected.chunks_exact(4)).filter(|(a, b)| a != b).count();
    let solid = white.iter().all(|&b| b == 255);
    let at = white.iter().filter(|&&b| b!=255).count();
    eprintln!("z={z} cover={solid} dark={at} retained warm={warm} covered={covered}, frames and advances={calls:?}, differing pixels={wrong}, corner {:?} expected {:?}", &shown[..4], &expected[..4]);
    assert_eq!(shown.len(), expected.len());
    total += wrong;
    }
    assert_eq!(total, 0);
}
