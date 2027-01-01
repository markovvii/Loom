#![forbid(unsafe_code)]

use loom_compiler::{Options, libraries::Libraries, shader::compile};
use loom_render::{
    runtime::{AccessHost, Grid, Page, PageSurface, Size},
    scene_pictures::{FillPicture, ScenePictures, ShownTexture},
    text::{TextAnswer, TextHost, TextItem},
};
use loom_runtime::model::Trust;
use loom_shader_program::{Input, Machine};

struct Room;
impl AccessHost for Room {}
impl TextHost for Room {
    fn text(&mut self, _: TextItem<'_>, _: f64) -> TextAnswer {
        panic!("unexpected text")
    }
    fn image(&mut self, _: &str) -> Size {
        panic!("unexpected image")
    }
}

type Shown = ([usize; 2], Vec<u8>);

fn frames(source: &str, trust: Trust, viewport: [f64; 2], scale: f64, count: usize) -> Vec<Vec<Shown>> {
    let options = Options {
        trust: match trust {
            Trust::App => loom_compiler::Trust::App,
            Trust::User => loom_compiler::Trust::User,
            Trust::Untrusted => loom_compiler::Trust::Untrusted,
        },
        prelude: None,
        libraries: &Libraries::standard(),
        resolver: None,
        source_id: None,
        lints: false,
        pixels: false,
    };
    let bytes = loom_compiler::compile(source, &options).unwrap().document.encoded().unwrap();
    let surface = PageSurface {
        viewport: Size { width: viewport[0], height: viewport[1] },
        grid: Grid { backing: scale, ..Grid::default() },
        ..PageSurface::default()
    };
    let page = Page::open_bytes(&bytes, trust, &[], &[], surface, &mut Room).unwrap();
    let shot = page.snapshot().unwrap();
    let mut scenes = ScenePictures::default();
    (0..count)
        .map(|_| {
            scenes.prepare_frame(&shot, scale, true).unwrap();
            scenes.images().iter().map(|image| ([image.width, image.height], image.pixels.to_vec())).collect()
        })
        .collect()
}

fn shown(source: &str, trust: Trust, viewport: [f64; 2], scale: f64) -> Vec<Shown> {
    frames(source, trust, viewport, scale, 1).remove(0)
}

fn matches_one_lane(shaders: &[(String, String)], arguments: &[[f32; 4]], call: &str, height: usize) {
    let width = 24;
    for (name, source) in shaders {
        let points = [width / 2, height / 2];
        let page = format!(
            "shader {name} \"\"\"\n{source}\n\"\"\"\nMetalView(\"{name}\"{call}).frame(width: {}, height: {})",
            points[0], points[1]
        );
        let images = shown(&page, Trust::Untrusted, points.map(|side| side as f64), 2.);
        let [(sides, pixels)] = &images[..] else { panic!("{name} has no picture") };
        assert_eq!(*sides, [width, height], "{name}");
        let mut machine = Machine::<1>::new(&compile(source, name).unwrap()).unwrap();
        machine.set(Input::Size, &points.map(|side| side as f32));
        machine.set(Input::TargetSize, &[width as f32, height as f32]);
        machine.set(Input::Scale, &[2.]);
        for (i, &argument) in arguments.iter().enumerate() {
            machine.set_argument(i, argument);
        }
        let (mut off, mut worst, mut first) = (0, 0, String::new());
        for y in 0..height {
            for x in 0..width {
                machine.set(Input::Position, &[(x as f32 + 0.5) / 2., (y as f32 + 0.5) / 2.]);
                let color = machine.run(1).map(|v| v[0]);
                let byte = |v: f32| if v.is_nan() { 0 } else { (v.clamp(0., 1.) * 255.).round() as i32 };
                for (channel, &value) in color.iter().enumerate() {
                    let wanted = byte(value).min(byte(color[3]));
                    let got = i32::from(pixels[(y * width + x) * 4 + channel]);
                    let far = (wanted - got).abs();
                    if far > 1 {
                        off += 1;
                        if off <= 6 {
                            first += &format!(" ({x}, {y}, {channel}): {value} not {got}");
                        }
                    }
                    worst = worst.max(far);
                }
            }
        }
        assert_eq!(off, 0, "{name} is off by {worst} at{first}\n{source}");
    }
}

struct Writer {
    state: u64,
}

impl Writer {
    fn below(&mut self, count: usize) -> usize {
        self.state = self.state.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
        ((self.state >> 33) % count as u64) as usize
    }

