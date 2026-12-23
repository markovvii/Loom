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
    var v1: vec4<f32>;
    var v2: f32;
    var v3: f32;
    var v4: vec4<f32>;
    var v5: f32;
    var v6: f32;
    var v7: i32;
    var v8: f32;
    var v9: f32;
    var v10: i32;
    var v11: f32;
    var v12: f32;
    v0 = loom_position;
    v1 = select(vec4<f32>(1.0f), vec4<f32>((u.args[0].xyz * u.args[0].w), u.args[0].w), (u.args[0].w > 0.0f));
    v2 = clamp(select(6.0f, u.args[1].x, (u.args[1].x != 0.0f)), 1.0f, 24.0f);
    v3 = clamp(select(0.8f, u.args[2].x, (u.args[2].x != 0.0f)), 0.0f, 2.0f);
    v4 = loom_pixel(loom_content, v0, u.contentScale);
    v5 = 0.0f;
    v6 = 0.0f;
    for (var lk0: i32 = 0i; lk0 < 3i; lk0++) {
        v7 = i32(1i + lk0 * 1i);
        v8 = ((v2 * f32(v7)) / 3.0f);
        v9 = (1.0f - (f32((v7 - 1i)) * 0.3f));
        for (var lk1: i32 = 0i; lk1 < 12i; lk1++) {
            v10 = i32(0i + lk1 * 1i);
            v11 = ((f32(v10) + (f32(v7) * 0.5f)) * 0.5235988f);
            v5 = (v5 + (loom_pixel(loom_content, (v0 + (vec2<f32>(cos(v11), sin(v11)) * v8)), u.contentScale).w * v9));
            v6 = (v6 + v9);
        }
    }
    v12 = min(1.0f, (((v5 / v6) * v3) * 1.5f));
    return (v4 + (v1 * (v12 * (1.0f - v4.w))));
    return vec4<f32>();
}
