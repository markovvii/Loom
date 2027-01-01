use super::*;
use crate::page::{Output, motion_tests, step};
use std::cell::{Cell, RefCell};

fn update(name: &str) -> bool {
    thread_local! { static SENT: Cell<bool> = const { Cell::new(false) }; }
    extern "C" fn note(target: usize, event: u32, id: u64, _: u64, _: u32, _: &Style, _: *const u8, _: usize, _: *const u64, _: usize) -> bool {
        if event == 2 && id == target as u64 { SENT.set(true); }
        true
    }
    let page = motion_tests::page(include_str!("../../../runtime/tests/fixtures/shader-update.txt").trim());
    let display = open().id;
    let state = find::<Mutex<Presenter>>(display).unwrap();
    let shader = || {
        let state = state.lock().unwrap();
        let (id, node) = state.previous.nodes.iter().find(|(_, n)| n.name == name).unwrap();
        (*id, node.instance)
    };
    assert_eq!(present(display, page, 2., 0, note), Some(1));
    let (id, before) = shader();
    SENT.set(false);
    let update = motion_tests::packet(Some(true), None);
    assert_eq!(step(page, Some(&update), Output::Advance).state, crate::DONE);
    assert_eq!(present(display, page, 2., id as usize, note), Some(1));
    let (after_id, after) = shader();
    assert_eq!(id, after_id);
    assert_eq!(before != after, name == "aurora");
    assert!(crate::free(display) && crate::free(page));
    SENT.get()
}

#[test]
fn replacing_thirty_glyph_instances_and_the_atlas_with_eight_letters_updates_the_title() {
    assert!(update("walletAmountGlyph"));
}

#[test]
fn changing_only_the_bevel_pass_scale_updates_the_card() {
    assert!(update("walletCardClear"));
}

#[test]
fn an_index_change_alone_does_not_update_the_shader() {
    assert!(!update("aurora"));
}

