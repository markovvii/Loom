
#[test]
fn measure_shader_records_for_9047() {
    use std::{hint::black_box, time::Instant};
    for (name, count, key, texture) in [
        ("gradient", 0, "", ""),
        ("quad", 1, "", ""),
        ("quad", 128, "", ""),
        ("quad", 512, "", ""),
        ("atlas", 1, r#", "cell": i"#, r#", textures: [["asset": "pair"]]"#),
        ("atlas", 128, r#", "cell": i"#, r#", textures: [["asset": "pair"]]"#),
        ("atlas", 512, r#", "cell": i"#, r#", textures: [["asset": "pair"]]"#),
        ("atlas", 128, r#", "glyph": "A""#, r#", textures: [["glyphs": "AB", "size": 6]]"#),
    ] {
        let input = if name == "gradient" { r#"MetalView("gradient", "red", "blue", 90, animatesArgs: true).frame(width: 540, height: 24)"#.to_owned() } else { format!(
            r#"MetalView("{name}", instances: map(range({count}), i => ["x": 4 + i, "y": 4, "width": 8, "height": 8{key}]){texture}).frame(width: 540, height: 24)"#
        ) };
        let which = if key.contains("glyph") { "glyph" } else { name };
        let page = motion_tests::test_page(&input);
        let one = || {
            crate::page::with_display(page, |s, labels| {
                let tree = Presenter::default().collect_frame(s, 2., &mut None, Some(labels)).unwrap();
                let (_, node) = tree.nodes.iter().find(|(_, n)| n.style.kind == 29).unwrap();
                let label = black_box(labels.label(node.resource_instance).unwrap());
                let list = node.shade.as_ref().and_then(|shade| shade.list(node)).unwrap();
                (label.len(), black_box(list.bytes()).len(), black_box(list.commands()).len())
            }).unwrap()
        };
        let meta = one();
        assert_eq!(meta.1, 160 + 80 * count);
        for _ in 0..96 { black_box(one()); }
        let mut times = Vec::new();
        for _ in 0..96 {
            let at = Instant::now();
            for _ in 0..80 { black_box(one()); }
            times.push(at.elapsed().as_nanos() / 80);
        }
        times.sort_unstable();
        println!("SAMPLE {which} {count} {} {} {} {} {} {}", meta.0, meta.1, meta.2, times[48], times[91], times[95]);
        assert!(crate::free(page));
    }
}