    fn pick(&mut self, list: &[&'static str]) -> &'static str {
        list[self.below(list.len())]
    }

    fn float(&mut self, depth: usize) -> String {
        if depth == 0 {
            return self.pick(&["p.x", "p.y", "a", "b", "v.y", "u.args[1].z", "position.x", "0.37", "2.5", "-1.25", "float(n)", "ramp[n & 3]", "u.time"]).into();
        }
        let (x, y, z) = (self.float(depth - 1), self.float(depth - 1), self.float(depth - 1));
        let i = self.int(depth - 1);
        match self.below(16) {
            0 => format!("({x} + {y})"),
            1 => format!("({x} - {y})"),
            2 => format!("({x} * {y})"),
            3 => format!("({x} / {y})"),
            4 => {
                let name = self.pick(&["sin", "cos", "abs", "floor", "ceil", "round", "trunc", "fract", "sign", "exp2", "saturate", "sqrt", "tanh", "atan", "radians"]);
                format!("{name}({x})")
            }
            5 => {
                let name = self.pick(&["min", "max", "pow", "step", "fmod", "mod", "atan2"]);
                format!("{name}({x}, {y})")
            }
            6 => {
                let name = self.pick(&["mix", "clamp", "smoothstep", "fma"]);
                format!("{name}({x}, {y}, {z})")
            }
            7 => {
                let test = self.bool(depth - 1);
                format!("({test} ? {x} : {y})")
            }
            8 => format!("length(float2({x}, {y}))"),
            9 => format!("dot({}, v)", self.vector(depth - 1)),
            10 => format!("twist({x}, {y})"),
            11 => format!("float({i})"),
            12 => format!("ramp[int({x})]"),
            13 => {
                let vector = self.vector(depth - 1);
                let part = self.pick(&["x", "y", "z"]);
                format!("{vector}.{part}")
            }
            14 => {
                let part = self.pick(&["x", "y"]);
                format!("(m * float2({x}, {y})).{part}")
            }
            _ => format!("loom_arg(u, 2, {})", self.pick(&["0.5", "3.0"])),
        }
    }

    fn int(&mut self, depth: usize) -> String {
        if depth == 0 {
            return self.pick(&["n", "3", "7", "int(position.y)", "-5"]).into();
        }
        let (x, y) = (self.int(depth - 1), self.int(depth - 1));
        if self.below(4) == 0 {
            format!("int({})", self.float(depth - 1))
        } else {
            let op = self.pick(&["+", "-", "*", "/", "%", "&", "|", "^", "<<", ">>"]);
            format!("({x} {op} {y})")
        }
    }

    fn bool(&mut self, depth: usize) -> String {
        let left = self.float(depth);
        let op = self.pick(&["<", "<=", ">", ">=", "==", "!="]);
        let right = self.float(depth);
        let test = format!("{left} {op} {right}");
        match self.below(5) {
            4 => {
                let all = self.pick(&["any", "all"]);
                let vector = self.vector(depth);
                let compare = self.pick(&["<", ">=", "!="]);
                let other = self.pick(&["v", "a"]);
                format!("({all}({vector} {compare} {other}) || {test})")
            }
            0 => {
                let (x, y) = (self.int(depth), self.int(depth));
                format!("({test} && {x} > {y})")
            }
            1 => {
                let (x, y) = (self.int(depth), self.int(depth));
                format!("({test} || !({x} == {y}))")
            }
            _ => format!("({test})"),
        }
    }

    fn vector(&mut self, depth: usize) -> String {
        if depth == 0 {
            return self.pick(&["v", "v.zyx", "v.xxy", "float3(p, 0.5)", "float3(0.2)"]).into();
        }
        match self.below(6) {
            0 => format!("normalize({} + float3(3))", self.vector(depth - 1)),
            1 => format!("cross({}, v)", self.vector(depth - 1)),
            2 => format!("reflect({}, float3(0, 1, 0))", self.vector(depth - 1)),
            3 => "refract(normalize(v + 2.0), float3(0, 0, 1), 0.7)".into(),
            4 => {
                let by = self.float(depth - 1);
                let vector = self.vector(depth - 1);
                format!("({by} * {vector})")
            }
            _ => {
                let (x, y, z) = (self.float(depth - 1), self.float(depth - 1), self.float(depth - 1));
                format!("float3({x}, {y}, {z})")
            }
        }
    }

    fn statement(&mut self, depth: usize, loops: bool) -> String {
        match self.below(if depth > 0 { 9 } else { 5 }) {
            0 => format!("a = {};", self.float(2)),
            1 => format!("b += {};", self.float(2)),
            2 => {
                let target = self.pick(&["zx", "xy", "yz"]);
                let vector = self.vector(1);
                let part = self.pick(&["xy", "zx", "yy"]);
                format!("v.{target} = {vector}.{part};")
            }
            3 => {
                let at = self.int(1);
                let value = self.float(1);
                let read = self.int(1);
                format!("list[{at}] = {value}; a += list[{read}];")
            }
            4 => format!("v = {};", self.vector(2)),
            5 => {
                let test = self.bool(1);
                let yes = self.statement(depth - 1, loops);
                let no = self.statement(depth - 1, loops);
                format!("if {test} {{ {yes} }} else {{ {no} }}")
            }
            6 => {
                let count = self.pick(&["3", "7", "min(n, 6)", "5 && a < 3.0"]);
                let body = self.statement(depth - 1, true);
                format!("for (int k = 0; k < {count}; k++) {{ a += float(k) * 0.1; {body} }}")
            }
            7 if loops => {
                let test = self.bool(1);
                let leave = self.pick(&["break", "continue"]);
                format!("if {test} {{ {leave}; }}")
            }
            7 => format!("n = {};", self.int(2)),
            _ => format!("if {} {{ return half4(half3(saturate(v)), 1.0h); }}", self.bool(1)),
        }
    }

    fn source(&mut self, name: &str) -> String {
        let body: Vec<String> = (0..5).map(|_| self.statement(2, false)).collect();
        let body = body.join("\n");
        format!(
            "constant float ramp[4] = {{0.1, 0.9, -0.4, 2.0}};
static float turn(float x) {{ for (int i = 0; i < 4; i++) {{ if (x > 1) {{ return x - 1; }} x += 0.4; }} return x; }}
static float twist(float x, float y) {{ float t = turn(x) * y; if (t < 0) {{ return -t; }} return t + turn(y); }}
LOOM_FILL({name}) {{
    float2 p = position / u.size;
    float a = p.x; float b = u.args[0].x * 0.5; int n = int(position.x) % 5;
    float3 v = float3(p, u.args[1].z * 0.1); float list[3] = {{0.1, 0.2, 0.3}};
    float2x2 m = float2x2(float2(1, 0.5), float2(-0.5, p.y));
    {body}
    return half4(half3(fract(abs(v * 0.5 + float3(a, b, a + b)))), 1.0h);
}}"
        )
    }
}

#[test]
fn random_programs_drawn_by_the_page_match_a_machine_of_one_lane() {
    let mut writer = Writer { state: 2728 };
    let shaders: Vec<_> = (0..120).map(|i| format!("random{i}")).map(|name| (name.clone(), writer.source(&name))).collect();
    matches_one_lane(&shaders, &[[0.5, 0., 0., 0.], [1., 2., 3., 4.]], ", 0.5, [1, 2, 3, 4]", 16);
}

#[test]
fn built_in_fills_drawn_by_the_page_match_a_machine_of_one_lane() {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../../Sources/LoomUI/Shaders/LoomShaders.metal");
    let text = std::fs::read_to_string(path).unwrap().replace("\r\n", "\n");
    let (mut chunks, mut depth) = (vec![String::new()], 0_isize);
    for line in text.split('\n') {
        if depth == 0 && line.starts_with('#') {
            continue;
        }
        let last = chunks.last_mut().unwrap();
        last.push_str(line);
        last.push('\n');
        depth += line.matches('{').count() as isize - line.matches('}').count() as isize;
        if depth == 0 && line.contains('}') {
            chunks.push(String::new());
        }
    }
    let chunks: Vec<&str> = chunks.iter().map(|chunk| chunk.trim()).collect();
    let helpers: Vec<&str> = chunks.iter().copied().filter(|c| c.starts_with("static ") || c.starts_with("constant ")).collect();
    let fills: Vec<(String, String)> = ["gradient", "aurora", "meshGradient"]
        .iter()
        .map(|fill| {
            let body = chunks.iter().find(|c| c.contains(&format!("LOOM_FILL(loom_{fill})"))).unwrap();
            let mut used = body.to_string();
            for helper in helpers.iter().rev() {
                let head = helper.split(['(', '[']).next().unwrap();
                if used.contains(head.split(' ').rfind(|word| !word.is_empty()).unwrap()) {
                    used = format!("{helper}\n{used}");
                }
            }
            (format!("own_{fill}"), used.replace(&format!("loom_{fill})"), &format!("own_{fill})")))
        })
        .collect();
    let copies: Vec<_> = (0..10)
        .map(|i| {
            let (fill, source) = &fills[i % fills.len()];
            let name = format!("{fill}{i}");
            (name.clone(), source.replace(&format!("{fill})"), &format!("{name})")))
        })
        .collect();
    matches_one_lane(&copies, &[], "", 120);
}

const DOTS: &str = "LOOM_INSTANCE(dots) {
    return instance.uv.x < 0.5 ? half4(half3(instance.args.rgb), 1) * half(instance.opacity) : half4(0);
}";
const DOTS_PLACE: &str = "LOOM_PLACE(dotsPlace) {
    float i = instance.index;
    return float4x4(float4(5.0 + i * 10.0 + u.args[0].x, 5, 4, i * 3.14159265), float4(i, 0, 1 - i, 1), float4(0), float4(i < 2.0 ? 1.0 : 0.0, 0, 0, 0));
}";