#[test]
fn a_single_identity_blur_binds_its_source_without_a_piece() {
    let page = motion_tests::test_page(r##"
        ZStack {
            ZStack { Rect().fill("#3187ee") }.frame(width: 21, height: 21)
                .layerEffect("identity", passes: [["blur": [11, 7], "edge": "extend"]])
            ZStack { Rect().fill("#3187ee") }.frame(width: 21, height: 21)
                .layerEffect("identity", passes: [["blur": 2, "scale": [1, 0.5], "linear": true, "within": [1, 2, 10, 12]]])
            ZStack { Rect().fill("#3187ee") }.frame(width: 21, height: 21)
                .layerEffect("identity", passes: [["blur": 3], ["blur": 4]])
        }
    "##);
    extern "C" fn accept(_: usize, _: u32, _: u64, _: u64, _: u32, _: &Style, _: *const u8, _: usize, _: *const u64, _: usize) -> bool {
        true
    }
    let display = open().id;
    assert_eq!(present(display, page, 2., 0, accept), Some(1));
    let state = find::<Mutex<Presenter>>(display).unwrap();
    let state = state.lock().unwrap();
    let layers: Vec<_> = state.previous.nodes.iter().map(|(_, n)| n).filter(|n| n.style.kind == 41).collect();
    assert_eq!(layers.len(), 3);
    assert!(layers.iter().all(|n| !n.children.is_empty()));
    assert_eq!(layers[0].style.args, [11., 7., 1., 1., 1., 2.]);
    assert_eq!(layers[1].style.args, [2., 2., 1., 0.5, 7., 2.]);
    assert_eq!(layers[1].style.color, [1., 2., 10., 12.]);
    assert_eq!(layers.iter().map(|n| n.style.flags & LAYER_BLUR != 0).collect::<Vec<_>>(), [true, true, false]);
    assert!(crate::free(display) && crate::free(page));
}

#[test]
fn fill_resources_carry_the_rust_program_arguments_and_leave_the_node_addressable() {
    let page = motion_tests::page(include_str!("../../../runtime/tests/fixtures/shader-update.txt").trim());
    check_shader_resources(page, 29);
}

#[test]
fn scatter_binds_its_program_and_keeps_the_source_group() {
    let page = motion_tests::test_page(r##"
        ZStack { Rect().fill("#3187ee") }.frame(width: 90, height: 30)
            .layerEffect("scatter", [1], [0.444], [1, 0], [168, 0.5], [0, -480], [0.35, 0.75, 0.7, 0.356], animated: true)
    "##);
    let arguments = crate::page::with_display(page, |s, _| s.display.drawing().unwrap().shaders[0].arguments).unwrap();
    assert_eq!(arguments[2..5], [[1., 0., 0., 0.], [168., 0.5, 0., 0.], [0., -480., 0., 0.]]);
    check_shader_resources(page, 41);
}

fn packed(arguments: &[[f32; 4]]) -> Vec<u8> {
    arguments.as_flattened().iter().flat_map(|value| value.to_le_bytes()).collect()
}

fn drawn(node: &Node) -> Vec<u8> {
    node.shade.as_ref().and_then(|shade| shade.list(node)).unwrap().bytes().to_vec()
}

fn check_shader_resources(page: u64, kind: u32) {
    let mut presenter = Presenter::default();
    let (tree, shaders) = crate::page::with_display(page, |s, labels| {
        let shaders = s.display.drawing().unwrap().shaders.clone();
        (presenter.collect_frame(s, 2., &mut None, Some(labels)).unwrap(), shaders)
    })
    .unwrap();
    let plates: Vec<_> = tree.nodes.iter().map(|(_, n)| n).filter(|n| n.style.kind == kind).collect();
    assert!(!plates.is_empty());
    for node in plates {
        if kind == 41 {
            assert_eq!(node.name, "scatter");
            assert!(!node.children.is_empty());
        }
        assert_ne!(node.instance, node.resource_instance);
        let mut bytes = [0; 8192];
        let reply = crate::page::element_into(page, node.resource_instance, &mut bytes);
        assert_eq!((reply.state, reply.id, bytes[0]), (crate::DONE, 0, 255));
        let drawn = &drawn(node)[16..144];
        let mut own = shaders.iter().filter(|shader| shader.name.as_ref() == node.name);
        assert!(own.any(|shader| packed(&shader.arguments) == drawn), "{}", node.name);
    }
    assert!(crate::free(page));
}

thread_local! { static SENT: RefCell<Vec<u32>> = const { RefCell::new(Vec::new()) }; }

extern "C" fn note(
    _: usize,
    event: u32,
    _: u64,
    _: u64,
    _: u32,
    style: &Style,
    _: *const u8,
    _: usize,
    _: *const u64,
    _: usize,
) -> bool {
    if event == 0 {
        SENT.with_borrow_mut(|kinds| kinds.push(style.kind));
    }
    true
}

fn updates(display: u64, page: u64, kind: u32) -> bool {
    present(display, page, 2., 0, note).unwrap();
    SENT.take().contains(&kind)
}

fn shown_shader(display: u64) -> Vec<u8> {
    let state = find::<Mutex<Presenter>>(display).unwrap();
    let state = state.lock().unwrap();
    let (_, node) = state.previous.nodes.iter().find(|(_, n)| n.style.kind == 29).unwrap();
    drawn(node)
}

#[test]
fn the_host_gets_the_cells_only_when_it_places_glyphs() {
    fn picture(source: &str) -> (Vec<u8>, Vec<u8>) {
        let page = motion_tests::test_page(&format!("{source}.frame(width: 24, height: 8)"));
        let shown = crate::page::with_display(page, |s, labels| {
            let tree = Presenter::default().collect_frame(s, 2., &mut None, Some(labels)).unwrap();
            let (_, node) = tree.nodes.iter().find(|(_, n)| n.style.kind == 29).unwrap();
            (labels.label(node.resource_instance).unwrap().to_vec(), drawn(node))
        }).unwrap();
        assert!(crate::free(page));
        shown
    }
    let (a, first) = picture(r#"MetalView("gradient", "red", "blue", 90, animatesArgs: false)"#);
    let (b, second) = picture(r#"MetalView("gradient", "red", "blue", 180, animatesArgs: true)"#);
    assert_eq!(a, b);
    assert_ne!(first, second);

    let quads = |n| picture(&format!(
        r#"MetalView("quad", instances: map(range({n}), i => ["x": i * 8 + 4, "y": 4, "width": 8, "height": 8]))"#
    ));
    let (one, short) = quads(1);
    let (three, long) = quads(3);
    assert_eq!(one, three);
    assert_eq!(long.len() - short.len(), 2 * 80);

    let (image, list) = picture(r#"MetalView("atlas", instances: [["x": 4, "y": 4, "width": 8, "height": 8, "cell": 1]],
        textures: [["asset": "pair", "grid": [2, 1]]])"#);
    assert_eq!(image.last(), Some(&2));
    assert_eq!(list[192..208], [0.5_f32, 0., 0.5, 1.].map(f32::to_le_bytes).as_flattened()[..]);
    let (_, custom) = picture(r#"shader tiles """
        LOOM_INSTANCE(tiles) { return inputs.sample0(instance.cellUV); }
        """
        state opt = null
        MetalView("tiles", instances: [["x": 4, "y": 4, "width": 8, "height": 8, "cell": 1]],
            textures: [["asset": "pair", "grid": [2, 1], "wrap": opt, "filter": opt]])"#);
    assert_eq!(custom[192..208], list[192..208]);

    let (glyphs, _) = picture(r#"MetalView("atlas", instances: [["x": 4, "y": 4, "glyph": "A"]],
        textures: [["glyphs": "AB", "size": 6]])"#);
    assert!(glyphs.ends_with(&[1, 1, 0, 0, 0, 1, 1, 0, 0, 0, b'A']));
    let (indices, _) = picture(r#"MetalView("atlas", instances: [["x": 4, "y": 4, "cell": 1]],
        textures: [["glyphs": "AB", "size": 6]])"#);
    assert!(indices.ends_with(&[1, 1, 0, 0, 0, 0, 1, 0, 0, 0]));
}

#[test]
fn passes_and_instances_in_motion_update_the_layer_until_they_stop() {
    for view in [
        r#"MetalView("gradient", "red", "blue", on ? 180 : 90, animatesArgs: true)"#,
        r#"MetalView("quad", "red", instances: [["x": on ? 72 : 12, "y": 10, "width": 4, "height": 4]])"#,
        r#"MetalView("blob", "red", passes: [["blur": 3], ["shader": "bevel", "args": [1]], ["blur": on ? 8 : 2]])"#,
    ] {
        let open_page = |on: bool| {
            motion_tests::test_page(&format!(
                "state on = {on}\n{view}.frame(width: 100, height: 20).animation(duration: 1, curve: \"linear\")"
            ))
        };
        let shown = |display: u64, page: u64| (updates(display, page, 29), shown_shader(display));
        let (page, display) = (open_page(false), open().id);
        let (_, first) = shown(display, page);
        let at = |time: f64| {
            motion_tests::change(page, time, true);
            shown(display, page)
        };
        at(1.);
        let (sent, middle) = at(1.5);
        assert!(sent && middle != first, "{view}");
        let (sent, last) = at(5.);
        assert!(sent && last != middle, "{view}");
        assert_eq!(at(6.), (false, last.clone()), "{view}");
        let (still, other) = (open_page(true), open().id);
        assert_eq!(shown(other, still).1, last, "{view}");
        assert!([page, display, still, other].into_iter().all(crate::free));
    }
}

#[test]
fn a_pass_that_follows_the_pointer_updates_the_layer() {
    let source = r#"state on = false
        MetalView("blob", passes: [["shader": "bevel", "args": [[0, 0, 0, 0], 1], "pointer": 0]])
        .frame(width: 100, height: 100).pointerTransform(shaderArgument: 0)"#;
    let (page, display) = (motion_tests::test_page(source), open().id);
    let shown = || {
        let is_sent = updates(display, page, 29);
        let bytes = shown_shader(display);
        let [pose, own, ..] =
            crate::page::with_display(page, |s, _| s.display.drawing().unwrap().shaders[0].passes[0].arguments)
                .unwrap();
        let packed = packed(&[pose, own]);
        assert!(bytes.windows(packed.len()).any(|part| part == packed));
        (is_sent, pose, own)
    };
    let (_, pose, own) = shown();
    assert_eq!(pose, [0.; 4]);
    motion_tests::hover(page, 90., 20.);
    motion_tests::change(page, 1., true);
    motion_tests::change(page, 2., true);
    let (is_sent, pose, kept) = shown();
    assert!(is_sent && pose != [0.; 4] && kept == own);
    assert!(crate::free(page) && crate::free(display));
}

#[test]
fn a_group_is_drawn_again_when_its_own_paint_changes() {
    let page = motion_tests::test_page(
        r#"state on = false
        Rect().fill(on ? "red" : "blue").frame(width: 40, height: 20).colorEffect("grayscale", 1)"#,
    );
    let display = open().id;
    updates(display, page, 41);
    motion_tests::change(page, 1., true);
    assert!(updates(display, page, 41));
    assert!(crate::free(page) && crate::free(display));
}

#[test]
fn a_trail_expands_into_the_copies_the_document_would_draw() {
    const FUNCTIONS: &str = r#"
        func pack(c) = round(c[0] * 255) * 65536 + round(c[1] * 255) * 256 + round(c[2] * 255)
        func blurred(s, x, alpha, cap, frame) {
            let pitch = cap * 0.8
            let vertical = min(abs(s.ty), pitch * 1.4)
            let travel = max(vertical, abs(s.tx))
            let haze = max(s.spread, s.spread - s.spt)
            let moving = travel > 0.01
            let span = max(travel, haze, moving ? s.soft : 0)
            let density = min(1, (1 / 90) / max(frame, 1 / 120))
            let n = span > 1 ? max(3, floor(min(2 + floor(span), 18) * density)) : 1
            let weights = map(range(n), i => 1 - 0.55 * (n > 1 ? i / (n - 1) * 2 - 1 : 0) * (n > 1 ? i / (n - 1) * 2 - 1 : 0))
            let total = sum(weights)
            let stretch = moving ? max(min(span, pitch * 1.4) / travel, 1) : 1
            let zoom = moving ? 0 : span / max(s.w, 1)
            return map(filter(range(n), i => alpha * weights[i] / total > 0.008),
                i => quad(s.t, x + s.tx * ((n > 1 ? i / (n - 1) : 1) - 1) * stretch + ((n > 1 ? i / (n - 1) : 1) - 0.5) * (s.spread + ((n > 1 ? i / (n - 1) : 1) - 1) * s.spt),
                    s.y + s.ty * ((n > 1 ? i / (n - 1) : 1) - 1) * stretch, s.scale + ((n > 1 ? i / (n - 1) : 1) - 1) * s.st + ((n > 1 ? i / (n - 1) : 1) - 0.5) * zoom,
                    alpha * weights[i] / total * s.color[3], pack(s.color), cap))
        }
        func quad(t, x, y, s, opacity, packed, cap) = ["glyph": t, "x": 32 + x, "y": 32 + y - cap * 0.45,
            "width": cap * 1.7 * max(s, 0.5) + 12, "height": cap * 1.8 * max(s, 0.5) + 12, "opacity": opacity, "args": [x, y, s, packed]]
        func largest(s) = max(s.scale, s.scale - s.st) + max(0.01, s.spread, s.spread - s.spt) / max(s.w, 1) / 2
        func trailed(s, x, alpha, cap, frame) = ["glyph": s.t, "x": 32 + x, "y": 32 + s.y - cap * 0.45,
            "width": cap * 1.7 * max(largest(s), 0.5) + 12, "height": cap * 1.8 * max(largest(s), 0.5) + 12, "opacity": alpha * s.color[3],
            "args": [x, s.y, s.scale, pack(s.color)],
            "trail": ["move": [s.tx, s.ty], "grow": s.st, "spread": [s.spread, s.spt], "soft": s.soft, "limit": cap * 0.8 * 1.4, "frame": frame, "width": s.w]]
    "#;
    let mut state = 0x5eed_u64;
    let mut next = || {
        state = state.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (state >> 11) as f64 / (1_u64 << 53) as f64
    };
    let (mut copies, mut blurred) = (0, 0);
    for round in 0..120 {
        let mut sprites = String::new();
        for _ in 0..8 {
            let mut between = |low: f64, high: f64| low + (high - low) * next();
            let letter = ["1", "2", "8", ".", "T"][between(0., 5.) as usize];
            sprites += &format!(
                r#"["t": "{letter}", "color": [{}, {}, {}, 1]"#,
                between(0., 1.),
                between(0., 1.),
                between(0., 1.)
            );
            for (name, low, high) in [("x", -20., 300.), ("y", -40., 80.), ("w", 0.5, 24.), ("scale", 0.4, 1.5)] {
                sprites += &format!(r#", "{name}": {}"#, between(low, high));
            }
            let alpha = if between(0., 1.) < 0.2 { 1. } else { between(0., 1.) };
            sprites += &format!(r#", "alpha": {alpha}"#);
            for (name, low, high) in [
                ("tx", -30., 30.),
                ("ty", -60., 60.),
                ("st", -0.3, 0.3),
                ("spread", 0., 20.),
                ("spt", -6., 6.),
                ("soft", 0., 12.),
            ] {
                let value = if between(0., 1.) < 0.3 { 0. } else { between(low, high) };
                sprites += &format!(r#", "{name}": {value}"#);
            }
            sprites += "], ";
        }
        let (cap, frame) = (10. + 20. * next(), [1. / 120., 1. / 60., 1. / 30., 1. / 240., 0.013][round % 5]);
        let page = motion_tests::test_page(&format!(
            r#"{FUNCTIONS}
            ZStack {{
                for s in [{sprites}] {{
                    MetalView("letters", instances: blurred(s, s.x, s.alpha, {cap}, {frame})).frame(width: 40, height: 40)
                    MetalView("letters", instances: [trailed(s, s.x, s.alpha, {cap}, {frame})]).frame(width: 40, height: 40)
                }}
            }}"#
        ));
        let shown = crate::page::with_display(page, |s, _| {
            let mut own = loom_runtime::display::Scene::default();
            let scene = s.layout.native_display_scene(s.display, &mut own).unwrap();
            scene.shaders.iter().map(|shader| shader.instances.clone().unwrap()).collect::<Vec<_>>()
        })
        .unwrap();
        assert!(crate::free(page));
        assert_eq!(shown.len(), 16, "round {round}");
        for (sprite, pair) in shown.chunks(2).enumerate() {
            assert_eq!(pair[0].len(), pair[1].len(), "sprite {sprite} of round {round}");
            copies += pair[1].len();
            blurred += usize::from(pair[1].len() > 1);
            for (old, new) in pair[0].iter().zip(pair[1].iter()) {
                assert_eq!((&old.glyph, old.cell), (&new.glyph, new.cell));
                assert_eq!(
                    old.values[4..].iter().map(|v| v.to_bits()).collect::<Vec<_>>(),
                    new.values[4..].iter().map(|v| v.to_bits()).collect::<Vec<_>>(),
                    "sprite {sprite} of round {round}"
                );
                for (center, size) in [(0, 2), (1, 3)] {
                    let edges =
                        |values: &[f32; 11]| (values[center] - values[size] / 2., values[center] + values[size] / 2.);
                    let ((old_low, old_high), (new_low, new_high)) = (edges(&old.values), edges(&new.values));
                    assert!(
                        new_low <= old_low + 0.001 && new_high >= old_high - 0.001,
                        "sprite {sprite} of round {round}"
                    );
                }
            }
        }
    }
    assert!(blurred > 300 && copies > 3000, "{blurred} {copies}");
}

#[test]
fn a_view_that_a_shader_shows_has_one_layer_with_all_that_is_inside() {
    let layers = |shown: &str, pin: &str| {
        let page = motion_tests::test_page(&format!(r##"
            ZStack {{
                VStack {{
                    Rect().frame(width: 18, height: 12).fill("#ff3040")
                    Rect().frame(width: 14, height: 14).fill("#2060ff")
                }}{pin}.id("source")
                MetalView("aurora", textures: [["element": "{shown}"]]).frame(width: 48, height: 40)
            }}
        "##));
        extern "C" fn accept(_: usize, _: u32, _: u64, _: u64, _: u32, _: &Style, _: *const u8, _: usize, _: *const u64, _: usize) -> bool {
            true
        }
        let display = open().id;
        assert_eq!(present(display, page, 2., 0, accept), Some(1));
        let state = find::<Mutex<Presenter>>(display).unwrap();
        let holders = state.lock().unwrap().previous.nodes.iter().filter(|(_, n)| n.style.kind == HELD).map(|(_, n)| n.children.len()).collect::<Vec<_>>();
        assert!(crate::free(display) && crate::free(page));
        holders
    };
    assert_eq!(layers("source", ""), [2]);
    assert!(layers("source", r#".rowPin(id: "a", from: 0, until: 1, line: 0)"#).is_empty());
    assert!(layers("missing", "").is_empty());
}

#[test]
fn a_tint_of_an_outline_is_told_in_linear_light() {
    let page = motion_tests::test_page(r##"ZStack { Rect().fill("black").frame(width: 12, height: 12) }.alphaMorphology(radius: 2, color: "#FF8040")"##);
    extern "C" fn accept(_: usize, _: u32, _: u64, _: u64, _: u32, _: &Style, _: *const u8, _: usize, _: *const u64, _: usize) -> bool {
        true
    }
    let display = open().id;
    assert_eq!(present(display, page, 2., 0, accept), Some(1));
    let state = find::<Mutex<Presenter>>(display).unwrap();
    let state = state.lock().unwrap();
    let tint = state.previous.nodes.iter().find(|(_, n)| n.style.kind == 26).map(|(_, n)| n.operands[n.operands.len() - 3..].to_vec()).unwrap();
    assert!(tint.iter().zip([1., 0.21586, 0.05127]).all(|(a, b)| (a - b).abs() < 1e-4), "{tint:?}");
    assert!(crate::free(display) && crate::free(page));
}

#[test]
fn direct_mac_host_presents_shaders_without_requesting_frames_and_keeps_untrusted_limits() {
    use loom_compiler::{Options, Trust, compile, libraries::Libraries};
    let source = r##"
        VStack(spacing: 8) {
            MetalView("aurora", "#3388ff", "#ff44aa", still: true).frame(width: 80, height: 40)
            MetalView("aurora", "#3388ff", "#ff44aa", animated: true).frame(width: 80, height: 40)
            ZStack { Rect().fill("#3187ee") }.frame(width: 60, height: 24).layerEffect("identity", passes: [["blur": 4]])
            ZStack { Rect().fill("#e5484d") }.frame(width: 60, height: 24).colorEffect("grayscale", 1)
        }.frame(width: 240, height: 180)
    "##;
    let render = |page: u64, flags: i64| {
        motion_tests::hosted(page);
        let mut w = vec![b'L', b'P', b'S', b'1', b'L', b'P', b'I', b'1', 6, 3, 0, 0, 0, 5, 6, 0, 0, 0];
        w.extend_from_slice(b"render");
        w.extend([6, 8, 0, 0, 0]);
        for n in [240, 180, 0, 1, 2, flags, 0, 1] {
            w.push(3);
            w.extend_from_slice(&n.to_le_bytes());
        }
        w.extend([6, 0, 0, 0, 0]);
        let reply = step(page, Some(&w), Output::Advance);
        assert_eq!(reply.state, crate::DONE);
        if reply.id != 0 { assert!(crate::free(reply.id)); }
    };
    let document = motion_tests::test_document(source);
    let page = crate::page::host::tests::hosted_document(&document, 2);
    let display = open_with_controls(true).id;
    render(page, 16 | (1 << 25));
    let show = || crate::border::loom_ca_present(display, page, 2., false, 0, Some(slide_tests::accept), 0.);
    assert_eq!(show(), 1);
    assert_eq!(show(), 0);
    assert_eq!(motion_tests::schedule(page), (false, f64::INFINITY));
    let state = find::<Mutex<Presenter>>(display).unwrap();
    let state = state.lock().unwrap();
    let fills: Vec<_> = state.previous.nodes.iter().map(|(_, n)| n).filter(|n| n.style.kind == 29).collect();
    let groups: Vec<_> = state.previous.nodes.iter().map(|(_, n)| n).filter(|n| n.style.kind == 41).collect();
    assert_eq!(fills.len(), 2);
    assert_eq!(groups.len(), 2);
    assert_eq!(groups.iter().filter(|n| n.style.flags & LAYER_BLUR != 0).count(), 1);
    for node in fills.iter().chain(groups.iter().filter(|n| n.style.flags & LAYER_BLUR == 0)) {
        assert_ne!(node.resource_instance, 0);
        let mut buf = [0; 4096];
        let info = crate::page::element_into(page, node.resource_instance, &mut buf);
        assert_eq!((info.state, buf[0]), (crate::DONE, 255));
        assert!(!drawn(node).is_empty());
    }
    drop(state);
    assert!(crate::free(display) && crate::free(page));
    let untrusted = Options {
        trust: Trust::Untrusted,
        prelude: None,
        libraries: &Libraries::standard(),
        resolver: None,
        source_id: None,
        lints: false,
        pixels: false,
    };
    assert!(compile(r#"MetalView("aurora", textures: [["values": [1], "width": 1, "height": 1]])"#, &untrusted).is_err());
    assert!(compile(r#"MetalView("quad", instances: 513)"#, &untrusted).is_err());
    let many = compile(r#"MetalView("quad", instances: map(range(513), i => ["x": i, "y": 0, "width": 2, "height": 2])).frame(width: 80, height: 40)"#, &untrusted).unwrap().document.encoded().unwrap();
    let many_page = crate::page::host::tests::hosted_untrusted_document(&many, 1);
    let many_display = open_with_controls(true).id;
    render(many_page, 16 | (1 << 25));
    let _ = crate::border::loom_ca_present(many_display, many_page, 2., false, 0, Some(slide_tests::accept), 0.);
    {
        let state = find::<Mutex<Presenter>>(many_display).unwrap();
        let state = state.lock().unwrap();
        assert_eq!(state.previous.nodes.iter().filter(|(_, n)| n.style.kind == 29).count(), 0);
    }
    assert!(crate::free(many_display) && crate::free(many_page));
    let allowed = compile(r##"MetalView("aurora", "#3388ff", "#ff44aa", still: true).frame(width: 80, height: 40)"##, &untrusted).unwrap().document.encoded().unwrap();
    let untrusted_page = crate::page::host::tests::hosted_untrusted_document(&allowed, 1);
    let untrusted_display = open_with_controls(true).id;
    render(untrusted_page, 16 | (1 << 25));
    assert_eq!(crate::border::loom_ca_present(untrusted_display, untrusted_page, 2., false, 0, Some(slide_tests::accept), 0.), 1);
    assert_eq!(crate::border::loom_ca_present(untrusted_display, untrusted_page, 2., false, 0, Some(slide_tests::accept), 0.), 0);
    assert_eq!(motion_tests::schedule(untrusted_page), (false, f64::INFINITY));
    assert!(crate::free(untrusted_display) && crate::free(untrusted_page));
}

#[test]
fn a_landing_target_is_drawn_in_its_route_until_the_flight_ends() {
    use loom_runtime::session::Input;
    let document = motion_tests::test_document(r##"
        state rows = [1]
        state landed = 0
        on add() { rows = [1, 2] }
        VStack(alignment: .leading, spacing: 8) {
            for k in rows key k {
                Rect().fill("#336699").frame(width: 100, height: 24)
                    .flightTarget("send", hold: 0.25)
                    .onFlight { landed = k }
                    .id("row\(k)")
            }
        }.frame(width: 200, height: 120)
    "##);
    let page = crate::page::host::tests::hosted_document(&document, 2);
    let display = open_with_controls(true).id;
    motion_tests::render(page, 200, 120);
    assert_eq!(crate::border::loom_ca_present(display, page, 2., false, 0, Some(slide_tests::accept), 0.), 1);
    let known = crate::page::query(page, &[Input::Text("flightKnown"), Input::Text("send")]).unwrap();
    assert_eq!(known.len(), 8);
    let row1 = u64::from_le_bytes(known[..8].try_into().unwrap());
    let enc_list = |items: &[Vec<u8>]| {
        let mut out = vec![6];
        out.extend_from_slice(&(items.len() as u32).to_le_bytes());
        for item in items { out.extend_from_slice(item); }
        out
    };
    let enc_int = |n: i64| { let mut out = vec![3]; out.extend_from_slice(&n.to_le_bytes()); out };
    let enc_num = |n: f64| { let mut out = vec![4]; out.extend_from_slice(&n.to_le_bytes()); out };
    let enc_str = |s: &str| { let mut out = vec![5]; out.extend_from_slice(&(s.len() as u32).to_le_bytes()); out.extend_from_slice(s.as_bytes()); out };
    let accept_pkt = |items: &[Vec<u8>]| {
        let mut out = b"LPS1LPI1".to_vec();
        out.extend_from_slice(&enc_list(items));
        let reply = step(page, Some(&out), Output::Advance);
        assert_eq!(reply.state, crate::DONE);
        let bytes = if reply.id != 0 {
            let b = find::<Vec<u8>>(reply.id).unwrap().to_vec();
            assert!(crate::free(reply.id));
            b
        } else {
            Vec::new()
        };
        bytes
    };
    accept_pkt(&[enc_str("send"), enc_num(1.), enc_list(&[enc_int(1), enc_str("add"), enc_list(&[])])]);
    motion_tests::render(page, 200, 120);
    let rect = |r: [i64; 4]| enc_list(&r.map(enc_int));
    let delivery = accept_pkt(&[
        enc_str("flight"), enc_str("send"), enc_num(1.),
        rect([10, 90, 80, 20]), rect([10, 90, 80, 20]), enc_num(8.), enc_str("loom.flight:1"),
        enc_list(&[]), rect([0, 0, 200, 120]), enc_list(&[enc_int(row1 as i64)]), enc_num(2.),
    ]);
    assert!(delivery.len() >= 21);
    let tail = &delivery[delivery.len() - 21..];
    assert_eq!(tail[0], 3);
    assert_eq!(u32::from_le_bytes(tail[1..5].try_into().unwrap()), 1);
    let landed_id = u64::from_le_bytes(tail[5..13].try_into().unwrap());
    assert_ne!(landed_id, row1);
    motion_tests::render(page, 200, 120);
    let route_bytes = crate::page::query(page, &[Input::Text("flightRoute"), Input::Int(landed_id as i64)]).unwrap();
    let node = u32::from_le_bytes(route_bytes[..4].try_into().unwrap());
    let ordinal = u32::from_le_bytes(route_bytes[4..8].try_into().unwrap());
    assert_eq!(super::route(display, page, 0, Some((node, ordinal))), Some(()));
    assert_eq!(crate::border::loom_ca_present(display, page, 2., false, 0, Some(slide_tests::accept), 0.), 1);
    {
        let state = find::<Mutex<Presenter>>(display).unwrap();
        let state = state.lock().unwrap();
        let route_root = state.previous.nodes.iter().find(|(id, _)| *id == UPPER_ROOT - 1).unwrap();
        assert!(!route_root.1.children.is_empty());
    }
    assert_eq!(super::route(display, page, 0, None), Some(()));
    assert_eq!(crate::border::loom_ca_present(display, page, 2., false, 0, Some(slide_tests::accept), 0.), 1);
    {
        let state = find::<Mutex<Presenter>>(display).unwrap();
        let state = state.lock().unwrap();
        assert!(state.previous.nodes.iter().all(|(id, _)| *id != UPPER_ROOT - 1));
    }
    assert_eq!(motion_tests::schedule(page), (false, f64::INFINITY));
    assert!(crate::free(display) && crate::free(page));
}
