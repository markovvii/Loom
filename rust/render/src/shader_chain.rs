use loom_pixels::taps;
use loom_raster_3d::metal::{self, Command, Format, Load, Slot, Stage};
use loom_runtime::display::{FillBlur, SceneShader, ShaderArguments, ShaderPass};
use loom_runtime::hashing::WordHasher;
use loom_scene_3d::instance_row;
use std::hash::{Hash, Hasher};

const MAX_SIGMA: f32 = 40.;
const UNIFORM: usize = 140;
const SMALLEST: f32 = 0.01;
const TAPS: usize = 128;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Pass {
    shader: bool,
    radius: [f32; 2],
    scale: [f32; 2],
    extends: bool,
    linear: bool,
    within: Option<[f32; 4]>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Blur {
    vertical: bool,
    sigma: f32,
    extends: bool,
    within: Option<[f32; 4]>,
    linear: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Kind {
    Shader(usize),
    Copy,
    Blur(Blur),
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct Draw {
    kind: Kind,
    size: [usize; 2],
    into_target: bool,
    scale: f64,
    content_scale: f64,
}

fn larger(first: f32, second: f32) -> f32 {
    if second >= first { second } else { first }
}

fn smaller(first: f32, second: f32) -> f32 {
    if second < first { second } else { first }
}

fn side(target: usize, scale: f32) -> usize {
    ((target as f64 * f64::from(scale)).round() as usize).max(1)
}

impl Pass {
    fn shows(&self, scale: f32) -> bool {
        self.shader || larger(self.radius[0], self.radius[1]) * scale > SMALLEST
    }

    fn sigma(&self, current: [usize; 2], target: [usize; 2], scale: f32) -> f32 {
        let across = self.radius[0] * current[0] as f32 / target[0] as f32;
        let down = self.radius[1] * current[1] as f32 / target[1] as f32;
        larger(across, down) * scale
    }
}

impl Blur {
    fn uniform(&self) -> [f32; UNIFORM] {
        let taps = taps(self.sigma);
        let mut out = [0.; UNIFORM];
        out[0] = if self.vertical { 0. } else { 1. };
        out[1] = if self.vertical { 1. } else { 0. };
        out[2] = (taps.len() / 2) as f32;
        out[3] = if self.extends { 1. } else { 0. };
        for (slot, tap) in out[4..4 + TAPS].iter_mut().zip(&taps) {
            *slot = *tap;
        }
        if let Some(within) = self.within {
            out[4 + TAPS..8 + TAPS].copy_from_slice(&within);
        }
        out[8 + TAPS] = if self.linear { 1. } else { 0. };
        out
    }
}

pub fn within(rect: [f32; 4], size: [f64; 2]) -> Option<[f32; 4]> {
    if !(size[0] > 0. && size[1] > 0.) {
        return None;
    }
    let [wide, high] = [size[0] as f32, size[1] as f32];
    let left = larger(0., smaller(1., rect[0] / wide));
    let top = larger(0., smaller(1., rect[1] / high));
    let right = larger(left, smaller(1., (rect[0] + rect[2]) / wide));
    let bottom = larger(top, smaller(1., (rect[1] + rect[3]) / high));
    (right > left && bottom > top).then_some([left, top, right, bottom])
}

fn plan(passes: &[Pass], target: [usize; 2], size: [f64; 2], scale: f64) -> Vec<Draw> {
    let mut draws = Vec::new();
    let mut current = target;
    let narrow = scale as f32;
    let copy = |size, into_target| Draw { kind: Kind::Copy, size, into_target, scale, content_scale: scale };
    for (index, pass) in passes.iter().enumerate() {
        let last = index == passes.len() - 1;
        let scaled = [side(target[0], pass.scale[0]), side(target[1], pass.scale[1])];
        if pass.shader {
            draws.push(Draw {
                kind: Kind::Shader(index),
                size: scaled,
                into_target: last && scaled == target,
                scale: scale * scaled[0] as f64 / target[0] as f64,
                content_scale: scale * current[0] as f64 / target[0] as f64,
            });
            current = scaled;
            continue;
        }
        if !pass.shows(narrow) {
            continue;
        }
        while pass.sigma(current, target, narrow) > MAX_SIGMA && current[0] > 2 && current[1] > 2 {
            current = [(current[0] / 2).max(1), (current[1] / 2).max(1)];
            draws.push(copy(current, false));
        }
        let output = [current[0].min(scaled[0]), current[1].min(scaled[1])];
        let horizontal = Blur {
            vertical: false,
            sigma: pass.radius[0] * narrow * current[0] as f32 / target[0] as f32,
            extends: pass.extends,
            within: pass.within.and_then(|rect| within(rect, size)),
            linear: pass.linear,
        };
        let vertical = Blur {
            vertical: true,
            sigma: pass.radius[1] * narrow * current[1] as f32 / target[1] as f32,
            extends: pass.extends,
            within: None,
            linear: pass.linear,
        };
        draws.push(Draw { kind: Kind::Blur(horizontal), size: [output[0], current[1]], ..copy(output, false) });
        draws.push(Draw { kind: Kind::Blur(vertical), ..copy(output, last && output == target) });
        current = output;
    }
    if !passes.is_empty() && draws.last().is_none_or(|draw| !draw.into_target) {
        draws.push(copy(target, true));
    }
    draws
}

const MAIN: u8 = 0;
const BLUR: u8 = 1;
const COPY: u8 = 2;
const FIRST_PASS: u8 = 3;
const TARGETS: [Slot; 8] =
    [Slot::Scene, Slot::Half, Slot::Quarter, Slot::Eighth, Slot::Sixteenth, Slot::Smaller, Slot::Smallest, Slot::Color];

impl From<&FillBlur> for Pass {
    fn from(blur: &FillBlur) -> Self {
        Self {
            shader: false,
            radius: blur.radius,
            scale: blur.scale,
            extends: blur.flags & 1 != 0,
            linear: blur.flags & 2 != 0,
            within: (blur.flags & 4 != 0).then_some(blur.within),
        }
    }
}

impl From<&ShaderPass> for Pass {
    fn from(pass: &ShaderPass) -> Self {
        pass.blur.as_ref().map_or(Self { shader: true, scale: pass.scale, ..Self::default() }, Self::from)
    }
}

struct List<'a> {
    shader: &'a SceneShader,
    size: [f64; 2],
    scale: f64,
    bytes: Vec<u8>,
    commands: Vec<Command>,
    targets: Vec<[usize; 2]>,
}

impl List<'_> {
    fn table(&mut self, stage: Stage, rows: impl IntoIterator<Item = f32>, count: usize) {
        let offset = self.bytes.len();
        self.bytes.extend(rows.into_iter().flat_map(f32::to_le_bytes));
        let stride = (self.bytes.len() - offset) / count;
        self.commands.push(Command::Buffer { stage, index: 1, offset, stride, count });
    }

    fn target(&mut self, size: [usize; 2], read: Option<usize>, is_kept: bool) -> usize {
        let is_free = |at: &usize| Some(*at) != read && !(is_kept && *at == 0);
        let known = self.targets.iter().enumerate().filter(|(_, target)| **target == size);
        if let Some(at) = known.map(|(at, _)| at).find(is_free) {
            return at;
        }
        let count = self.targets.len();
        let at = if count < TARGETS.len() { count } else { (0..count).rfind(is_free).unwrap_or_default() };
        self.targets.resize(count.max(at + 1), size);
        self.targets[at] = size;
        self.commands.push(Command::Target {
            slot: TARGETS[at],
            format: Format::Bgra,
            size,
            samples: 1,
            is_passing: false,
        });
        at
    }

    fn open(&mut self, slot: Slot, pipeline: u8, arguments: &ShaderArguments, step: &Draw) {
        let [width, height] = self.size.map(|side| side as f32);
        let [wide, high] = step.size.map(|side| side as f32);
        let offset = self.bytes.len();
        let data = [width, height, 0., step.scale as f32].into_iter()
            .chain(arguments.as_flattened().iter().copied())
            .chain([step.content_scale as f32, self.scale as f32, wide, high]);
        self.bytes.extend(data.flat_map(f32::to_le_bytes));
        self.commands.push(Command::Pass(metal::Pass::of([Some(slot), None], Load::Cleared)));
        self.commands.extend([Command::Shader(pipeline), Command::Uniforms { offset }]);
    }

    fn first(&mut self, is_fill: bool) {
        let shader = self.shader;
        if let Some(placed) = &shader.placed {
            self.strips(placed.count);
        } else if let Some(instances) = &shader.instances {
            if !instances.is_empty() {
                let texture = shader.textures[0].as_ref();
                let rows = instances.iter().flat_map(|instance| instance_row(instance, None, texture));
                self.table(Stage::Vertex, rows, instances.len());
            }
            self.strips(instances.len());
        } else if !is_fill && shader.name.as_ref() == "scatter" {
            if let [columns, rows, ..] = shader.starts[..] {
                self.table(Stage::Vertex, shader.starts.iter().copied(), 1);
                self.commands.push(Command::Draw { vertices: columns as usize * rows as usize * 6, instances: 1 });
            }
        } else {
            self.strips(1);
        }
        self.commands.push(Command::End);
    }

    fn strips(&mut self, instances: usize) {
        self.commands.extend((instances > 0).then_some(Command::Strip { instances }));
    }

    fn key(&self) -> u64 {
        let mut key = WordHasher::default();
        self.shader.name.hash(&mut key);
        self.shader.arguments.as_flattened().iter().for_each(|value| value.to_bits().hash(&mut key));
        [self.size[0], self.size[1], self.scale].map(f64::to_bits).hash(&mut key);
        key.finish()
    }
}

pub fn list(shader: &SceneShader, is_fill: bool, size: [f64; 2], scale: f64) -> Option<metal::Draw> {
    let target = size.map(|side| (side * scale).ceil() as usize);
    let passes: Vec<Pass> = shader.passes.iter().map(Pass::from).chain(shader.blurs.iter().map(Pass::from)).collect();
    let steps = plan(&passes, target, size, scale);
    let surface = Command::Surface { size: target, linear: false, is_read: false, keeps: 0 };
    let rows = shader.instances.as_ref().map_or(0, |items| items.len());
    let bytes = Vec::with_capacity(metal::SHADER_UNIFORMS + rows * size_of::<[f32; 20]>());
    let mut list = List { shader, size, scale, bytes, commands: vec![surface], targets: Vec::new() };
    let is_plain = shader.instances.is_none() && shader.placed.is_none() && shader.textures.iter().all(Option::is_none);
    let is_kept = is_fill && is_plain && !steps.is_empty();
    let mut read = (!steps.is_empty()).then(|| list.target(target, None, false));
    if is_kept {
        list.commands.push(Command::Kept { slot: TARGETS[0], key: list.key() });
    }
    let whole = Draw { kind: Kind::Shader(0), size: target, into_target: read.is_none(), scale, content_scale: scale };
    list.open(read.map_or(Slot::Screen, |at| TARGETS[at]), MAIN, &shader.arguments, &whole);
    list.first(is_fill);
    for step in &steps {
        let into = (!step.into_target).then(|| list.target(step.size, read, is_kept));
        let (pipeline, arguments) = match step.kind {
            Kind::Blur(_) => (BLUR, ShaderArguments::default()),
            Kind::Copy => (COPY, ShaderArguments::default()),
            Kind::Shader(at) => {
                let earlier = passes[..at].iter().filter(|pass| pass.shader).count();
                (FIRST_PASS + earlier as u8, shader.passes[at].arguments)
            }
        };
        list.open(into.map_or(Slot::Screen, |at| TARGETS[at]), pipeline, &arguments, step);
        list.commands.push(Command::Shown { index: 0, slot: TARGETS[read?] });
        if let Kind::Blur(blur) = step.kind {
            list.table(Stage::Fragment, blur.uniform(), 1);
        }
        list.strips(1);
        list.commands.push(Command::End);
        read = into;
    }
    metal::Draw::new(list.bytes, list.commands).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use loom_runtime::display::{ShaderInstance, ShaderPlacement};
    use std::sync::Arc;

    fn blur(radius: [f32; 2], scale: [f32; 2]) -> Pass {
        Pass { radius, scale, ..Pass::default() }
    }

    fn shader(scale: [f32; 2]) -> Pass {
        Pass { shader: true, scale, ..Pass::default() }
    }

    fn drawn(passes: &[Pass], target: [usize; 2], scale: f64) -> Vec<Draw> {
        plan(passes, target, [target[0] as f64 / scale, target[1] as f64 / scale], scale)
    }

    fn blurs(draws: &[Draw]) -> Vec<Blur> {
        draws.iter().filter_map(|draw| if let Kind::Blur(blur) = draw.kind { Some(blur) } else { None }).collect()
    }

    fn sizes(draws: &[Draw]) -> Vec<[usize; 2]> {
        draws.iter().map(|draw| draw.size).collect()
    }

    fn kinds(draws: &[Draw]) -> Vec<Kind> {
        draws.iter().map(|draw| draw.kind).collect()
    }

    fn targets(draws: &[Draw]) -> Vec<bool> {
        draws.iter().map(|draw| draw.into_target).collect()
    }

    fn sigmas(draws: &[Draw]) -> Vec<f32> {
        blurs(draws).iter().map(|blur| blur.sigma).collect()
    }

    #[test]
    fn no_passes_draw_nothing() {
        assert!(drawn(&[], [100, 60], 1.).is_empty());
    }

    #[test]
    fn a_blur_at_full_size_ends_in_the_target() {
        let pass = Pass { extends: true, linear: true, ..blur([2., 3.], [1., 1.]) };
        let across = Blur { vertical: false, sigma: 4., extends: true, within: None, linear: true };
        let down = Blur { vertical: true, sigma: 6., ..across };
        assert_eq!(drawn(&[pass], [100, 60], 2.), [
            Draw { kind: Kind::Blur(across), size: [100, 60], into_target: false, scale: 2., content_scale: 2. },
            Draw { kind: Kind::Blur(down), size: [100, 60], into_target: true, scale: 2., content_scale: 2. },
        ]);
    }

    #[test]
    fn a_reduced_last_pass_is_copied_into_the_target() {
        assert_eq!(drawn(&[shader([0.5, 0.25])], [100, 60], 2.), [
            Draw { kind: Kind::Shader(0), size: [50, 15], into_target: false, scale: 1., content_scale: 2. },
            Draw { kind: Kind::Copy, size: [100, 60], into_target: true, scale: 2., content_scale: 2. },
        ]);
    }

    #[test]
    fn a_shader_reads_the_previous_pass_at_its_own_scale() {
        assert_eq!(drawn(&[shader([0.5, 0.5]), shader([1., 1.])], [100, 60], 2.), [
            Draw { kind: Kind::Shader(0), size: [50, 30], into_target: false, scale: 1., content_scale: 2. },
            Draw { kind: Kind::Shader(1), size: [100, 60], into_target: true, scale: 2., content_scale: 1. },
        ]);
    }

    #[test]
    fn a_blur_without_radius_is_skipped_and_the_result_still_reaches_the_target() {
        let none = blur([0.004, 0.], [1., 1.]);
        assert_eq!(kinds(&drawn(&[none], [100, 60], 1.)), [Kind::Copy]);
        let draws = drawn(&[shader([1., 1.]), none], [100, 60], 1.);
        assert_eq!(kinds(&draws), [Kind::Shader(0), Kind::Copy]);
        assert_eq!(targets(&draws), [false, true]);
    }

    #[test]
    fn a_wide_blur_halves_the_picture_until_its_sigma_fits() {
        let draws = drawn(&[blur([100., 50.], [1., 1.])], [400, 200], 1.);
        assert_eq!(sizes(&draws), [[200, 100], [100, 50], [100, 50], [100, 50], [400, 200]]);
        assert_eq!(targets(&draws), [false, false, false, false, true]);
        assert_eq!(sigmas(&draws), [25., 12.5]);
    }

    #[test]
    fn halving_stops_at_two_pixels() {
        let draws = drawn(&[blur([100., 100.], [1., 1.])], [400, 5], 1.);
        assert_eq!(draws[0].size, [200, 2]);
        assert_eq!(draws.iter().filter(|draw| draw.kind == Kind::Copy).count(), 2);
        assert_eq!(sigmas(&draws), [50., 40.]);
    }

    #[test]
    fn a_reduced_blur_shrinks_one_axis_per_direction() {
        let draws = drawn(&[blur([4., 4.], [0.5, 0.5]), blur([4., 4.], [1., 1.])], [100, 60], 1.);
        assert_eq!(sizes(&draws), [[50, 60], [50, 30], [50, 30], [50, 30], [100, 60]]);
        assert_eq!(sigmas(&draws), [4., 4., 2., 2.]);
    }

    #[test]
    fn only_the_horizontal_direction_carries_the_rectangle() {
        let pass = Pass { extends: true, within: Some([25., 15., 50., 90.]), ..blur([2., 2.], [1., 1.]) };
        let held: Vec<_> = blurs(&drawn(&[pass], [100, 60], 1.)).iter().map(|blur| blur.within).collect();
        assert_eq!(held, [Some([0.25, 0.25, 0.75, 1.]), None]);
        assert_eq!(within([120., 0., 10., 10.], [100., 60.]), None);
        assert_eq!(within([0., 0., 10., 10.], [0., 0.]), None);
    }

    #[test]
    fn the_uniform_holds_direction_taps_rectangle_and_light() {
        let blur = Blur { vertical: false, sigma: 2., extends: true, within: Some([0.1, 0.2, 0.3, 0.4]), linear: true };
        let taps = taps(2.);
        let uniform = blur.uniform();
        assert_eq!(uniform.len(), 140);
        assert_eq!(uniform[..4], [1., 0., (taps.len() / 2) as f32, 1.]);
        assert_eq!(uniform[4..4 + taps.len()], taps);
        assert_eq!(uniform[132..137], [0.1, 0.2, 0.3, 0.4, 1.]);
        let widest = Blur { vertical: true, sigma: MAX_SIGMA, ..Blur::default() };
        assert_eq!(widest.uniform()[..4], [0., 1., 61., 0.]);
    }

    #[test]
    fn a_rectangle_is_cut_to_the_picture() {
        assert_eq!(within([12., 0., 24., 60.], [48., 48.]), Some([0.25, 0., 0.75, 1.]));
    }

    fn scene(name: &str) -> SceneShader {
        SceneShader {
            name: name.into(),
            arguments: std::array::from_fn(|i| [i as f32; 4]),
            seconds: 7.,
            moving: false,
            passes: Vec::new(),
            blurs: Vec::new(),
            starts: Vec::new(),
            columns: 0,
            textures: [None, None],
            instances: None,
            placed: None,
            glyph_atlas: None,
        }
    }

    fn soft(radius: f32, scale: f32) -> FillBlur {
        FillBlur { radius: [radius; 2], scale: [scale; 2], flags: 0, within: [0.; 4] }
    }

    fn step(name: Option<&str>, blur: Option<FillBlur>, scale: f32) -> ShaderPass {
        ShaderPass { name: name.map(Arc::from), arguments: [[9.; 4]; 8], scale: [scale; 2], pointer: None, blur }
    }

    fn numbers(list: &metal::Draw, offset: usize, count: usize) -> Vec<f32> {
        let bytes = &list.bytes()[offset..offset + count * 4];
        bytes.chunks_exact(4).map(|value| f32::from_le_bytes(value.try_into().unwrap())).collect()
    }

    fn opened(slot: Slot, pipeline: u8, offset: usize) -> [Command; 3] {
        let pass = metal::Pass::of([Some(slot), None], Load::Cleared);
        [Command::Pass(pass), Command::Shader(pipeline), Command::Uniforms { offset }]
    }

    fn placed(slot: Slot, size: [usize; 2]) -> Command {
        Command::Target { slot, format: Format::Bgra, size, samples: 1, is_passing: false }
    }

    fn surface(size: [usize; 2]) -> Command {
        Command::Surface { size, linear: false, is_read: false, keeps: 0 }
    }

    #[test]
    fn a_shader_without_passes_is_one_strip_on_the_screen() {
        let list = list(&scene("aurora"), true, [50.2, 30.], 2.).unwrap();
        let [pass, shader, uniforms] = opened(Slot::Screen, MAIN, 0);
        let expected = [surface([101, 60]), pass, shader, uniforms, Command::Strip { instances: 1 }, Command::End];
        assert_eq!(list.commands(), expected);
        assert_eq!(numbers(&list, 0, 4), [50.2, 30., 0., 2.]);
        assert_eq!(numbers(&list, 16, 32), scene("aurora").arguments.as_flattened());
        assert_eq!(numbers(&list, 144, 4), [2., 2., 101., 60.]);
        assert_eq!(list.bytes().len(), 160);
    }

    #[test]
    fn passes_read_one_another_and_the_last_one_reaches_the_screen() {
        let mut shader = scene("blob");
        shader.passes =
            vec![step(None, Some(soft(2., 1.)), 1.), step(Some("bevel"), None, 0.5), step(Some("shine"), None, 1.)];
        let list = list(&shader, true, [100., 60.], 1.).unwrap();
        let key = list.commands().iter().find_map(|command| match command {
            Command::Kept { slot: Slot::Scene, key } => Some(*key),
            _ => None,
        });
        let strip = [Command::Strip { instances: 1 }, Command::End];
        let blur = |offset| Command::Buffer { stage: Stage::Fragment, index: 1, offset, stride: UNIFORM * 4, count: 1 };
        let read = |slot| Command::Shown { index: 0, slot };
        let mut expected = vec![surface([100, 60]), placed(Slot::Scene, [100, 60])];
        expected.push(Command::Kept { slot: Slot::Scene, key: key.unwrap() });
        expected.extend(opened(Slot::Scene, MAIN, 0).into_iter().chain(strip));
        expected.push(placed(Slot::Half, [100, 60]));
        expected.extend(opened(Slot::Half, BLUR, 160).into_iter().chain([read(Slot::Scene), blur(320)]).chain(strip));
        expected.push(placed(Slot::Quarter, [100, 60]));
        expected
            .extend(opened(Slot::Quarter, BLUR, 880).into_iter().chain([read(Slot::Half), blur(1040)]).chain(strip));
        expected.push(placed(Slot::Eighth, [50, 30]));
        expected.extend(opened(Slot::Eighth, FIRST_PASS, 1600).into_iter().chain([read(Slot::Quarter)]).chain(strip));
        expected
            .extend(opened(Slot::Screen, FIRST_PASS + 1, 1760).into_iter().chain([read(Slot::Eighth)]).chain(strip));
        assert_eq!(list.commands(), expected);
        assert_eq!(numbers(&list, 1600, 8), [100., 60., 0., 0.5, 9., 9., 9., 9.]);
        assert_eq!(numbers(&list, 1600 + 144, 4), [1., 1., 50., 30.]);
        assert_eq!(numbers(&list, 176, 32), [0.; 32]);
        assert_eq!(numbers(&list, 320, UNIFORM), Blur { sigma: 2., ..Blur::default() }.uniform());
    }

    #[test]
    fn only_a_fill_without_inputs_keeps_its_first_picture() {
        let key = |shader: &SceneShader, is_fill, size| {
            list(shader, is_fill, [size, 60.], 1.).unwrap().commands().iter().find_map(|command| match command {
                Command::Kept { key, .. } => Some(*key),
                _ => None,
            })
        };
        let mut shader = scene("blob");
        shader.passes = vec![step(None, Some(soft(2., 1.)), 1.)];
        let first = key(&shader, true, 100.);
        assert!(first.is_some());
        shader.passes = vec![step(None, Some(soft(8., 1.)), 1.)];
        assert_eq!(key(&shader, true, 100.), first);
        assert_ne!(key(&shader, true, 101.), first);
        shader.arguments[3][1] = 0.5;
        assert_ne!(key(&shader, true, 100.), first);
        assert_eq!(key(&shader, false, 100.), None);
        shader.placed = Some(ShaderPlacement { name: "rain".into(), count: 3 });
        assert_eq!(key(&shader, true, 100.), None);
        assert_eq!(key(&scene("blob"), true, 100.), None);
    }

    #[test]
    fn instances_and_placed_quads_are_drawn_as_many_strips() {
        let mut shader = scene("quad");
        let values = [1., 2., 3., 4., 5., 180., 7., 8., 9., 10., 11.];
        shader.instances = Some([ShaderInstance { key: None, values, cell: 6, glyph: None }; 1].into());
        let drawn = list(&shader, true, [10., 10.], 1.).unwrap();
        let rows = Command::Buffer { stage: Stage::Vertex, index: 1, offset: 160, stride: 80, count: 1 };
        assert_eq!(drawn.commands()[4..], [rows, Command::Strip { instances: 1 }, Command::End]);
        let turn = 180. * std::f32::consts::PI / 180.;
        let row = [1., 2., 3., 4., 5., turn, 1., 6., 0., 0., 1., 1., 8., 9., 10., 11., 0., 0., 0., 0.];
        assert_eq!(numbers(&drawn, 160, 20), row);
        shader.instances = Some([].into());
        assert_eq!(list(&shader, true, [10., 10.], 1.).unwrap().commands()[4..], [Command::End]);
        shader.instances = None;
        shader.placed = Some(ShaderPlacement { name: "rain".into(), count: 30 });
        let drawn = list(&shader, true, [10., 10.], 1.).unwrap();
        assert_eq!(drawn.commands()[4..], [Command::Strip { instances: 30 }, Command::End]);
        assert_eq!(drawn.bytes().len(), 160);
    }

    #[test]
    fn grid_cells_wrap_and_keep_an_unsized_instance_unsized() {
        use loom_runtime::display::{ShaderTexture, TextureFilter, TextureSource, TextureWrap};
        use std::num::NonZeroU16;

        let mut shader = scene("atlas");
        let tile = |cell| ShaderInstance { key: None, values: [0.; 11], cell, glyph: None };
        shader.instances = Some([tile(6), tile(9), tile(1)].into());
        shader.textures[0] = Some(ShaderTexture {
            source: TextureSource::Asset("sheet".into()),
            grid: Some([4, 2].map(|n| NonZeroU16::new(n).unwrap())),
            wrap: TextureWrap::Clamp,
            filter: TextureFilter::Nearest,
        });
        let drawn = list(&shader, true, [10., 10.], 1.).unwrap();
        let data = numbers(&drawn, 160, 60);
        assert_eq!(data[2..4], [0., 0.]);
        assert_eq!(data[8..12], [0.5, 0.5, 0.25, 0.5]);
        assert_eq!(data[28..32], [0.25, 0., 0.25, 0.5]);
        assert_eq!(data[28..32], data[48..52]);
    }

    #[test]
    fn scattered_blocks_are_two_triangles_each() {
        let mut shader = scene("scatter");
        shader.starts = vec![50., 25., 2., 0.];
        let drawn = list(&shader, false, [100., 50.], 1.).unwrap();
        let grid = Command::Buffer { stage: Stage::Vertex, index: 1, offset: 160, stride: 16, count: 1 };
        assert_eq!(drawn.commands()[4..], [grid, Command::Draw { vertices: 7500, instances: 1 }, Command::End]);
        assert_eq!(numbers(&drawn, 160, 4), [50., 25., 2., 0.]);
    }

    #[test]
    fn a_chain_longer_than_its_targets_draws_over_one_that_nothing_reads() {
        let mut shader = scene("blob");
        shader.passes = [0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2].map(|scale| step(Some("tint"), None, scale)).into();
        let drawn = list(&shader, true, [100., 100.], 1.).unwrap();
        let targets = drawn.commands().iter().filter_map(|command| match command {
            Command::Target { slot, size, .. } => Some((*slot, size[0])),
            _ => None,
        });
        let own = TARGETS.into_iter().zip([100, 90, 80, 70, 60, 50, 40, 30]);
        assert_eq!(targets.collect::<Vec<_>>(), own.chain([(Slot::Smallest, 20)]).collect::<Vec<_>>());
    }

    #[test]
    fn a_shader_without_a_side_or_beyond_the_longest_one_has_no_list() {
        for size in [[0., 10.], [10., -1.], [f64::NAN, 10.], [16_385., 10.]] {
            assert!(list(&scene("aurora"), true, size, 1.).is_none(), "{size:?}");
        }
    }
}
