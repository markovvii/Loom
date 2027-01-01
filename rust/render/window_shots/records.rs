use super::*;

const HALVES: &str = r#"
shader halves """
LOOM_INSTANCE(halves) {
    return instance.uv.x < 0.5 && u.targetSize.x == u.size.x * u.scale ? half4(half3(instance.args.rgb), 1) * half(instance.opacity) : half4(0);
}
"""
"#;
const FULL: &str = ".frame(width: 16, height: 16)";

fn trusted(source: &str, scale: f32, trust: Trust) -> Shot {
    let pictures = Pictures::new().bitmap("pair", [2, 1], 1., |x, _| if x == 0 { [255, 0, 0, 255] } else { [0, 0, 255, 255] });
    pictures.show();
    Shown::trusted(source, [16.; 2], scale, 0., trust).shots(&[0., 0.1])
}

fn shot(source: &str) -> Shot {
    trusted(source, 1., Trust::App)
}

#[test]
fn records_turn_scale_and_clip_their_own_coordinates() {
    let source = format!(r#"{HALVES}
        MetalView("halves", instances: [
            ["x": 8, "y": 8, "width": 8, "height": 4, "rotation": 90, "scale": 1.5, "args": [1, 0, 0]],
            ["x": 2, "y": 16, "width": 8, "height": 6, "args": [0, 0, 1]]
        ]){FULL}"#);
    let reference = format!(r##"
        ZStack(alignment: .topLeading) {{
            Rect().fill("#ff0000").frame(width: 6, height: 6).offset(x: 5, y: 2)
            Rect().fill("#0000ff").frame(width: 2, height: 3).offset(x: 0, y: 13)
        }}{FULL}"##);
    for scale in [1., 2.] {
        let expected = trusted(&reference, scale, Trust::App);
        for trust in [Trust::Untrusted, Trust::App] {
            assert_eq!(trusted(&source, scale, trust), expected, "{scale} {trust:?}");
        }
    }
}

#[test]
fn the_limit_of_instances_holds_for_records_of_the_state() {
    let page = |count: usize| {
        let bars = vec![r#"["x": 8, "y": 8, "width": 4, "height": 2, "args": [1, 0, 0]]"#; count].join(", ");
        format!("{HALVES}\nstate bars = [{bars}]\nMetalView(\"halves\", instances: bars){FULL}")
    };
    let empty = shot(&page(0));
    let painted = trusted(&page(512), 1., Trust::Untrusted);
    assert_ne!(painted, empty);
    assert_eq!(trusted(&page(513), 1., Trust::Untrusted), empty);
    assert_eq!(shot(&page(513)), painted);
}

#[test]
fn bright_colors_are_cut_before_the_next_instance_blends() {
    let source = format!(r#"
        shader bright """
        LOOM_INSTANCE(bright) {{ return instance.index == 0.0 ? half4(4, 0, 0, 1) : half4(0, 0, 0, 0.5); }}
        """
        MetalView("bright", instances: [["x": 8, "y": 8, "width": 16, "height": 16], ["x": 8, "y": 8, "width": 16, "height": 16]]){FULL}"#);
    assert_eq!(shot(&source), shot(&format!("Rect().fill(\"#800000\"){FULL}")));
}

#[test]
fn grid_cells_sample_their_own_region() {
    let source = r#"MetalView("atlas", instances: [
        ["x": 4, "y": 8, "width": 8, "height": 16, "cell": 1],
        ["x": 12, "y": 8, "width": 8, "height": 16]
    ], textures: [["asset": "pair", "grid": [2, 1], "filter": "nearest"]]).frame(width: 16, height: 16)"#;
    let tiles = r#"
        shader tiles """
        LOOM_INSTANCE(tiles) {
            if (instance.cellRect.z != 0.5 || instance.cell + instance.index != 1.0) { return half4(0); }
            return inputs.sample0(instance.cellUV) * half(instance.opacity);
        }
        """
    "#;
    let reference = r##"HStack(spacing: 0) {
        Rect().fill("#0000ff").frame(width: 8, height: 16)
        Rect().fill("#ff0000").frame(width: 8, height: 16)
    }"##;
    let custom = format!("{tiles}\n{}", source.replace("atlas", "tiles"));
    for scale in [1., 2.] {
        let expected = trusted(reference, scale, Trust::App);
        assert_eq!(trusted(source, scale, Trust::App), expected, "atlas at {scale}x");
        assert_eq!(trusted(&custom, scale, Trust::App), expected, "tiles at {scale}x");
    }
}

#[test]
fn a_shader_reads_two_textures_of_any_kind() {
    let picture = |textures: &str| shot(&format!(r#"
        shader specks """
        LOOM_INSTANCE(specks) {{ return half4(inputs.sample0(instance.uv).r, inputs.sample1(instance.uv).b, 0.0h, 1.0h); }}
        """
        MetalView("specks", instances: [["x": 8, "y": 8, "width": 16, "height": 16]], textures: [{textures}]){FULL}"#));
    let halves = |left: &str, right: &str| shot(&format!("HStack(spacing: 0) {{ Rect().fill(\"{left}\").frame(width: 8, height: 16) Rect().fill(\"{right}\").frame(width: 8, height: 16) }}"));
    let values = "[\"values\": [0, 1], \"width\": 2, \"height\": 1]";
    for pair in ["[\"asset\": \"pair\", \"filter\": \"nearest\"]", "[\"asset\": \"pair\", \"filter\": \"nearest\", \"wrap\": \"repeat\"]"] {
        assert_eq!(picture(&format!("{values}, {pair}")), halves("#000000", "#FFFF00"), "{pair}");
        assert_eq!(picture(&format!("{pair}, {pair}")), halves("#FF0000", "#00FF00"), "{pair}");
    }
    assert_eq!(picture("[\"element\": \"title\", \"wrap\": \"zero\"]"), halves("#000000", "#000000"));
}

#[test]
fn a_list_with_a_place_shader_is_not_drawn_as_records() {
    let page = |bars: &str| shot(&format!(r#"{HALVES}
        shader spot """
        LOOM_PLACE(spot) {{ return float4x4(float4(8, 8, 16, 0), float4(1, 0, 0, 1), float4(0), float4(1, 0, 0, 0)); }}
        """
        state bars = [{bars}]
        MetalView("halves", instances: bars, place: "spot"){FULL}"#));
    assert_eq!(page(r#"["x": 8, "y": 8, "width": 16, "height": 16, "args": [1, 0, 0]]"#), page(""));
}
