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
var<private> lg0: array<vec2<f32>, 8> = array<vec2<f32>, 8>(vec2<f32>(0.8f, 0.1f), vec2<f32>(0.6f, 0.2f), vec2<f32>(0.35f, 0.25f), vec2<f32>(0.25f, 0.6f), vec2<f32>(0.2f, 0.9f), vec2<f32>(0.4f, 0.8f), vec2<f32>(0.65f, 0.75f), vec2<f32>(0.75f, 0.4f));
fn lf0(p0: vec3<f32>) -> vec3<f32> {
    var v0: vec3<f32> = p0;
    var v1: vec4<f32>;
    var v2: vec4<f32>;
    var v3: vec4<f32>;
    var v4: f32;
    var v5: f32;
    v1 = vec4<f32>(0.0f, -0.33333334f, 0.6666667f, -1.0f);
    v2 = mix(vec4<f32>(v0.zy, v1.wz), vec4<f32>(v0.yz, v1.xy), vec4<f32>(step(v0.z, v0.y)));
    v3 = mix(vec4<f32>(v2.xyw, v0.x), vec4<f32>(v0.x, v2.yzx), vec4<f32>(step(v2.x, v0.x)));
    v4 = (v3.x - min(v3.w, v3.y));
    v5 = 1e-10f;
    return vec3<f32>(abs((v3.z + ((v3.w - v3.y) / ((6.0f * v4) + v5)))), (v4 / (v3.x + v5)), v3.x);
    return vec3<f32>();
}
fn lf1(p0: vec3<f32>) -> vec3<f32> {
    var v0: vec3<f32> = p0;
    var v1: vec4<f32>;
    var v2: vec3<f32>;
    v1 = vec4<f32>(1.0f, 0.6666667f, 0.33333334f, 3.0f);
    v2 = abs(((fract((v0.xxx + v1.xyz)) * 6.0f) - v1.www));
    return (v0.z * mix(v1.xxx, clamp((v2 - v1.xxx), vec3<f32>(0.0f), vec3<f32>(1.0f)), vec3<f32>(v0.y)));
    return vec3<f32>();
}
@fragment fn loom_fragment(@builtin(position) loom_frag: vec4<f32>) -> @location(0) vec4<f32> {
    let loom_position = (loom_frag.xy - u.origin) / u.scale;
    var v0: vec2<f32>;
    var v1: vec4<f32>;
    var v2: vec2<f32>;
    var v3: f32;
    var v4: f32;
    var v5: f32;
    var v6: i32;
    var v7: vec2<f32>;
    var v8: f32;
    var v9: f32;
    var v10: f32;
    var v11: f32;
    var v12: vec2<f32>;
    var v13: f32;
    var v14: vec3<f32>;
    var v15: i32;
    var v16: vec2<f32>;
    var v17: f32;
    var v18: f32;
    var v19: f32;
    var v20: vec3<f32>;
    v0 = loom_position;
    v1 = select(vec4<f32>(0.0f, 0.0f, 1.0f, 1.0f), u.args[6], ((u.args[6].z > 0.0f) && (u.args[6].w > 0.0f)));
    v2 = (((v0 / max(u.size, vec2<f32>(1.0f))) - v1.xy) / v1.zw);
    v2.y = (1.0f - v2.y);
    v3 = ((((u.time + u.args[4].x) - 8.0f * trunc((u.time + u.args[4].x) / 8.0f)) + 8.0f) - 8.0f * trunc((((u.time + u.args[4].x) - 8.0f * trunc((u.time + u.args[4].x) / 8.0f)) + 8.0f) / 8.0f));
    v4 = floor(v3);
    v5 = (v3 - v4);
    v6 = i32(v4);
    v7 = (v2 - 0.5f);
    v8 = (0.35f * length(v7));
    v9 = (((v8 * v8) * 0.8f) * 8.0f);
    v10 = sin(v9);
    v11 = cos(v9);
    v12 = clamp(vec2<f32>(((0.5f + (v7.x * v11)) - (v7.y * v10)), ((0.5f + (v7.x * v10)) + (v7.y * v11))), vec2<f32>(0.0f), vec2<f32>(1.0f));
    v13 = 0.0f;
    v14 = vec3<f32>(0.0f);
    for (var lk0: i32 = 0i; lk0 < 4i; lk0++) {
        v15 = i32(0i + lk0 * 1i);
        v16 = mix(lg0[clamp(i32((((2i * v15) + v6) % 8i)), 0i, 7i)], lg0[clamp(i32(((((2i * v15) + v6) + 1i) % 8i)), 0i, 7i)], vec2<f32>(v5));
        v17 = max(0.0f, (0.92f - distance(v12, v16)));
        v17 = ((v17 * v17) * v17);
        v13 = (v13 + v17);
        v14 = (v14 + (v17 * u.args[clamp(i32(v15), 0i, 7i)].xyz));
    }
    v14 = (v14 / max(v13, 1e-05f));
    v18 = select(1.0f, u.args[5].x, (u.args[5].x > 0.0f));
    v19 = select(1.0f, u.args[5].y, (u.args[5].y > 0.0f));
    if (((v18 != 1.0f) || (v19 != 1.0f))) {
        v20 = lf0(v14);
        v20.z = clamp((v20.z * v18), 0.0f, 1.0f);
        v20.y = clamp((v20.y * v19), 0.0f, 1.0f);
        v14 = lf1(v20);
    }
    v14 = min((v14 + vec3<f32>(u.args[5].z)), vec3<f32>(1.0f));
    return vec4<f32>(v14, 1.0f);
    return vec4<f32>();
}