fn dots(fragment: &str, placer: &str, view: &str) -> Vec<Shown> {
    let page = format!("shader dots \"\"\"\n{fragment}\n\"\"\"\nshader dotsPlace \"\"\"\n{placer}\n\"\"\"\n{view}.frame(width: 30, height: 10)");
    shown(&page, Trust::Untrusted, [30., 10.], 1.)
}

const PLACED: &str = r#"MetalView("dots", 0, instances: 3, place: "dotsPlace")"#;

#[test]
fn placed_instances_are_turned_colored_and_hidden_by_their_place_shader() {
    let images = dots(DOTS, DOTS_PLACE, PLACED);
    let [(sides, pixels)] = &images[..] else { panic!("no picture") };
    assert_eq!(*sides, [30, 10]);
    let px = |x: usize| <[u8; 4]>::try_from(&pixels[(5 * 30 + x) * 4..][..4]).unwrap();
    assert_eq!(px(3), [0, 0, 255, 255]);
    assert_eq!(px(6), [0; 4]);
    assert_eq!(px(13), [0; 4], "the second instance is turned half a circle, so its left half lies on the right");
    assert_eq!(px(16), [255, 0, 0, 255]);
    assert_eq!(px(23), [0; 4], "an instance placed with no opacity is not drawn");
}

