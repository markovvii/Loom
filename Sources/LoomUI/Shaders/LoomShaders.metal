#include "LoomShaderHeader.metal"

struct LoomVertexOut {
    float4 position [[position]];
};

vertex LoomVertexOut loom_shader_vertex(uint vid [[vertex_id]]) {
    float2 corners[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
    LoomVertexOut out;
    out.position = float4(corners[vid], 0, 1);
    return out;
}

LOOM_COLOR_EFFECT(loom_identity) {
    return color;
}

LOOM_COLOR_EFFECT(loom_grayscale) {
    half amount = half(clamp(u.args[0].x, 0.0, 1.0));
    half g = dot(color.rgb, half3(0.2126h, 0.7152h, 0.0722h));
    return half4(mix(color.rgb, half3(g), amount), color.a);
}

LOOM_COLOR_EFFECT(loom_tint) {
    half4 tint = loom_color(u.args[0]);
    half amount = half(clamp(loom_arg(u, 1, 1.0), 0.0, 1.0));
    return half4(mix(color.rgb, tint.rgb * color.a, amount), color.a);
}

LOOM_COLOR_EFFECT(loom_shimmer) {
    float period = loom_arg(u, 2, 1.6);
    float width = loom_arg(u, 1, 0.35);
    half4 highlight = u.args[0].w > 0 ? loom_color(u.args[0]) : half4(1);
    float slant = 0.3;
    float x = (position.x + position.y * slant) / max(1.0, u.size.x + u.size.y * slant);
    float t = fract(u.time / period) * (1.0 + 2.0 * width) - width;
    float k = 1.0 - smoothstep(0.0, width, abs(x - t));
    half3 rgb = min(color.rgb + highlight.rgb * half(k * 0.6) * color.a, half3(color.a));
    return half4(rgb, color.a);
}

LOOM_DISTORTION_EFFECT(loom_wave) {
    float amplitude = loom_arg(u, 0, 4.0);
    float wavelength = loom_arg(u, 1, 40.0);
    float speed = loom_arg(u, 2, 2.0);
    return position + float2(0, sin(position.x / wavelength * 6.2831853 + u.time * speed) * amplitude);
}

LOOM_LAYER_EFFECT(loom_ripple) {
    float2 origin = u.args[0].z > 0 ? u.args[0].xy : u.size * 0.5;
    float amplitude = loom_arg(u, 1, 12.0);
    float frequency = loom_arg(u, 2, 15.0);
    float decay = loom_arg(u, 3, 8.0);
    float speed = loom_arg(u, 4, 1200.0);
    float period = loom_arg(u, 5, 1.2);
    float elapsed = fmod(u.time, period);
    float distance = length(position - origin);
    float delay = distance / speed;
    float t = max(0.0, elapsed - delay);
    float rippleAmount = amplitude * sin(frequency * t) * exp(-decay * t);
    float2 n = distance > 0 ? normalize(position - origin) : float2(0);
    float2 newPosition = position + rippleAmount * n;
    half4 color = layer.sample(newPosition);
    color.rgb += 0.3h * half(rippleAmount / amplitude) * color.a;
    return half4(clamp(color.rgb, half3(0), half3(color.a)), color.a);
}

LOOM_LAYER_EFFECT(loom_pixellate) {
    float cell = loom_arg(u, 0, 6.0);
    float2 p = (floor(position / cell) + 0.5) * cell;
    return layer.sample(p);
}

LOOM_LAYER_EFFECT(loom_mosaic) {
    float2 grid = max(floor(u.args[0].xy), float2(1));
    float step = loom_arg(u, 1, 0.08);
    float coarse = u.args[2].x > 0 ? u.args[2].x : 2.0;
    float fine = u.args[2].y > 0 ? u.args[2].y : 4.0;
    float2 cell = u.size / grid;
    float2 index = clamp(floor(position / cell), float2(0), grid - 1);
    float start = float(inputs.sample0((index + 0.5) / grid).r);
    float k = (u.time - start) / step;
    if (k < 0) return half4(0);
    if (k >= 2) return layer.sample(position);
    float2 block = cell / (k < 1 ? coarse : fine);
    float2 shift = u.args[3].xy * block;
    return layer.sample((floor((position - shift) / block) + 0.5) * block + shift);
}

struct LoomScatterOut {
    float4 position [[position]];
    float2 source;
    float alpha;
    float glow;
};

static float loom_scatter_hash(uint n) {
    n = (n << 13U) ^ n;
    n = n * (n * n * 15731U + 789221U) + 1376312589U;
    return float(n & 0x7fffffffU) / float(0x7fffffff);
}

static float loom_scatter_noise(float x, uint salt) {
    float cell = floor(x);
    float f = x - cell;
    uint i = uint(int(cell) + 4096);
    float a = loom_scatter_hash(i * 7U + salt);
    float b = loom_scatter_hash((i + 1U) * 7U + salt);
    return mix(a, b, f * f * (3.0 - 2.0 * f));
}

static bool loom_scatter_empty(texture2d<half> content, float2 origin, float block, float scale) {
    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_zero);
    half alpha = 0;
    for (int i = 0; i < 5; i++) {
        float2 at = i == 0 ? float2(0.5) : float2(i & 1 ? 0.25 : 0.75, i < 3 ? 0.25 : 0.75);
        alpha = max(alpha, content.sample(s, (origin + at * block) * scale).a);
    }
    return alpha <= 0;
}

