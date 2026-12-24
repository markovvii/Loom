#ifndef LOOM_SHADER_HEADER
#define LOOM_SHADER_HEADER

#include <metal_stdlib>
using namespace metal;

struct LoomUniforms {
    float2 size;
    float time;
    float scale;
    float4 args[8];
    float contentScale;
    float sourceScale;
    float2 targetSize;
};

struct LoomContent {
    texture2d<half> texture;
    float scale;

    half4 sample(float2 position) const {
        constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_zero);
        return texture.sample(s, position * scale);
    }
};

struct LoomShaderInputs {
    texture2d<half> first;
    texture2d<half> second;
    sampler firstSampler;
    sampler secondSampler;

    texture2d<half> sourceTexture;
    float sourceScale;

    half4 sample0(float2 uv) const { return first.sample(firstSampler, uv); }
    half4 sample1(float2 uv) const { return second.sample(secondSampler, uv); }
    half4 sample0(float2 uv, float lod) const { return first.sample(firstSampler, uv, level(lod)); }
    half4 sample1(float2 uv, float lod) const { return second.sample(secondSampler, uv, level(lod)); }
    half4 source(float2 position) const {
        constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_zero);
        return sourceTexture.sample(s, position * sourceScale);
    }
};

struct LoomInstanceData {
    float2 center;
    float2 size;
    float scale;
    float rotation;
    float opacity;
    float cell;
    float4 cellRect;
    float4 args;
    float4 cellBox;
};

struct LoomInstanceVertex {
    float4 position [[position]];
    float2 uv;
    float2 cellUV;
    float opacity [[flat]];
    float cell [[flat]];
    float index [[flat]];
    float4 args [[flat]];
    float4 cellRect [[flat]];
    float4 cellBox [[flat]];
};

struct LoomInstance {
    float2 uv;
    float2 cellUV;
    float opacity;
    float cell;
    float index;
    float4 args;
    float4 cellRect;
    float4 cellBox;
};

struct LoomSceneVertex {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float4 color;
    float4 lightPos;
    uint params [[flat]];
    float3 local;
    float3 localNormal;
    float3 localCamera [[flat]];
    float3 modelX [[flat]];
    float3 modelY [[flat]];
    float3 modelZ [[flat]];
};

struct LoomSceneUniforms {
    float4 camera;
    float4 light;
    float2 viewport;
    float time;
    float scale;
    float4 args[8];
};

struct LoomSurface {
    float3 world;
    float3 normal;
    float4 color;
    float3 view;
    float2 screen;
    float3 local;
    float3 localNormal;
    float3 localView;
    float3x3 model;
};

#define LOOM_INPUTS LoomShaderInputs{loom_first, loom_second, loom_sampler0, loom_sampler1, loom_source, u.sourceScale}

static inline __attribute__((unused)) half4 loom_color(float4 c) {
    return half4(half3(c.rgb * c.a), half(c.a));
}

static inline __attribute__((unused)) float loom_arg(constant LoomUniforms &u, int i, float fallback) {
    return u.args[i].x != 0 ? u.args[i].x : fallback;
}

static inline __attribute__((unused)) float loom_arg(constant LoomSceneUniforms &u, int i, float fallback) {
    return u.args[i].x != 0 ? u.args[i].x : fallback;
}

#define LOOM_FRAGMENT(NAME) \
fragment half4 NAME(float4 loom_frag [[position]], constant LoomUniforms &u [[buffer(0)]], texture2d<half> loom_texture [[texture(0)]], texture2d<half> loom_first [[texture(1)]], texture2d<half> loom_second [[texture(2)]], texture2d<half> loom_source [[texture(3)]], sampler loom_sampler0 [[sampler(0)]], sampler loom_sampler1 [[sampler(1)]])

#define LOOM_COLOR_EFFECT(NAME) \
static half4 NAME##_body(float2 position, half4 color, constant LoomUniforms &u, LoomShaderInputs inputs); \
LOOM_FRAGMENT(NAME) { \
    LoomContent c = { loom_texture, u.contentScale }; \
    float2 p = loom_frag.xy / u.scale; \
    return NAME##_body(p, c.sample(p), u, LOOM_INPUTS); \
} \
static half4 NAME##_body(float2 position, half4 color, constant LoomUniforms &u, LoomShaderInputs inputs)

