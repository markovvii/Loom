diagnostic(off, derivative_uniformity);

struct LoomUniforms {
    size: vec2<f32>,
    time: f32,
    scale: f32,
    args: array<vec4<f32>, 8>,
    contentScale: f32,
    sourceScale: f32,
    targetSize: vec2<f32>,
    origin: vec2<f32>,
    lodBias: vec2<f32>,
}

struct LoomInstance {
    uv: vec2<f32>,
    cellUV: vec2<f32>,
    opacity: f32,
    cell: f32,
    index: f32,
    args: vec4<f32>,
    cellRect: vec4<f32>,
    cellBox: vec4<f32>,
}

@group(0) @binding(0) var<uniform> u: LoomUniforms;
@group(0) @binding(1) var loom_content: texture_2d<f32>;
@group(0) @binding(2) var loom_first: texture_2d<f32>;
@group(0) @binding(3) var loom_second: texture_2d<f32>;
@group(0) @binding(4) var loom_source: texture_2d<f32>;
@group(0) @binding(5) var loom_sampler0: sampler;
@group(0) @binding(6) var loom_sampler1: sampler;
@group(0) @binding(7) var loom_linear: sampler;

var<private> loom_instance: LoomInstance;

fn loom_pixel(t: texture_2d<f32>, p: vec2<f32>, scale: f32) -> vec4<f32> {
    let size = vec2<f32>(textureDimensions(t));
    let px = p * scale;
    let inside = px.x >= 0.0 && px.y >= 0.0 && px.x <= size.x && px.y <= size.y;
    return select(vec4<f32>(0.0), textureSampleLevel(t, loom_linear, px / max(size, vec2<f32>(1.0)), 0.0), inside);
}

struct LoomVertexOut {
    @builtin(position) position: vec4<f32>,
}

@vertex fn loom_vertex(@builtin(vertex_index) index: u32) -> LoomVertexOut {
    let corner = vec2<f32>(f32(index & 1u), f32(index >> 1u));
    let pixels = u.origin + corner * u.size * u.scale;
    let clip = pixels / max(u.targetSize, vec2<f32>(1.0)) * vec2<f32>(2.0, -2.0) + vec2<f32>(-1.0, 1.0);
    return LoomVertexOut(vec4<f32>(clip, 0.0, 1.0));
}
@fragment fn loom_fragment(@builtin(position) loom_frag: vec4<f32>) -> @location(0) vec4<f32> {
    let loom_position = (loom_frag.xy - u.origin) / u.scale;
    var v0: vec2<f32>;
    var v1: vec2<f32>;
    var v2: f32;
    var v3: vec4<f32>;
    var v4: vec4<f32>;
    var v5: vec4<f32>;
    var v6: f32;
    var v7: f32;
    var v8: vec4<f32>;
    v0 = loom_position;
    v1 = (v0 / max(u.size, vec2<f32>(1.0f)));
    v2 = (u.time * select(0.4f, u.args[3].x, (u.args[3].x != 0.0f)));
    v3 = select(vec4<f32>(0.36f, 0.32f, 0.96f, 1.0f), vec4<f32>((u.args[0].xyz * u.args[0].w), u.args[0].w), (u.args[0].w > 0.0f));
    v4 = select(vec4<f32>(0.85f, 0.3f, 0.75f, 1.0f), vec4<f32>((u.args[1].xyz * u.args[1].w), u.args[1].w), (u.args[1].w > 0.0f));
    v5 = select(vec4<f32>(0.2f, 0.7f, 0.95f, 1.0f), vec4<f32>((u.args[2].xyz * u.args[2].w), u.args[2].w), (u.args[2].w > 0.0f));
    v6 = (0.5f + (0.5f * sin((((v1.x * 3.1f) + (v2 * 1.3f)) + sin(((v1.y * 2.3f) + v2))))));
    v7 = (0.5f + (0.5f * sin((((v1.y * 3.7f) - (v2 * 0.9f)) + sin(((v1.x * 1.9f) - (v2 * 1.1f)))))));
    v8 = mix(v3, v4, vec4<f32>(v6));
    return mix(v8, v5, vec4<f32>((v7 * 0.6f)));
    return vec4<f32>();
}
