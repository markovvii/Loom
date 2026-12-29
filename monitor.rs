// Append this section to desktop/access.rs in the test build.
#[cfg(test)]
pub(super) fn describe_transfer_for_arc_test(done: bool) {
    let button = |y, flags| LoomAccessNode {
        x: 4., y, w: 100., h: 24., role: 1, flags, value: 0., low: 0., high: 0., jump: 0.,
    };
    let (title, hint) = if done {
        (c"Uploaded", c"Transfer complete")
    } else {
        (c"Uploading", c"Cancel transfer")
    };
    let flags = PRESS | if done { DISABLED } else { FOCUSED };
    loom_access_node(19, 0, button(4., flags), title.into(), c"".into(), hint.into());
    loom_access_action(c"Pause transfer".into());
    let flags = PRESS | if done { FOCUSED } else { 0 };
    loom_access_node(19, 1, button(36., flags), c"Saved Messages".into(), c"".into(), c"Open chat".into());
    if done {
        loom_access_action(c"Mute chat".into());
    }
}

// --- step_tests.rs ---
#[test]
fn an_arc_keeps_the_spoken_buttons_and_focus_until_the_final_update() {
    use gpui::{AccessibleAction, Role, VisualTestContext, accesskit::NodeId};

    extern "C" fn transfer(w: f32, h: f32, scale: f32, time: f64) {
        draw_page(w, h, scale, time);
        if access::loom_access_active() {
            access::describe_transfer_for_arc_test(time >= moment(3));
        }
    }

    fn check(visual: &mut VisualTestContext, done: bool) -> [NodeId; 2] {
        visual.update(|window, _| {
            let update = window.last_a11y_tree_update().expect("a captured accessibility frame");
            let node = |id: NodeId| update.nodes.iter().find(|(key, _)| *key == id).map(|(_, n)| n).expect("a reachable node");
            let [transfer, chat] = [if done { "Uploaded" } else { "Uploading" }, "Saved Messages"].map(|title| {
                let mut matches = update.nodes.iter().filter(|(_, n)| n.label() == Some(title));
                let (id, button) = matches.next().expect("a named button");
                assert!(matches.next().is_none(), "duplicate button {title}");
                assert_eq!(button.role(), Role::Button);
                *id
            });
            let focused = node(update.focus).active_descendant().unwrap_or(update.focus);
            assert_eq!(focused, if done { chat } else { transfer });
            assert_eq!(node(transfer).description(), Some(if done { "Transfer complete" } else { "Cancel transfer" }));
            assert_eq!(node(transfer).is_disabled(), done);
            assert_eq!(node(transfer).supports_action(AccessibleAction::Click), !done);
            assert!(node(chat).supports_action(AccessibleAction::Click));

            let name = if done { "Mute chat" } else { "Pause transfer" };
            let other = node(if done { transfer } else { chat });
            assert!(!other.supports_action(AccessibleAction::CustomAction));
            assert!(other.custom_actions().is_empty() && other.children().is_empty());
            let current = node(focused);
            assert!(current.supports_action(AccessibleAction::CustomAction));
            assert_eq!(current.custom_actions().len(), 1);
            assert_eq!(current.custom_actions()[0].description, name);
            #[cfg(not(target_os = "macos"))]
            {
                let [id] = current.children() else { panic!("one button for the named action") };
                let child = node(*id);
                assert_eq!(child.role(), Role::Button);
                assert_eq!(child.label(), Some(name));
                assert!(child.supports_action(AccessibleAction::Click));
            }
            if done {
                assert!(update.nodes.iter().all(|(_, n)| !matches!(n.label(), Some("Uploading" | "Pause transfer"))));
            }
            [transfer, chat]
        })
    }

    let _guard = exclusive();
    let mut stand = PageStand::new(Page { document: ARC, ..PAGE }, 2.);
    stand.0.pass(moment(1));
    install_hooks(transfer, mouse, scroll, key);
    let mut visual = VisualTestContext::from_window(stand.0.window, &stand.0.cx);
    visual.update(|window, _| {
        window.activate_window();
        window.set_a11y_debug_capture(true);
    });
    visual.simulate_accessibility_activation();
    stand.0.repaint();
    let ids = check(&mut visual, false);
    let pixels = stand.0.pixels();
    let (staged, described) = (STAGED.get(), access::loom_access_frame());

    // Drop the saved capture so the previous drawing cannot satisfy the next check.
    visual.update(|window, _| {
        window.set_a11y_debug_capture(false);
        window.set_a11y_debug_capture(true);
    });
    stand.0.pass(moment(2));
    assert!(stand.0.pixels() != pixels);
    assert_eq!(access::loom_access_frame(), described);
    assert_eq!(check(&mut visual, false), ids);
    println!("Spoken buttons at +40 ms, full stages since activation = {}", STAGED.get() - staged);

    // Remove the arc. Deliver the scheduled wake without a manual refresh.
    stand.change(|page| page.at[0] = 140.);
    TEST_TIME.set(Some(moment(4)));
    stand.0.cx.executor().advance_clock(Duration::from_millis(80));
    stand.0.cx.run_until_parked();
    assert!(STAGING.get(), "the last description must have scheduled a frame");
    stand.0.tick(RequestFrameOptions::default());
    assert_eq!(access::loom_access_frame(), described + 1);
    assert_eq!(check(&mut visual, true), ids);
    let settled = stand.0.painted();
    stand.0.pass(moment(32));
    assert_eq!(stand.0.painted(), settled);
    assert_eq!(access::loom_access_frame(), described + 1);
}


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