#[test]
fn instance_and_place_shaders_too_costly_for_one_pixel_draw_nothing() {
    let wave = "static float wave(float x) { float sum = 0; for (int i = 0; i < 1024; i++) { for (int j = 0; j < 64; j++) { sum += sin(x * float(i + j)); } } return sum; }";
    let waves = "float sum = 0; for (int i = 0; i < 1024; i++) { sum += wave(float(i)); }";
    let slow = |source: &str, head: &str, result: &str| {
        let slowed = source.replace(head, &format!("{wave}\n{head} {waves} if (sum == 0.5) {{ return {result}; }}"));
        assert_ne!(slowed, source);
        slowed
    };
    let fragment = slow(DOTS, "LOOM_INSTANCE(dots) {", "half4(sum)");
    let placer = slow(DOTS_PLACE, "LOOM_PLACE(dotsPlace) {", "float4x4(float4(sum), float4(0), float4(0), float4(0))");
    assert_eq!(dots(&fragment, DOTS_PLACE, PLACED), []);
    assert_eq!(dots(DOTS, &placer, PLACED), []);
}

#[test]
fn many_placed_instances_stack_in_order_outside_the_record_budget() {
    let page = "shader stackItem \"\"\"
LOOM_INSTANCE(stackItem) { return half4(half3(instance.args.rgb), 1); }
\"\"\"
shader stackPlace \"\"\"
LOOM_PLACE(stackPlace) {
    float last = instance.index == 16.0 ? 1.0 : 0.0;
    return float4x4(float4(64, 64, 128, 0), float4(last, 0, 1 - last, 1), float4(0), float4(1, 0, 0, 0));
}
\"\"\"
MetalView(\"stackItem\", instances: 17, place: \"stackPlace\").frame(width: 128, height: 128)";
    let images = shown(page, Trust::Untrusted, [128., 128.], 1.);
    assert_eq!(images[0].1[..4], [255, 0, 0, 255]);
}

#[test]
fn overlapping_placed_instances_remain_visible_still_and_moving() {
    for (animated, side) in [("", 384), (", animated: true", 128)] {
        let page = format!(
            "shader s \"\"\"
LOOM_INSTANCE(s) {{ return half4(1, 0, 0, 1); }}
\"\"\"
shader p \"\"\"
LOOM_PLACE(p) {{ return float4x4(float4(u.size * 0.5, u.size.x, 0), float4(0), float4(0), float4(1)); }}
\"\"\"
MetalView(\"s\", instances: 114, place: \"p\"{animated}).frame(width: 384, height: 384)"
        );
        let images = shown(&page, Trust::Untrusted, [384., 384.], 1.);
        assert_eq!(images[0].0, [side, side]);
        assert!(images[0].1.as_chunks::<4>().0.iter().all(|&pixel| pixel == [255, 0, 0, 255]));
    }
}

fn layers(count: usize, animated: &str) -> String {
    let record = r#"["x": 64, "y": 64, "width": 128, "height": 128, "args": [1, 0, 0]]"#;
    format!(r#"MetalView("solid", instances: [{}]{animated}).frame(width: 128, height: 128)"#, vec![record; count].join(", "))
}

fn solid(code: &str, views: &[String]) -> Vec<Shown> {
    let page = format!("shader solid \"\"\"\n{code}\n\"\"\"\nVStack(spacing: 0) {{\n{}\n}}", views.join("\n"));
    shown(&page, Trust::Untrusted, [128., 128. * views.len() as f64], 1.)
}

#[test]
fn every_still_list_of_a_page_is_drawn_in_one_frame() {
    let images = solid("LOOM_INSTANCE(solid) { return half4(half3(instance.args.rgb), 1); }", &vec![layers(1, ""); 12]);
    assert_eq!(images.len(), 12);
    for (sides, pixels) in images {
        assert_eq!(sides, [128, 128]);
        assert!(pixels.as_chunks::<4>().0.iter().all(|&pixel| pixel == [255, 0, 0, 255]));
    }
}

#[test]
fn overlapping_and_costly_instances_lose_pixels_before_they_disappear() {
    let code = "LOOM_INSTANCE(solid) {
    float sum = 0;
    for (int i = 0; i < 64; i++) { sum += sin(instance.uv.x * float(i)); }
    return half4(half3(instance.args.rgb), sum > 1000.0 ? 0 : 1);
}";
    let picture = |view: String| {
        let images = solid(code, &[view]);
        let [(sides, pixels)] = &images[..] else { panic!("no picture") };
        assert_eq!(pixels.len(), sides[0] * sides[0] * 4);
        assert_eq!(pixels[..4], [255, 0, 0, 255]);
        sides[0]
    };
    let one = picture(layers(1, ""));
    let many = picture(layers(40, ""));
    let moving = picture(layers(1, ", animated: true"));
    assert!(one < 128 && many < one && moving < one, "{one} {many} {moving}");
}

#[test]
fn moving_lists_all_keep_a_picture_in_every_frame() {
    let items: Vec<String> = (0..1000)
        .map(|i| format!(r#"["x": {}, "y": {}, "width": 4, "height": 4, "args": [1, 0, 0]]"#, i % 40 * 10 + 5, i / 40 * 10 + 5))
        .collect();
    let view = format!(r#"MetalView("solid", instances: items, animated: true).frame(width: 400, height: 250)"#);
    let page = format!(
        "shader solid \"\"\"
LOOM_INSTANCE(solid) {{
    float sum = 0;
    for (int i = 0; i < 48; i++) {{ sum += sin(instance.uv.x * float(i)); }}
    return half4(half3(instance.args.rgb), sum > 1000.0 ? 0 : 1);
}}
\"\"\"
state items = [{}]
VStack(spacing: 0) {{\n{}\n}}",
        items.join(", "),
        vec![view; 5].join("\n")
    );
    for images in frames(&page, Trust::App, [400., 1250.], 2., 3) {
        assert_eq!(images.len(), 5);
        assert!(images.iter().all(|(_, pixels)| pixels.contains(&255)));
        assert!(images[1..].iter().all(|(sides, _)| sides[0] < images[0].0[0]), "moving lists share the work of a frame");
    }
}

#[test]
fn lists_with_a_changing_asset_are_drawn_again_in_every_frame() {
    use loom_runtime::{model::SlotId, page::{Page, Surface}, session::{Event, Input}};
    let view = r#"MetalView("atlas", instances: [["x": 8, "y": 8, "width": 16, "height": 16]], textures: [["asset": "pair"]]).frame(width: 16, height: 16)"#;
    let source = format!("state turn = 0\nVStack(spacing: 0) {{\nRect().frame(width: 1, height: 1).opacity(turn == 1 ? 0.5 : 1)\n{}\n}}", [view; 5].join("\n"));
    let options = Options {
        trust: loom_compiler::Trust::App,
        prelude: None,
        libraries: &Libraries::standard(),
        resolver: None,
        source_id: None,
        lints: false,
        pixels: false,
    };
    let bytes = loom_compiler::compile(&source, &options).unwrap().document.encoded().unwrap();
    let surface = Surface { viewport: loom_render::runtime::Size { width: 16., height: 81. }, ..Surface::default() };
    let mut page = Page::open_bytes(&bytes, Trust::App, &[], &[], surface, &mut Room).unwrap();
    let mut scenes = ScenePictures::default();
    for (turn, color) in [[255, 0, 0, 255], [0, 0, 255, 255], [0, 255, 0, 255]].into_iter().enumerate() {
        let picture = FillPicture::new(1, 1, &color, false).unwrap();
        let shot = page.step(&[Event::Set(SlotId(0), Input::Int(turn as i64))], &[], surface, &mut Room).unwrap();
        scenes
            .prepare_with_sprites(&shot, 1., true, |_, _| Ok(None), |_| None, |_| {
                Ok(Some(ShownTexture { picture: Some(picture.clone()), ..Default::default() }))
            })
            .unwrap();
        assert_eq!(scenes.images().len(), 5);
        assert!(scenes.images().iter().all(|image| image.pixels.as_chunks::<4>().0.iter().all(|&pixel| pixel == color)), "{turn}");
    }
}

#[test]
fn a_list_whose_shader_is_too_costly_for_one_pixel_is_not_drawn() {
    let loops = "for (int i = 0; i < 1024; i++) { for (int j = 0; j < 64; j++) {";
    let waves: Vec<String> = (0..52)
        .map(|i| {
            let call = if i == 0 { "sum = sin(x); ".to_string() } else { format!("sum = wave{}(x); ", i - 1) };
            format!("float wave{i}(float x) {{ float sum = 0; {loops} {} }} }} return sum; }}", call.repeat(16))
        })
        .collect();
    let wave = format!("float wave(float x) {{ float sum = 0; {loops} sum += sin(x * float(i + j)); }} }} return sum; }}");
    for (code, body) in [
        (wave, "for (int i = 0; i < 1024; i++) { sum += wave(float(i)); }"),
        (waves.join("\n"), "for (int i = 0; i < 0; i++) { sum += wave51(1); } sum += wave51(1);"),
    ] {
        let code = format!("{code}\nLOOM_INSTANCE(solid) {{ float sum = 0; {body} return half4(sum); }}");
        assert_eq!(solid(&code, &[layers(1, "")]), [], "{body}");
    }
}

#[test]
fn an_atlas_of_an_unfit_asset_is_refused() {
    let read = |texture: &str| {
        let source = format!(r#"MetalView("atlas", instances: [["x": 8, "y": 8, "width": 16, "height": 16]], textures: [[{texture}]]).frame(width: 16, height: 16)"#);
        let options = Options {
            trust: loom_compiler::Trust::App,
            prelude: None,
            libraries: &Libraries::standard(),
            resolver: None,
            source_id: None,
            lints: false,
            pixels: false,
        };
        let bytes = loom_compiler::compile(&source, &options).unwrap().document.encoded().unwrap();
        let surface = PageSurface { viewport: Size { width: 16., height: 16. }, ..PageSurface::default() };
        let page = Page::open_bytes(&bytes, Trust::App, &[], &[], surface, &mut Room).unwrap();
        let shot = page.snapshot().unwrap();
        shot.display.drawing().map_or(0, |drawing| drawing.shaders.len())
    };
    assert_eq!(read(r#""asset": "pair", "filter": "linear""#), 1);
    assert_eq!(read(r#""asset": "pair", "filter": "trilinear""#), 0);
    assert_eq!(read(r#""asset": "pair", "grid": [2, 1]"#), 1);
    assert_eq!(read(r#""asset": "pair", "grid": [2, 0]"#), 0);
}