#define LOOM_DISTORTION_EFFECT(NAME) \
static float2 NAME##_body(float2 position, constant LoomUniforms &u, LoomShaderInputs inputs); \
LOOM_FRAGMENT(NAME) { \
    LoomContent c = { loom_texture, u.contentScale }; \
    return c.sample(NAME##_body(loom_frag.xy / u.scale, u, LOOM_INPUTS)); \
} \
static float2 NAME##_body(float2 position, constant LoomUniforms &u, LoomShaderInputs inputs)

#define LOOM_LAYER_EFFECT(NAME) \
static half4 NAME##_body(float2 position, LoomContent layer, constant LoomUniforms &u, LoomShaderInputs inputs); \
LOOM_FRAGMENT(NAME) { \
    LoomContent c = { loom_texture, u.contentScale }; \
    return NAME##_body(loom_frag.xy / u.scale, c, u, LOOM_INPUTS); \
} \
static half4 NAME##_body(float2 position, LoomContent layer, constant LoomUniforms &u, LoomShaderInputs inputs)

#define LOOM_FILL(NAME) \
static half4 NAME##_body(float2 position, constant LoomUniforms &u, LoomShaderInputs inputs); \
LOOM_FRAGMENT(NAME) { \
    return NAME##_body(loom_frag.xy / u.scale, u, LOOM_INPUTS); \
} \
static half4 NAME##_body(float2 position, constant LoomUniforms &u, LoomShaderInputs inputs)


#define LOOM_INSTANCE(NAME) \
static half4 NAME##_body(float2 position, LoomInstance instance, constant LoomUniforms &u, LoomShaderInputs inputs); \
fragment half4 NAME(LoomInstanceVertex loom_in [[stage_in]], constant LoomUniforms &u [[buffer(0)]], texture2d<half> loom_first [[texture(1)]], texture2d<half> loom_second [[texture(2)]], texture2d<half> loom_source [[texture(3)]], sampler loom_sampler0 [[sampler(0)]], sampler loom_sampler1 [[sampler(1)]]) { \
    LoomInstance i = { loom_in.uv, loom_in.cellUV, loom_in.opacity, loom_in.cell, loom_in.index, loom_in.args, loom_in.cellRect, loom_in.cellBox }; \
    return NAME##_body(loom_in.position.xy / u.scale, i, u, LOOM_INPUTS); \
} \
static half4 NAME##_body(float2 position, LoomInstance instance, constant LoomUniforms &u, LoomShaderInputs inputs)

#define LOOM_PLACE(NAME) \
static float4x4 NAME##_body(constant LoomUniforms &u, LoomInstance instance); \
vertex LoomInstanceVertex NAME(uint vid [[vertex_id]], uint iid [[instance_id]], constant LoomUniforms &u [[buffer(0)]]) { \
    LoomInstance i = { float2(0), float2(0), 1.0, 0.0, float(iid), float4(0), float4(0, 0, 1, 1), float4(0) }; \
    float4x4 p = NAME##_body(u, i); \
    float2 corner = float2(float(vid & 1), float(vid >> 1)); \
    float side = p[3].x > 0 && p[0].z > 0 && all(isfinite(p[0])) ? p[0].z : 0.0; \
    float2 local = (corner - 0.5) * side; \
    float c = cos(p[0].w), s = sin(p[0].w); \
    float2 q = p[0].xy + float2(local.x * c - local.y * s, local.x * s + local.y * c); \
    LoomInstanceVertex out; \
    out.position = float4(q.x / u.size.x * 2.0 - 1.0, 1.0 - q.y / u.size.y * 2.0, 0, 1); \
    out.uv = corner; \
    out.cellUV = corner; \
    out.opacity = saturate(p[3].x); \
    out.cell = p[3].y; \
    out.index = float(iid); \
    out.args = p[1]; \
    out.cellRect = float4(0, 0, 1, 1); \
    out.cellBox = p[2]; \
    return out; \
} \
static float4x4 NAME##_body(constant LoomUniforms &u, LoomInstance instance)

#define LOOM_MATERIAL(NAME) \
static half4 NAME##_body(LoomSurface surface, constant LoomSceneUniforms &u, LoomShaderInputs inputs); \
fragment half4 NAME(LoomSceneVertex loom_in [[stage_in]], constant LoomSceneUniforms &u [[buffer(4)]], texture2d<half> loom_first [[texture(5)]], texture2d<half> loom_second [[texture(6)]], texture2d<half> loom_source [[texture(7)]], sampler loom_sampler0 [[sampler(4)]], sampler loom_sampler1 [[sampler(5)]]) { \
    LoomSurface s = { loom_in.world, normalize(loom_in.normal), loom_in.color, normalize(u.camera.xyz - loom_in.world), loom_in.position.xy / u.viewport, loom_in.local, normalize(loom_in.localNormal), normalize(loom_in.localCamera - loom_in.local), float3x3(loom_in.modelX, loom_in.modelY, loom_in.modelZ) }; \
    return NAME##_body(s, u, LoomShaderInputs{loom_first, loom_second, loom_sampler0, loom_sampler1, loom_source, 1.0}); \
} \
static half4 NAME##_body(LoomSurface surface, constant LoomSceneUniforms &u, LoomShaderInputs inputs)
#endif