vertex LoomScatterOut loom_scatter_vertex(uint vid [[vertex_id]], constant LoomUniforms &u [[buffer(0)]], constant float4 &grid [[buffer(1)]], texture2d<half> content [[texture(0)]]) {
    LoomScatterOut out;
    out.position = float4(-2, -2, 0, 1);
    out.source = float2(0);
    out.alpha = 0;
    out.glow = 0;
    uint columns = uint(grid.x), rows = uint(grid.y), index = vid / 6;
    float block = grid.z;
    if (columns == 0 || rows == 0 || block <= 0 || index >= columns * rows) return out;
    uint corners[6] = { 0, 1, 2, 1, 2, 3 };
    uint c = corners[vid % 6];
    float2 corner = float2(float(c & 1), float(c >> 1));
    float2 cell = float2(float(index % columns), float(index / columns));
    float2 origin = cell * block;
    if (loom_scatter_empty(content, origin, block, u.contentScale)) return out;
    float2 n = (cell + 0.5) / grid.xy;
    uint salt = u.args[0].y != 0 ? uint(max(u.args[0].y, 0.0)) : (columns * 257U + rows * 131U) % 60000U;
    uint key = index * 8U + salt;
    float r0 = loom_scatter_hash(key), r1 = loom_scatter_hash(key + 1U), r2 = loom_scatter_hash(key + 2U);
    float r3 = loom_scatter_hash(key + 3U), r4 = loom_scatter_hash(key + 4U), r5 = loom_scatter_hash(key + 5U);
    bool speck = loom_scatter_hash(key + 6U) >= 1.0 - u.args[7].x;

    float sweep = max(u.args[1].x, 0.0), ragged = max(u.args[1].y, 0.0), jitter = max(u.args[1].z, 0.0), swayAmount = u.args[1].w;
    float kick = u.args[3].x, kickFloor = clamp(u.args[3].y, 0.0, 1.0);
    float spread = clamp(u.args[4].z, 0.0, 2.0), drag = max(u.args[4].w, 0.0);
    float lifeLow = u.args[5].x > 0 ? u.args[5].x : 0.5, lifeHigh = max(u.args[5].y, lifeLow);
    float fadeFrom = clamp(u.args[5].z, 0.0, 0.99), ramp = max(u.args[5].w, 0.0);
    float scaleFrom = u.args[6].x > 0 ? u.args[6].x : 1.0, scaleTo = u.args[6].y > 0 ? u.args[6].y : 1.0;
    float glowAmount = u.args[6].z, glowUntil = u.args[6].w > 0 ? u.args[6].w : 1.0;

    float front, wave;
    float2 wind, bias;
    if (u.args[2].z > 0) {
        float2 center = u.args[2].xy;
        float2 rel = (cell + 0.5) * block - center;
        float far = max(max(length(center), length(center - float2(u.size.x, 0))), max(length(center - float2(0, u.size.y)), length(center - u.size)));
        float distance = length(rel);
        float2 outward = distance > 0.001 ? rel / distance : float2(0, 1);
        float turn = atan2(rel.y, rel.x) / 6.2831853 + 0.5;
        front = distance / max(far, 1.0);
        wave = loom_scatter_noise(turn * 11.0, salt + 41U) * 0.6 + loom_scatter_noise(turn * 37.0 + front * 4.0, salt + 53U) * 0.4 - 0.5;
        wind = outward * u.args[4].x;
        bias = outward * u.args[3].z;
    } else {
        float2 direction = length(u.args[2].xy) > 0 ? normalize(u.args[2].xy) : float2(1, 0);
        front = (dot(n - 0.5, direction) / (0.5 * (abs(direction.x) + abs(direction.y))) + 1.0) * 0.5;
        float across = 1.0 - front, along = n.x * abs(direction.y) + n.y * abs(direction.x);
        wave = loom_scatter_noise((along + across * 0.35) * 5.0, salt + 11U) * 0.65 + loom_scatter_noise(along * 19.0 - across * 3.0, salt + 29U) * 0.35 - 0.5;
        wind = u.args[4].xy;
        bias = u.args[3].zw;
    }
    float moment = clamp((0.64 * front + ragged * (wave + 0.5) + jitter * r0) / (0.64 + ragged + jitter), 0.0, 1.0);
    float age = u.time - sweep * moment;
    float own = age <= 0 ? 0 : (ramp > 0 && age < ramp ? age * age / (2.0 * ramp) : age - ramp * 0.5);

    float2 center = origin + 0.5 * block;
    float scale = 1, alpha = 1, glow = 0;
    if (own > 0 && speck) {
        float progress = own / (max(u.args[7].y, 0.001) * (0.7 + 0.6 * r1));
        if (progress >= 1) return out;
        if (length(wind) > 0) center += normalize(wind) * (4.0 * progress * progress);
        scale = 1 - progress * progress;
        alpha = 1 - progress;
        glow = (1 - progress) * glowAmount * 0.55;
    } else if (own > 0) {
        float progress = own / mix(lifeLow, lifeHigh, r1);
        if (progress >= 1) return out;
        float angle = r2 * 6.2831853;
        float2 push = float2(cos(angle), sin(angle)) * kick * (kickFloor + (1 - kickFloor) * r3) + bias * kick;
        float2 pull = wind * (1 - spread * 0.5 + spread * r4);
        float2 drift;
        if (drag > 0.0001) {
            float2 terminal = pull / drag;
            drift = terminal * own + (push - terminal) * ((1 - exp(-drag * own)) / drag);
        } else {
            drift = push * own + 0.5 * pull * own * own;
        }
        drift += float2(sin(own * 5.3 + r5 * 6.2831853), cos(own * 4.1 + r1 * 6.2831853)) * (swayAmount * progress * progress);
        center += drift;
        scale = mix(scaleFrom, scaleTo, smoothstep(0.0, 1.0, progress));
        alpha = 1 - smoothstep(fadeFrom, 1.0, progress);
        glow = (1 - smoothstep(0.0, glowUntil, progress)) * glowAmount;
    }
    float2 p = center + (corner - 0.5) * block * scale;
    out.position = float4(p.x / u.size.x * 2.0 - 1.0, 1.0 - p.y / u.size.y * 2.0, 0, 1);
    out.source = origin + corner * block;
    out.alpha = alpha;
    out.glow = glow;
    return out;
}

