
#[test]
fn measure_arc_with_an_accessible_window() {
    let _guard = exclusive();
    for (name, doc, listen) in [
        ("arc", ARC, true), ("pair", TWO_ARC, true), ("cycle", SPIN, true), ("no_at", ARC, false)
    ] {
        let page = Page { document: doc, ..PAGE };
        let mut stand = PageStand::new(page, 2.);
        stand.0.pass(moment(1));
        if listen {
            gpui::VisualTestContext::from_window(stand.0.window, &stand.0.cx).simulate_accessibility_activation();
        }
        stand.0.repaint();
        let initial = stand.0.pixels();
        for index in 2..12 { stand.0.pass(moment(index)); }
        let (staged, frames) = stand.0.painted();
        let count = access::loom_access_frame();
        let advances = ADVANCED.get();
        let clock = std::time::Instant::now();
        for index in 12..252 { stand.0.pass(moment(index)); }
        let elapsed = clock.elapsed().as_nanos();
        let (staged2, frames2) = stand.0.painted();
        let updates = access::loom_access_frame() - count;
        let built = ADVANCED.get() - advances;
        let last = stand.0.pixels();
        let sum = last.iter().fold(0u64, |a, b| a.wrapping_mul(31).wrapping_add(u64::from(*b)));
        println!("MEASURE {} staged={} painted={} advanced={} descriptions={} changed={} picture={} ns={}",
                 name, staged2 - staged, frames2 - frames, built, updates, initial != last, sum, elapsed / 240);
        if listen { assert!(updates > 0) }
        assert!(initial != last);
    }
}
