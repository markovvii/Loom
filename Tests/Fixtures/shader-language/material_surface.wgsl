diagnostic(off, derivative_uniformity);

struct LoomSceneUniforms {
    camera: vec4<f32>,
    light: vec4<f32>,
    viewport: vec2<f32>,
    time: f32,
    scale: f32,
    args: array<vec4<f32>, 8>,
}

struct LoomSurface {
    world: vec3<f32>,
    normal: vec3<f32>,
    color: vec4<f32>,
    view: vec3<f32>,
    screen: vec2<f32>,
    local: vec3<f32>,
    localNormal: vec3<f32>,
    localView: vec3<f32>,
    model: mat3x3<f32>,
}

@group(0) @binding(0) var<uniform> u: LoomSceneUniforms;
@group(0) @binding(2) var loom_first: texture_2d<f32>;
@group(0) @binding(3) var loom_second: texture_2d<f32>;
@group(0) @binding(5) var loom_sampler0: sampler;
@group(0) @binding(6) var loom_sampler1: sampler;

var<private> loom_surface: LoomSurface;
@fragment fn loom_fragment(@builtin(position) loom_frag: vec4<f32>, @location(0) world: vec3<f32>, @location(1) normal: vec3<f32>, @location(2) color: vec4<f32>, @location(3) local: vec3<f32>, @location(4) localNormal: vec3<f32>, @location(5) @interpolate(flat) localCamera: vec3<f32>, @location(6) @interpolate(flat) modelX: vec3<f32>, @location(7) @interpolate(flat) modelY: vec3<f32>, @location(8) @interpolate(flat) modelZ: vec3<f32>) -> @location(0) vec4<f32> {
    loom_surface = LoomSurface(world, normalize(normal), color, normalize(u.camera.xyz - world), loom_frag.xy / max(u.viewport, vec2<f32>(1.0)), local, normalize(localNormal), normalize(localCamera - local), mat3x3<f32>(modelX, modelY, modelZ));
    var v0: vec3<f32>;
    var v1: f32;
    var v2: vec4<f32>;
    var v3: vec3<f32>;
    v0 = (loom_surface.model * normalize(loom_surface.localNormal));
    v1 = (saturate(dot(loom_surface.normal, loom_surface.view)) + saturate(dot(loom_surface.localNormal, loom_surface.localView)));
    v2 = textureSample(loom_first, loom_sampler0, loom_surface.screen);
    v3 = ((((loom_surface.color.xyz * 0.5f) + (loom_surface.local * 0.25f)) + (loom_surface.world * 0.25f)) + (v0 * 0.1f));
    return mix(v2, vec4<f32>((((v3 * v1) + (u.camera.xyz * 0.0f)) + ((u.light.xyz * u.light.w) * 0.0f)), 1.0f), vec4<f32>(select(0.5f, u.args[0].x, (u.args[0].x != 0.0f))));
    return vec4<f32>();
}
