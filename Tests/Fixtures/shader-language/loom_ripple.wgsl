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
    var v3: f32;
    var v4: f32;
    var v5: f32;
    var v6: f32;
    var v7: f32;
    var v8: f32;
    var v9: f32;
    var v10: f32;
    var v11: f32;
    var v12: vec2<f32>;
    var v13: vec2<f32>;
    var v14: vec4<f32>;
    v0 = loom_position;
    v1 = select((u.size * 0.5f), u.args[0].xy, (u.args[0].z > 0.0f));
    v2 = select(12.0f, u.args[1].x, (u.args[1].x != 0.0f));
    v3 = select(15.0f, u.args[2].x, (u.args[2].x != 0.0f));
    v4 = select(8.0f, u.args[3].x, (u.args[3].x != 0.0f));
    v5 = select(1200.0f, u.args[4].x, (u.args[4].x != 0.0f));
    v6 = select(1.2f, u.args[5].x, (u.args[5].x != 0.0f));
    v7 = (u.time - v6 * trunc(u.time / v6));
    v8 = length((v0 - v1));
    v9 = (v8 / v5);
    v10 = max(0.0f, (v7 - v9));
    v11 = ((v2 * sin((v3 * v10))) * exp(((-v4) * v10)));
    v12 = select(vec2<f32>(0.0f), normalize((v0 - v1)), (v8 > 0.0f));
    v13 = (v0 + (v11 * v12));
    v14 = loom_pixel(loom_content, v13, u.contentScale);
    {
        let lt1 = (v14.xyz + ((0.3f * (v11 / v2)) * v14.w));
        v14.x = lt1.x;
        v14.y = lt1.y;
        v14.z = lt1.z;
    }
    return vec4<f32>(clamp(v14.xyz, vec3<f32>(0.0f), vec3<f32>(v14.w)), v14.w);
    return vec4<f32>();
}
