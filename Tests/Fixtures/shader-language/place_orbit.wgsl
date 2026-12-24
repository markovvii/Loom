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
fn lf0(p0: f32, p1: f32) -> f32 {
    var v0: f32 = p0;
    var v1: f32 = p1;
    return ((v0 * 0.7f) + v1);
    return f32();
}
fn loom_place_body() -> mat4x4<f32> {
    var v0: f32;
    var v1: vec2<f32>;
    v0 = lf0(loom_instance.index, u.time);
    v1 = ((u.size * 0.5f) + ((vec2<f32>(cos(v0), sin(v0)) * u.size.y) * 0.4f));
    return mat4x4<f32>(vec4<f32>(v1, (6.0f + u.args[0].x), v0), vec4<f32>(1.0f, 0.5f, 0.0f, 1.0f), vec4<f32>(0.0f), vec4<f32>(fract(v0), 0.0f, 0.0f, 0.0f));
    return mat4x4<f32>();
}

struct LoomPlaced {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) cellUV: vec2<f32>,
    @location(2) @interpolate(flat) misc: vec4<f32>,
    @location(3) @interpolate(flat) args: vec4<f32>,
    @location(4) @interpolate(flat) cellRect: vec4<f32>,
    @location(5) @interpolate(flat) cellBox: vec4<f32>,
}

@vertex fn loom_place(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> LoomPlaced {
    loom_instance = LoomInstance(vec2<f32>(0.0), vec2<f32>(0.0), 1.0, 0.0, f32(iid), vec4<f32>(0.0), vec4<f32>(0.0, 0.0, 1.0, 1.0), vec4<f32>(0.0));
    let p = loom_place_body();
    let corner = vec2<f32>(f32(vid & 1u), f32(vid >> 1u));
    let side = select(0.0, p[0].z, p[3].x > 0.0 && p[0].z > 0.0);
    let local = (corner - vec2<f32>(0.5)) * side;
    let c = cos(p[0].w);
    let s = sin(p[0].w);
    let q = p[0].xy + vec2<f32>(local.x * c - local.y * s, local.x * s + local.y * c);
    let pixels = u.origin + q * u.scale;
    let clip = pixels / max(u.targetSize, vec2<f32>(1.0)) * vec2<f32>(2.0, -2.0) + vec2<f32>(-1.0, 1.0);
    return LoomPlaced(vec4<f32>(clip, 0.0, 1.0), corner, corner, vec4<f32>(clamp(p[3].x, 0.0, 1.0), p[3].y, f32(iid), 0.0), p[1], vec4<f32>(0.0, 0.0, 1.0, 1.0), p[2]);
}