fragment half4 loom_scatter(LoomScatterOut in [[stage_in]], constant LoomUniforms &u [[buffer(0)]], texture2d<half> loom_texture [[texture(0)]]) {
    LoomContent layer = { loom_texture, u.contentScale };
    half4 color = layer.sample(in.source);
    color.rgb = min(color.rgb + half3(half(in.glow)) * color.a, half3(color.a));
    return color * half(in.alpha);
}

constant float2 loom_mesh_base[8] = {
    float2(0.80, 0.10), float2(0.60, 0.20), float2(0.35, 0.25), float2(0.25, 0.60),
    float2(0.20, 0.90), float2(0.40, 0.80), float2(0.65, 0.75), float2(0.75, 0.40)
};

static float3 loom_rgb2hsv(float3 c) {
    float4 K = float4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
    float4 p = mix(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = mix(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    float e = 1.0e-10;
    return float3(abs(q.z + (q.w - q.y) / (6.0 * d + e)), d / (q.x + e), q.x);
}

static float3 loom_hsv2rgb(float3 c) {
    float4 K = float4(1.0, 2.0 / 3.0, 1.0 / 3.0, 3.0);
    float3 p = abs(fract(c.xxx + K.xyz) * 6.0 - K.www);
    return c.z * mix(K.xxx, clamp(p - K.xxx, 0.0, 1.0), c.y);
}

LOOM_FILL(loom_meshGradient) {
    float4 canvas = u.args[6].z > 0 && u.args[6].w > 0 ? u.args[6] : float4(0, 0, 1, 1);
    float2 uv = (position / max(u.size, float2(1)) - canvas.xy) / canvas.zw;
    uv.y = 1.0 - uv.y;
    float phase = fmod(fmod(u.time + u.args[4].x, 8.0) + 8.0, 8.0);
    float stepIndex = floor(phase);
    float f = phase - stepIndex;
    int base = int(stepIndex);
    float2 d = uv - 0.5;
    float swirl = 0.35 * length(d);
    float theta = swirl * swirl * 0.8 * 8.0;
    float sinTheta = sin(theta), cosTheta = cos(theta);
    float2 pixel = clamp(float2(0.5 + d.x * cosTheta - d.y * sinTheta, 0.5 + d.x * sinTheta + d.y * cosTheta), 0.0, 1.0);
    float sum = 0;
    float3 rgb = float3(0);
    for (int i = 0; i < 4; i++) {
        float2 point = mix(loom_mesh_base[(2 * i + base) % 8], loom_mesh_base[(2 * i + base + 1) % 8], f);
        float w = max(0.0, 0.92 - distance(pixel, point));
        w = w * w * w;
        sum += w;
        rgb += w * u.args[i].rgb;
    }
    rgb /= max(sum, 0.00001);
    float brightness = u.args[5].x > 0 ? u.args[5].x : 1.0;
    float saturation = u.args[5].y > 0 ? u.args[5].y : 1.0;
    if (brightness != 1.0 || saturation != 1.0) {
        float3 hsv = loom_rgb2hsv(rgb);
        hsv.z = clamp(hsv.z * brightness, 0.0, 1.0);
        hsv.y = clamp(hsv.y * saturation, 0.0, 1.0);
        rgb = loom_hsv2rgb(hsv);
    }
    rgb = min(rgb + float3(u.args[5].z), float3(1.0));
    return half4(half3(rgb), 1.0h);
}

static float loom_blob_hash(float seed, float salt) {
    return fract(sin(seed * 12.9898 + salt * 78.233) * 43758.5453);
}

static float loom_blob_radius(int index, int count, float seed, float layer, float time, float radius, float amplitude) {
    int k = ((index % count) + count) % count;
    float curve = 0;
    for (int i = 0; i < 3; i++) {
        float amp = (0.1 + 0.2 * loom_blob_hash(seed, layer * 16.0 + float(i))) * 0.3;
        float len = (0.4 + 0.1 * loom_blob_hash(seed, layer * 16.0 + float(i) + 8.0)) * 0.3;
        float w = 2.0 / len;
        curve += amp * sin(w * float(k) + 0.3 * w * time);
    }
    return radius + amplitude * curve;
}

LOOM_FILL(loom_blob) {
    half4 color = u.args[0].w > 0 ? loom_color(u.args[0]) : half4(1);
    float seed = u.args[1].x;
    int count = clamp(int(u.args[1].y > 0 ? u.args[1].y : 12.0), 3, 32);
    float radius = u.args[1].z > 0 ? u.args[1].z : 0.45;
    float amplitude = u.args[1].w > 0 ? u.args[1].w : 0.05;
    int layers = clamp(int(u.args[2].x > 0 ? u.args[2].x : 2.0), 1, 4);
    float inset = u.args[2].y > 0 ? u.args[2].y : 0.1;
    float alpha = u.args[2].z > 0 ? u.args[2].z : 0.35;
    float2 size = max(u.size, float2(1));
    float covered = 0;
    for (int layer = 0; layer < layers; layer++) {
        float shrink = 1.0 - float(layer) * inset;
        float2 p = (position / size - 0.5) / shrink;
        p.y = -p.y;
        float angle = atan2(p.y, p.x);
        if (angle < 0) angle += 6.2831853;
        float x = angle / 6.2831853 * float(count);
        int i = int(floor(x));
        float t = x - float(i);
        float r0 = loom_blob_radius(i - 1, count, seed, float(layer), u.time, radius, amplitude);
        float r1 = loom_blob_radius(i, count, seed, float(layer), u.time, radius, amplitude);
        float r2 = loom_blob_radius(i + 1, count, seed, float(layer), u.time, radius, amplitude);
        float r3 = loom_blob_radius(i + 2, count, seed, float(layer), u.time, radius, amplitude);
        float t2 = t * t, t3 = t2 * t;
        float r = 0.5 * (2.0 * r1 + (r2 - r0) * t + (2.0 * r0 - 5.0 * r1 + 4.0 * r2 - r3) * t2 + (3.0 * r1 - r0 - 3.0 * r2 + r3) * t3);
        float edge = (r - length(p)) * shrink * min(size.x, size.y) * u.scale;
        float a = clamp(edge + 0.5, 0.0, 1.0) * alpha;
        covered = a + covered * (1.0 - a);
    }
    return color * half(covered);
}

LOOM_FILL(loom_aurora) {
    float2 uv = position / max(u.size, float2(1));
    float t = u.time * loom_arg(u, 3, 0.4);
    half4 a = u.args[0].w > 0 ? loom_color(u.args[0]) : half4(0.36h, 0.32h, 0.96h, 1.0h);
    half4 b = u.args[1].w > 0 ? loom_color(u.args[1]) : half4(0.85h, 0.30h, 0.75h, 1.0h);
    half4 c = u.args[2].w > 0 ? loom_color(u.args[2]) : half4(0.20h, 0.70h, 0.95h, 1.0h);
    float w1 = 0.5 + 0.5 * sin(uv.x * 3.1 + t * 1.3 + sin(uv.y * 2.3 + t));
    float w2 = 0.5 + 0.5 * sin(uv.y * 3.7 - t * 0.9 + sin(uv.x * 1.9 - t * 1.1));
    half4 m = mix(a, b, half(w1));
    return mix(m, c, half(w2 * 0.6));
}

LOOM_LAYER_EFFECT(loom_glow) {
    half4 glow = u.args[0].w > 0 ? loom_color(u.args[0]) : half4(1);
    float radius = clamp(loom_arg(u, 1, 6.0), 1.0, 24.0);
    float strength = clamp(loom_arg(u, 2, 0.8), 0.0, 2.0);
    half4 color = layer.sample(position);
    float a = 0;
    float total = 0;
    for (int ring = 1; ring <= 3; ring++) {
        float r = radius * float(ring) / 3.0;
        float w = 1.0 - float(ring - 1) * 0.3;
        for (int i = 0; i < 12; i++) {
            float angle = (float(i) + float(ring) * 0.5) * 0.5235988;
            a += float(layer.sample(position + float2(cos(angle), sin(angle)) * r).a) * w;
            total += w;
        }
    }
    half halo = half(min(1.0, a / total * strength * 1.5));
    return color + glow * (halo * (1.0h - color.a));
}

LOOM_COLOR_EFFECT(loom_noise) {
    float amount = clamp(loom_arg(u, 0, 0.08), 0.0, 1.0);
    float2 cell = floor(position * u.scale);
    float n = fract(sin(dot(cell + floor(u.time * 24.0), float2(12.9898, 78.233))) * 43758.5453) - 0.5;
    half3 rgb = clamp(color.rgb + half(n * amount) * color.a, half3(0), half3(color.a));
    return half4(rgb, color.a);
}

LOOM_FILL(loom_gradient) {
    half4 a = u.args[0].w > 0 ? loom_color(u.args[0]) : half4(0.36h, 0.32h, 0.96h, 1.0h);
    half4 b = u.args[1].w > 0 ? loom_color(u.args[1]) : half4(0.85h, 0.30h, 0.75h, 1.0h);
    float angle = loom_arg(u, 2, 90.0) * 0.0174533;
    float2 uv = position / max(u.size, float2(1)) - 0.5;
    float k = clamp(dot(uv, float2(sin(angle), -cos(angle))) + 0.5, 0.0, 1.0);
    return mix(a, b, half(k));
}

struct LoomBlurPass {
    float2 direction;
    float count;
    float edge;
    float2 taps[64];
    float4 within;
    float linearLight;
};

static float3 loom_blur_to_linear(float3 c) {
    return select(pow((c + 0.055f) / 1.055f, float3(2.4f)), c / 12.92f, c <= 0.04045f);
}

static float3 loom_blur_to_srgb(float3 c) {
    return select(1.055f * pow(c, float3(1.0f / 2.4f)) - 0.055f, c * 12.92f, c <= 0.0031308f);
}

static float4 loom_blur_fetch(texture2d<half> source, sampler s, float2 uv, constant LoomBlurPass &b, float2 lower, float2 upper) {
    float4 c = float4(source.sample(s, b.within.z > b.within.x ? clamp(uv, lower, upper) : uv));
    if (b.linearLight > 0.5f && c.a > 0.0f) {
        c.rgb = loom_blur_to_linear(saturate(c.rgb / c.a)) * c.a;
    }
    return c;
}

static float4 loom_blur_along(texture2d<half> source, sampler s, sampler texel, float2 uv, float2 step, constant LoomBlurPass &b) {
    float2 half_texel = 0.5f / float2(source.get_width(), source.get_height());
    float2 lower = min(b.within.xy + half_texel, b.within.zw - half_texel);
    float2 upper = max(b.within.zw - half_texel, lower);
    int n = min(int(b.count), 64);
    float4 sum;
    if (b.linearLight > 0.5f) {
        sum = loom_blur_fetch(source, texel, uv, b, lower, upper) * b.taps[0].y;
        for (int i = 1; i < n; i++) {
            float k = floor(b.taps[i].x);
            float f = b.taps[i].x - k;
            float2 near = step * k;
            float2 far = step * (k + 1.0f);
            sum += (loom_blur_fetch(source, texel, uv + near, b, lower, upper) + loom_blur_fetch(source, texel, uv - near, b, lower, upper)) * (b.taps[i].y * (1.0f - f));
            sum += (loom_blur_fetch(source, texel, uv + far, b, lower, upper) + loom_blur_fetch(source, texel, uv - far, b, lower, upper)) * (b.taps[i].y * f);
        }
        if (sum.a > 0.0f) {
            sum.rgb = loom_blur_to_srgb(saturate(sum.rgb / sum.a)) * sum.a;
        }
    } else {
        sum = loom_blur_fetch(source, s, uv, b, lower, upper) * b.taps[0].y;
        for (int i = 1; i < n; i++) {
            float2 o = step * b.taps[i].x;
            sum += (loom_blur_fetch(source, s, uv + o, b, lower, upper) + loom_blur_fetch(source, s, uv - o, b, lower, upper)) * b.taps[i].y;
        }
    }
    return sum;
}

fragment half4 loom_pass_blur(float4 frag [[position]], constant LoomUniforms &u [[buffer(0)]], constant LoomBlurPass &b [[buffer(1)]], texture2d<half> source [[texture(0)]]) {
    constexpr sampler clear(coord::normalized, filter::linear, address::clamp_to_zero);
    constexpr sampler extend(coord::normalized, filter::linear, address::clamp_to_edge);
    constexpr sampler clearTexel(coord::normalized, filter::nearest, address::clamp_to_zero);
    constexpr sampler extendTexel(coord::normalized, filter::nearest, address::clamp_to_edge);
    float2 step = b.direction / float2(source.get_width(), source.get_height());
    float2 uv = frag.xy / u.targetSize;
    return half4(b.edge > 0.5f ? loom_blur_along(source, extend, extendTexel, uv, step, b) : loom_blur_along(source, clear, clearTexel, uv, step, b));
}

fragment half4 loom_pass_copy(float4 frag [[position]], constant LoomUniforms &u [[buffer(0)]], texture2d<half> source [[texture(0)]]) {
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
    return source.sample(s, frag.xy / u.targetSize);
}

vertex LoomInstanceVertex loom_instance_vertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant LoomUniforms &u [[buffer(0)]], const device LoomInstanceData *instances [[buffer(1)]]) {
    LoomInstanceData d = instances[iid];
    float2 corner = float2(float(vid & 1), float(vid >> 1));
    float2 local = (corner - 0.5) * d.size * d.scale;
    float c = cos(d.rotation), s = sin(d.rotation);
    float2 p = d.center + float2(local.x * c - local.y * s, local.x * s + local.y * c);
    LoomInstanceVertex out;
    out.position = float4(p.x / u.size.x * 2.0 - 1.0, 1.0 - p.y / u.size.y * 2.0, 0, 1);
    out.uv = corner;
    out.cellUV = d.cellRect.xy + corner * d.cellRect.zw;
    out.opacity = d.opacity;
    out.cell = d.cell;
    out.index = float(iid);
    out.args = d.args;
    out.cellRect = d.cellRect;
    out.cellBox = d.cellBox;
    return out;
}

LOOM_INSTANCE(loom_atlas) {
    half4 texel = inputs.sample0(instance.cellUV);
    half4 tint = loom_color(u.args[0]);
    half4 color = u.args[0].w > 0 ? tint * texel.a : texel;
    return color * half(instance.opacity);
}

LOOM_INSTANCE(loom_quad) {
    half4 color = u.args[0].w > 0 ? loom_color(u.args[0]) : half4(1);
    return color * half(instance.opacity);
}

struct LoomGlassWaveCrest {
    float2 from[6];
    float2 to[6];
    float progress;
    float offset;
};

struct LoomGlassWaveCrests {
    LoomGlassWaveCrest crests[3];
    float width;
    float rest;
    float amplitude;
    float smoothness;
};

struct LoomGlassWaveSegment {
    float2 start;
    float2 control1;
    float2 control2;
    float2 end;
};

constant static int loom_glasswave_samples = 128;

static float2 loom_glasswave_knot(constant float2 *points, int index, constant LoomGlassWaveCrests &p) {
    float2 point = points[clamp(index, 0, 5)];
    return float2(point.x * p.width, p.rest + point.y * p.amplitude);
}

static LoomGlassWaveSegment loom_glasswave_segment(constant float2 *points, int index, constant LoomGlassWaveCrests &p) {
    float2 previous = loom_glasswave_knot(points, index - 1, p);
    float2 start = loom_glasswave_knot(points, index, p);
    float2 end = loom_glasswave_knot(points, index + 1, p);
    float2 after = loom_glasswave_knot(points, index + 2, p);
    float handle = p.smoothness * distance(start, end);
    LoomGlassWaveSegment s;
    s.start = start;
    s.control1 = start + normalize(end - previous) * handle;
    s.control2 = end - normalize(after - start) * handle;
    s.end = end;
    return s;
}

static float2 loom_glasswave_at(LoomGlassWaveSegment s, float t) {
    float u = 1.0 - t;
    return u * u * u * s.start + 3.0 * u * u * t * s.control1 + 3.0 * u * t * t * s.control2 + t * t * t * s.end;
}

kernel void loom_glasswave_crests(constant LoomGlassWaveCrests &p [[buffer(0)]], device float *heights [[buffer(1)]],
                                  uint thread_index [[thread_position_in_threadgroup]], uint thread_count [[threads_per_threadgroup]], uint crest [[threadgroup_position_in_grid]]) {
    if (crest >= 3) return;
    constant LoomGlassWaveCrest &c = p.crests[crest];
    for (uint i = thread_index; i < uint(loom_glasswave_samples); i += thread_count) {
        float x = p.width * float(i) / float(loom_glasswave_samples - 1);
        int index = 0;
        for (int k = 1; k < 5; k++) {
            if (x >= mix(c.from[k].x, c.to[k].x, c.progress) * p.width) index = k;
        }
        LoomGlassWaveSegment a = loom_glasswave_segment(c.from, index, p), b = loom_glasswave_segment(c.to, index, p), s;
        s.start = mix(a.start, b.start, c.progress);
        s.control1 = mix(a.control1, b.control1, c.progress);
        s.control2 = mix(a.control2, b.control2, c.progress);
        s.end = mix(a.end, b.end, c.progress);
        float lower = 0.0, upper = 1.0;
        for (int step = 0; step < 20; step++) {
            float middle = 0.5 * (lower + upper);
            if (loom_glasswave_at(s, middle).x < x) lower = middle; else upper = middle;
        }
        heights[crest * loom_glasswave_samples + i] = loom_glasswave_at(s, 0.5 * (lower + upper)).y + c.offset;
    }
}

struct LoomGlassWaveRing {
    float2 from[8];
    float2 to[8];
    float progress;
    float scale;
};

struct LoomGlassWaveRings {
    LoomGlassWaveRing rings[3];
    float size;
    float smoothness;
};

constant static int loom_glasswave_ring_samples = 256;

static LoomGlassWaveSegment loom_glasswave_arc(constant float2 *points, int index, float smoothness) {
    float2 previous = points[(index + 7) % 8], start = points[index], end = points[(index + 1) % 8], after = points[(index + 2) % 8];
    float handle = smoothness * distance(start, end);
    LoomGlassWaveSegment s;
    s.start = start;
    s.control1 = start + normalize(end - previous) * handle;
    s.control2 = end - normalize(after - start) * handle;
    s.end = end;
    return s;
}

static float loom_glasswave_turn(float angle, float origin) {
    float delta = angle - origin;
    return delta - 6.28318531 * floor((delta + 3.14159265) / 6.28318531);
}

kernel void loom_glasswave_radii(constant LoomGlassWaveRings &p [[buffer(0)]], device float *radii [[buffer(1)]],
                                 uint thread_index [[thread_position_in_threadgroup]], uint thread_count [[threads_per_threadgroup]], uint ring [[threadgroup_position_in_grid]]) {
    if (ring >= 3) return;
    constant LoomGlassWaveRing &c = p.rings[ring];
    LoomGlassWaveSegment arcs[8];
    float knots[8];
    float mean = 0.0;
    for (int i = 0; i < 8; i++) {
        LoomGlassWaveSegment a = loom_glasswave_arc(c.from, i, p.smoothness), b = loom_glasswave_arc(c.to, i, p.smoothness);
        arcs[i].start = mix(a.start, b.start, c.progress);
        arcs[i].control1 = mix(a.control1, b.control1, c.progress);
        arcs[i].control2 = mix(a.control2, b.control2, c.progress);
        arcs[i].end = mix(a.end, b.end, c.progress);
        knots[i] = atan2(arcs[i].start.y, arcs[i].start.x);
        mean += length(arcs[i].start) / 8.0;
    }
    for (uint k = thread_index; k < uint(loom_glasswave_ring_samples); k += thread_count) {
        float angle = 6.28318531 * float(k) / float(loom_glasswave_ring_samples), radius = mean;
        for (int i = 0; i < 8; i++) {
            float span = loom_glasswave_turn(knots[(i + 1) % 8], knots[i]), offset = loom_glasswave_turn(angle, knots[i]);
            if (span == 0.0 || offset * span < 0.0 || abs(offset) > abs(span)) continue;
            float lower = 0.0, upper = 1.0;
            for (int step = 0; step < 20; step++) {
                float middle = 0.5 * (lower + upper);
                float2 at = loom_glasswave_at(arcs[i], middle);
                if (loom_glasswave_turn(atan2(at.y, at.x), knots[i]) / span < offset / span) lower = middle; else upper = middle;
            }
            radius = length(loom_glasswave_at(arcs[i], 0.5 * (lower + upper)));
            break;
        }
        radii[ring * loom_glasswave_ring_samples + k] = radius * p.size * c.scale;
    }
}

struct LoomGlassWaveUniforms {
    float4 colors[2];
    float4 style[3];
    float4 rim[3];
    float2 size;
    float2 pixels;
    float gradient;
    float spacing;
    float shadowStrength;
    float shadowBlur;
    float shadowDrop;
    float rimScale;
    float rimWidth;
    float band;
    float shift;
    float amount;
    float mode;
    float first;
    float2 origin;
    float disc;
    float reserved;
};

struct LoomGlassWaveEdge {
    float distance;
    float2 normal;
};

static LoomGlassWaveEdge loom_glasswave_ring(constant float *radii, int ring, float2 offset) {
    constant float *r = radii + ring * loom_glasswave_ring_samples;
    float reach = max(length(offset), 0.001), angle = atan2(offset.y, offset.x);
    if (angle < 0.0) angle += 6.28318531;
    float step = 6.28318531 / float(loom_glasswave_ring_samples), position = angle / step;
    int index = min(int(position), loom_glasswave_ring_samples - 1);
    float r0 = r[index], r1 = r[(index + 1) % loom_glasswave_ring_samples];
    float slope = (r1 - r0) / step / reach;
    float n = rsqrt(1.0 + slope * slope);
    float2 radial = offset / reach;
    LoomGlassWaveEdge e;
    e.distance = (mix(r0, r1, position - float(index)) - reach) * n;
    e.normal = (slope * float2(-radial.y, radial.x) - radial) * n;
    return e;
}

static LoomGlassWaveEdge loom_glasswave_edge(constant float *heights, int crest, float2 point, constant LoomGlassWaveUniforms &u) {
    if (u.disc > 0.0) return loom_glasswave_ring(heights, crest, point - u.size * 0.5);
    float spacing = u.spacing;
    constant float *h = heights + crest * loom_glasswave_samples;
    float position = clamp(point.x / spacing, 0.0, float(loom_glasswave_samples - 1));
    int index = min(int(position), loom_glasswave_samples - 2);
    float y0 = h[index], y1 = h[index + 1];
    float slope = (y1 - y0) / spacing;
    float n = rsqrt(1.0 + slope * slope);
    LoomGlassWaveEdge e;
    e.distance = (mix(y0, y1, position - float(index)) - point.y) * n;
    e.normal = float2(slope, -1.0) * n;
    return e;
}

static float loom_glasswave_coverage(float distance, float scale) { return saturate(distance * scale + 0.5); }

static float loom_glasswave_blurred(float distance, float sigma) {
    const float a = 0.147;
    float x = distance / (sigma * 1.41421356), x2 = x * x;
    float t = 1.0 - exp(-x2 * (1.2732395 + a * x2) / (1.0 + a * x2));
    return 0.5 * (1.0 + sign(x) * sqrt(max(t, 0.0)));
}

struct LoomGlassWaveMix {
    float3 multiplier;
    float3 addend;
};

static void loom_glasswave_over(thread LoomGlassWaveMix &m, float3 color, float alpha) {
    m.multiplier *= 1.0 - alpha;
    m.addend = m.addend * (1.0 - alpha) + color;
}

static LoomGlassWaveMix loom_glasswave_mix(float2 position, constant LoomGlassWaveUniforms &u, constant float *heights) {
    float2 point = (position - u.origin) * u.size / u.pixels;
    float scale = u.pixels.y / u.size.y;
    int first = int(u.first);
    float3 gradient = mix(u.colors[0].rgb, u.colors[1].rgb, saturate(point.x / u.gradient));
    LoomGlassWaveMix m;
    m.multiplier = float3(1.0);
    m.addend = float3(0.0);
    LoomGlassWaveEdge edges[3];
    float coverage[3] = { 0.0, 0.0, 0.0 };
    for (int i = 0; i < 3; i++) {
        edges[i] = loom_glasswave_edge(heights, i, point, u);
        coverage[i] = i < first ? 0.0 : loom_glasswave_coverage(edges[i].distance, scale);
    }
    if (u.mode == 2.0) {
        loom_glasswave_over(m, gradient * coverage[2], coverage[2]);
        return m;
    }
    LoomGlassWaveEdge top = edges[0];
    if (first == 1) top = edges[1];
    if (first == 2) top = edges[2];
    float drop = top.distance - u.shadowDrop * top.normal.y;
    loom_glasswave_over(m, float3(0.0), u.shadowStrength * loom_glasswave_blurred(drop, u.shadowBlur));
    if (u.mode == 0.0) {
        float clear = 1.0;
        for (int i = 0; i < 3; i++) clear *= 1.0 - u.rim[i].z * coverage[i];
        loom_glasswave_over(m, gradient * (1.0 - clear), 1.0 - clear);
        return m;
    }
    for (int i = 0; i < 3; i++) {
        float fill = u.style[i].x * u.style[i].y, matte = u.style[i].w * u.style[i].x;
        loom_glasswave_over(m, (gradient * fill * (1.0 - matte) + matte) * coverage[i], (fill + matte - fill * matte) * coverage[i]);
    }
    for (int i = 0; i < 3; i++) {
        float3 factor = 1.0 - u.style[i].z * coverage[i] * (1.0 - gradient);
        m.multiplier *= factor;
        m.addend *= factor;
    }
    for (int i = 0; i < 3; i++) {
        float line = i < first ? 0.0 : saturate((0.5 * u.rimWidth - abs(edges[i].distance)) * scale + 0.5);
        float alpha = u.rim[i].x * u.rimScale * line;
        loom_glasswave_over(m, float3(alpha), alpha);
    }
    return m;
}

fragment half4 loom_glasswave_content(LoomVertexOut in [[stage_in]], constant LoomGlassWaveUniforms &u [[buffer(0)]], constant float *heights [[buffer(1)]]) {
    LoomGlassWaveMix m = loom_glasswave_mix(in.position.xy, u, heights);
    float light = saturate(max(m.addend.r, max(m.addend.g, m.addend.b)));
    return half4(half3(m.addend), half(u.mode == 1.0 ? light : 1.0 - m.multiplier.r));
}

fragment half4 loom_glasswave_multiply(LoomVertexOut in [[stage_in]], constant LoomGlassWaveUniforms &u [[buffer(0)]], constant float *heights [[buffer(1)]]) {
    float3 k = loom_glasswave_mix(in.position.xy, u, heights).multiplier;
    float least = min(k.r, min(k.g, k.b));
    return half4(half3(k - least), half(1.0 - least));
}

fragment half4 loom_glasswave_mask(LoomVertexOut in [[stage_in]], constant LoomGlassWaveUniforms &u [[buffer(0)]], constant float *heights [[buffer(1)]]) {
    float2 point = (in.position.xy - u.origin) * u.size / u.pixels;
    float coverage = 0.0;
    for (int i = 0; i < 3; i++) {
        if (i < int(u.first)) continue;
        coverage = max(coverage, loom_glasswave_coverage(loom_glasswave_edge(heights, i, point, u).distance, u.pixels.y / u.size.y));
    }
    return half4(half(coverage));
}

fragment half4 loom_glasswave_displacement(LoomVertexOut in [[stage_in]], constant LoomGlassWaveUniforms &u [[buffer(0)]], constant float *heights [[buffer(1)]]) {
    float2 point = (in.position.xy - u.origin) * u.size / u.pixels;
    float2 shift = float2(0.0);
    for (int i = 0; i < 3; i++) {
        if (i < int(u.first) || u.rim[i].y == 0.0) continue;
        LoomGlassWaveEdge e = loom_glasswave_edge(heights, i, point, u);
        float falloff = 1.0 - saturate(max(e.distance, 0.0) / u.band);
        shift += e.normal * (u.shift * falloff * falloff * loom_glasswave_coverage(e.distance, u.pixels.y / u.size.y));
    }
    float2 encoded = saturate(0.5 - 0.5 * shift / u.amount);
    return half4(half(encoded.x), half(encoded.y), 1.0h, 1.0h);
}
