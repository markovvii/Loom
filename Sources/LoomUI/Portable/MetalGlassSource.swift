import LoomCore

enum LoomMetalGlassSource {
    static let program = #"""
#define U_displacement_mat 0
#define U_inner_refraction_amount 4
#define U_inner_refraction_inv_height 5
#define U_outer_refraction_amount 6
#define U_outer_refraction_inv_height 7
#define U_refraction_threshold0 8
#define U_refraction_threshold1 9
#define U_blur_radius 10
#define U_edge_bleed_blur_radius 11
#define U_edge_bleed_amount 12
#define U_edge_bleed_inv_height 13
#define U_shadow_amount 14
#define U_shadow_inv_height 15
#define U_shadow_offset 16
#define U_shadow_blur_radius 18
#define U_shadow_inv_radius 19
#define U_face_cm0 20
#define U_bleed_cm0 32
#define U_shadow_cm0 44
#define U_shadow_contribution 56
#define U_shadow_face_opacity 57
#define U_blur_alpha0 58
#define U_blur_dist0 62
#define U_edge_bleed_dist0 66
#define U_edge_bleed_dist1 67
#define U_edge_bleed_opacity 68
#define U_face_opacity 69
#define U_bleed_darken 70
#define U_shadow_dist_offset 72
#define U_shadow_opacity 73
#define U_refraction_opacity 74
#define U_holding_tone_opacity 75
#define U_sdr_shadow_dist0 76
#define U_sdr_shadow_inv 77
#define U_ring_shadow_offset 78
#define U_ring_shadow_stroke_width 80
#define U_ring_shadow_radius 81
#define U_ring_shadow_opacity 82
#define U_ring_shadow_mask 83
#define U_key_fill_highlight_dir 84
#define U_key_fill_highlight_height 86
#define U_key_fill_highlight_spread 87
#define U_key_fill_highlight_amount 88
#define U_key_fill_highlight_effect_offset 89
#define U_key_fill_highlight_color_bias 90
#define U_blur_fill_blur_radius 91
#define U_blur_fill_lighten_opacity 92
#define U_blur_fill_darken_opacity 93
#define U_blur_fill_normal_opacity 94
#define U_aberration_amount 95
#define U_aberration_dir 96
#define U_inv_aberration_height 98
#define U_aberration_offset 99
#define U_sdr_white_value 100
#define U_clamp_limit 101
#define U_face_color_matrix_max_luma_complement 102
#define U_preserve_hue 103
#define U_blur_fill_enabled 104
#define U_stroke_mode 105
#define U_highlight_extension 106
#define U_wants_highlight_bias_correction 107
#define U_sdf_arg 108
#define U_sdf_tr 112
#define U_sdf_arg2 116
#define U_flag_c 120
#define U_flag_r 121
#define U_flag_e 122
#define U_edr_scale 123
#define U_shape_center 124
#define U_capture_origin 126
#define U_points_to_texels 128
#define U_device_scale 129
#define U_element_count 130
#define U_smoothness 131
#define U_canvas_size 132
#define U_origin_px 134
#define U_elements 136
#define U_element_stride 12
#define U_shape_xform 328

#include <metal_stdlib>
using namespace metal;

#define F(i) U[i]
#define F2(i) float2(U[i], U[(i)+1])
#define F4(i) float4(U[i], U[(i)+1], U[(i)+2], U[(i)+3])
#define H4(i) float4(half4(F4(i)))

constexpr sampler sLinear(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
constexpr sampler sLevel(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::nearest);
constexpr sampler sPixLinear(coord::pixel, address::clamp_to_edge, filter::linear);

struct VOut {
    float4 position [[position]];
    float2 pt;
};

vertex VOut canvas_vert(uint vid [[vertex_id]], constant float* U [[buffer(1)]]) {
    float2 c = float2((vid & 1) ? 1.0 : 0.0, (vid & 2) ? 1.0 : 0.0);
    VOut o;
    o.position = float4(c.x * 2.0 - 1.0, 1.0 - c.y * 2.0, 0.0, 1.0);
    o.pt = c * F2(U_canvas_size);
    return o;
}

static float2 lg_pt(float4 position, constant float* U) {
    return (position.xy + F2(U_origin_px)) / F(U_device_scale);
}

static float2 lg_sub_origin(float2 a, float2 b) {
#pragma METAL fp contract(off)
    return a - b;
}

struct QOut {
    float4 position [[position]];
    float2 uv;
};

vertex QOut quad_vert(uint vid [[vertex_id]]) {
    float2 c = float2((vid & 1) ? 1.0 : 0.0, (vid & 2) ? 1.0 : 0.0);
    QOut o;
    o.position = float4(c.x * 2.0 - 1.0, 1.0 - c.y * 2.0, 0.0, 1.0);
    o.uv = c;
    return o;
}

struct CaptureParams { float2 originPx; float2 texelPx; float2 sourceSize; float mode; float pad; };

fragment float4 capture_frag(QOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                             constant CaptureParams& P [[buffer(0)]]) {
    float2 texel = floor(in.position.xy);
    float2 p = P.originPx + (texel + 0.5) * P.texelPx;
    if (P.mode < 0.5) {
        return src.sample(sLevel, p / P.sourceSize, level(0.0));
    }
    if (P.mode > 1.5) {
        float2 uv = p / P.sourceSize;
        float dx = 1.0 / P.sourceSize.x, dy = 1.0 / P.sourceSize.y;
        float4 t0  = src.sample(sLevel, uv + float2(dx * -3.920676, 0.0), level(0.0));
        float4 t1  = src.sample(sLevel, uv + float2(dx * -1.960085, dy * -1.960085), level(0.0));
        float4 t2  = src.sample(sLevel, uv + float2(dx * -1.960085, 0.0), level(0.0));
        float4 t3  = src.sample(sLevel, uv + float2(dx * -1.960085, dy * 1.960085), level(0.0));
        float4 t4  = src.sample(sLevel, uv + float2(0.0, dy * -3.920676), level(0.0));
        float4 t5  = src.sample(sLevel, uv + float2(0.0, dy * -1.960085), level(0.0));
        float4 c   = src.sample(sLevel, uv, level(0.0)) * 0.105497;
        float4 t6  = src.sample(sLevel, uv + float2(0.0, dy * 1.960085), level(0.0));
        float4 t7  = src.sample(sLevel, uv + float2(0.0, dy * 3.920676), level(0.0));
        float4 t8  = src.sample(sLevel, uv + float2(dx * 1.960085, dy * -1.960085), level(0.0));
        float4 t9  = src.sample(sLevel, uv + float2(dx * 1.960085, 0.0), level(0.0));
        float4 t10 = src.sample(sLevel, uv + float2(dx * 1.960085, dy * 1.960085), level(0.0));
        float4 t11 = src.sample(sLevel, uv + float2(dx * 3.920676, 0.0), level(0.0));
        float4 a1 = (((t5 + t2) + t6) + t9) * 0.090186;
        float4 dg = (((t3 + t1) + t8) + t10) * 0.077098;
        float4 a2 = (((t4 + t0) + t7) + t11) * 0.056341;
        return ((a1 + c) + dg) + a2;
    }
    float4 acc = 0.0;
    for (int j = 0; j < 4; ++j) for (int i = 0; i < 4; ++i) {
        float2 q = p + (float2(i, j) - 1.5) * P.texelPx * 0.25;
        acc += src.sample(sLevel, q / P.sourceSize, level(0.0));
    }
    return acc * 0.0625;
}

struct DownParams { float source_level; float dx; float dy; float pad; };

fragment float4 downsample_frag(QOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                                constant DownParams& P [[buffer(0)]]) {
    float2 uv = in.uv;
    float lv = P.source_level;
    float dx = P.dx, dy = P.dy;
    float4 t0  = src.sample(sLevel, uv + float2(dx * -3.920676, 0.0), level(lv));
    float4 t1  = src.sample(sLevel, uv + float2(dx * -1.960085, dy * -1.960085), level(lv));
    float4 t2  = src.sample(sLevel, uv + float2(dx * -1.960085, 0.0), level(lv));
    float4 t3  = src.sample(sLevel, uv + float2(dx * -1.960085, dy * 1.960085), level(lv));
    float4 t4  = src.sample(sLevel, uv + float2(0.0, dy * -3.920676), level(lv));
    float4 t5  = src.sample(sLevel, uv + float2(0.0, dy * -1.960085), level(lv));
    float4 c   = src.sample(sLevel, uv, level(lv)) * 0.105497;
    float4 t6  = src.sample(sLevel, uv + float2(0.0, dy * 1.960085), level(lv));
    float4 t7  = src.sample(sLevel, uv + float2(0.0, dy * 3.920676), level(lv));
    float4 t8  = src.sample(sLevel, uv + float2(dx * 1.960085, dy * -1.960085), level(lv));
    float4 t9  = src.sample(sLevel, uv + float2(dx * 1.960085, 0.0), level(lv));
    float4 t10 = src.sample(sLevel, uv + float2(dx * 1.960085, dy * 1.960085), level(lv));
    float4 t11 = src.sample(sLevel, uv + float2(dx * 3.920676, 0.0), level(lv));
    float4 a1 = (((t5 + t2) + t6) + t9) * 0.090186;
    float4 dg = (((t3 + t1) + t8) + t10) * 0.077098;
    float4 a2 = (((t4 + t0) + t7) + t11) * 0.056341;
    return ((a1 + c) + dg) + a2;
}

fragment float4 box_downsample_frag(QOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                                    constant DownParams& P [[buffer(0)]]) {
    return src.sample(sLevel, in.uv, level(P.source_level));
}

static float3 supercircle_sdf(float2 p, float2 h, float r, float2 s) {
    float ra = abs(r);
    float R = ra * 1.528665;
    float Rm = mix(R, ra, max(s.x, s.y));
    float2 e = float2(Rm) + (p - h);
    float2 u = abs(max(float2(0.0), ((p - h) + float2(R)) / float2(R)));
    float L = sqrt(dot(u, u));
    float mx = max(u.x, u.y), mn = min(u.x, u.y);
    float t = saturate(mn / mx);
    t = (mx == 0.0) ? 0.0 : t;
    float poly = (((3.15601 - t * 0.926054) * t + -3.64122) * t + 1.26803) * t + 0.268531;
    float A = (L + 1.0) + (-1.0 / (1.0 - ((t * t) * saturate(L)) * poly));
    float2 w2 = max(float2(0.0), u * 1.528665 + -0.528665);
    float B = sqrt(dot(w2, w2)) * 0.65416557 + 0.34583443;
    float Bx = mix(A, B, s.x), By = mix(A, B, s.y);
    float sg = (u.y > u.x) ? 1.0 : -1.0;
    float wb = saturate((0.5 - sg) + sg * t);
    half m = half(mix(Bx, By, wb) + -1.0);
    float2 ep = max(float2(0.0), e);
    float2 n = rsqrt(dot(ep, ep)) * ep;
    float2 ax = (e.x > e.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
    float d = min(max(e.x, e.y), 0.0) + R * float(m);
    float2 g = (n.x + n.y > 0.0) ? n : ax;
    return float3(d, g);
}

static float4 sdf_finish(float d, float2 g, float2 p, float4 arg, float4 tr) {
    float2 pe = float2(p.x, arg.x * p.y / arg.y);
    float2 ne = rsqrt(dot(pe, pe)) * pe;
    float2 m = mix(g, ne, float2(arg.w));
    float2 n = rsqrt(dot(m, m)) * m;
    return float4(d, n.x * tr.x + n.y * tr.y, n.x * tr.z + n.y * tr.w, 1.0);
}

static float4 compute_sdf_with_mode(float2 p, int mode, float4 arg, float4 tr, float4 arg2) {
    float2 h = arg.xy;
    if (mode < 4) {
        float2 e = abs(p) - h;
        float2 sgn = float2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
        float2 ax = (e.x > e.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
        return sdf_finish(max(e.x, e.y), ax * sgn, p, arg, tr);
    } else if (mode == 4) {
        float3 r = supercircle_sdf(abs(p), h, arg2.z, arg2.xy);
        float2 sgn = float2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
        return sdf_finish(r.x, r.yz * sgn, p, arg, tr);
    }
    float4 R = arg2;
    float4 avg = (float4(R.x, R.x, R.w, R.y) + float4(R.y, R.w, R.z, R.z)) * 0.5;
    float4 sm = saturate((float4(-1.528665) - h.xyxy / avg) * -1.8915572);
    sm = select(float4(1.0), sm, avg < 0.0);
    float3 c = supercircle_sdf(p, h, R.y, sm.xw);
    float3 t = supercircle_sdf(float2(-p.x, p.y), h, R.x, sm.xy);
    if (t.x > c.x) c = float3(t.x, -t.y, t.z);
    t = supercircle_sdf(float2(p.x, -p.y), h, R.z, sm.zw);
    if (t.x > c.x) c = float3(t.x, t.y, -t.z);
    t = supercircle_sdf(float2(-p.x, -p.y), h, R.w, sm.zy);
    if (t.x > c.x) c = float3(t.x, -t.y, -t.z);
    return sdf_finish(c.x, c.yz, p, arg, tr);
}

static float4 element_sdf(float2 pt, int i, bool rounded, constant float* U) {
    int b = U_elements + i * U_element_stride;
    float4 arg = F4(b + 4);
    int m = int(arg.z);
    if (rounded) m = abs(m) | 4;
    return compute_sdf_with_mode(pt - F2(b), m, arg, F4(U_sdf_tr), F4(b + 8));
}

static float4 sdf_union(float4 a, float4 b, float k0) {
    float k = k0 * saturate(0.5 - 0.5 * dot(a.yz, b.yz));
    if (k <= 0.0) return (a.x <= b.x) ? a : b;
    float t = saturate((b.x - a.x) * 0.5 / k + 0.5);
    float d = mix(b.x, a.x, t) - k * t * (1.0 - t);
    return float4(d, mix(b.yz, a.yz, t), 1.0);
}

static float2 shape_local(float2 pt, constant float* U) {
    float4 X = F4(U_shape_xform);
    return X.z > 0.0 ? X.xy + (pt - X.xy) / X.zw : pt;
}
static float2 shape_disp_scale(constant float* U) {
    float4 X = F4(U_shape_xform);
    return X.z > 0.0 ? X.zw : float2(1.0);
}

constexpr sampler sdfTexSampler(coord::normalized, address::clamp_to_zero, filter::linear);

static bool sdf_tex_covers(float2 pt, constant float* Q) {
    return pt.x >= Q[0] && pt.y >= Q[1] && pt.x < Q[0] + Q[2] && pt.y < Q[1] + Q[3];
}

static half4 sdf_tex_sample(float2 pt, texture2d<half> sdfTex, constant float* Q) {
    float2 uv = float2((pt.x - Q[0]) / Q[2], 1.0 - (pt.y - Q[1]) / Q[3]);
    return sdfTex.sample(sdfTexSampler, uv);
}

static float4 scene_sdf(float2 pt, bool rounded, constant float* U) {
    pt = shape_local(pt, U);
    int n = int(F(U_element_count));
    float4 a = element_sdf(pt, 0, rounded, U);
    for (int i = 1; i < n; ++i) a = sdf_union(a, element_sdf(pt, i, rounded, U), F(U_smoothness));
    return a;
}
static float4 scene_sdf(float2 pt, bool rounded, constant float* U, texture2d<half> sdfTex, constant float* Q) {
    if (sdfTex.get_width() > 1) return float4(sdf_tex_sample(pt, sdfTex, Q));
    return scene_sdf(pt, rounded, U);
}

static float bezier_y(float x, float4 b) {
    float lo = 0.0, hi = 1.0, t = x;
    for (int i = 0; i < 24; ++i) {
        t = 0.5 * (lo + hi);
        float u = 1.0 - t;
        float xt = 3.0 * u * u * t * b.x + 3.0 * u * t * t * b.z + t * t * t;
        if (xt < x) lo = t; else hi = t;
    }
    float u = 1.0 - t;
    return 3.0 * u * u * t * b.y + 3.0 * u * t * t * b.w + t * t * t;
}

static float4 vibrant_src(float srcA, float4 dst, constant float* M, float clampv, float preserveHue) {
    float3 x = dst.rgb / max(dst.a, 1e-06);
    float4 v;
    v.r = x.r * M[0] + x.g * M[1] + x.b * M[2] + dst.a * M[3] + M[4];
    v.g = x.r * M[5] + x.g * M[6] + x.b * M[7] + dst.a * M[8] + M[9];
    v.b = x.r * M[10] + x.g * M[11] + x.b * M[12] + dst.a * M[13] + M[14];
    v.a = x.r * M[15] + x.g * M[16] + x.b * M[17] + dst.a * M[18] + M[19];
    float a = saturate(v.a);
    float4 c = float4(v.rgb * a, a) * srcA;
    if (clampv > 0.0) {
        float3 u = c.rgb / max(c.a, 1e-06);
        if (preserveHue > 0.0) {
            float m = max(max(u.r, u.g), u.b);
            if (m > clampv) u *= clampv / m;
        } else {
            u = clamp(u, float3(-0.75), float3(clampv));
        }
        c.rgb = u * c.a;
    }
    return c;
}

static float4 vibrant_sover(float srcA, float4 dst, constant float* M, float clampv, float preserveHue) {
    float4 c = vibrant_src(srcA, dst, M, clampv, preserveHue);
    return dst * (1.0 - c.a) + c;
}

fragment half4 tint_frag(VOut in [[stage_in]], texture2d<float> dst [[texture(0)]],
                          constant float* U [[buffer(1)]], constant float* V [[buffer(2)]]) {
    float4 s = scene_sdf(lg_pt(in.position, U), false, U);
    float d = s.x;
    float fw = max(fwidth(d), 0.0001);
    float g;
    if (d <= V[22]) g = V[25];
    else if (d <= V[23]) g = mix(V[25], V[26], (d - V[22]) / max(V[23] - V[22], 1e-6));
    else if (d <= V[24]) g = mix(V[26], V[27], bezier_y((d - V[23]) / max(V[24] - V[23], 1e-6), float4(V[29], V[30], V[31], V[32])));
    else g = V[27];
    float fill = saturate(0.5 - (d + V[28]) / fw);
    float cov = g * fill;
    float4 b = dst.read(uint2(in.position.xy));
    if (cov <= 0.0) return half4(b);
    float4 c;
    if (V[33] > 0.0) {
        half3 x = half3(b.rgb / max(b.a, 1e-06));
        half3 v = half3(x.r * half(V[0]) + x.g * half(V[1]) + x.b * half(V[2]) + half(b.a) * half(V[3]) + half(V[4]),
                        x.r * half(V[5]) + x.g * half(V[6]) + x.b * half(V[7]) + half(b.a) * half(V[8]) + half(V[9]),
                        x.r * half(V[10]) + x.g * half(V[11]) + x.b * half(V[12]) + half(b.a) * half(V[13]) + half(V[14]));
        float a = saturate(float(x.r * half(V[15]) + x.g * half(V[16]) + x.b * half(V[17]) + half(b.a) * half(V[18]) + half(V[19])));
        float3 u = V[20] > 0.0 ? clamp(float3(v), float3(-0.75), float3(V[20])) : float3(v);
        c = float4(u * a, a) * cov;
    } else {
        c = vibrant_src(cov, b, V, V[20], 0.0);
    }
    if (V[33] > 0.0) c = rint(saturate(c) * 255.0) / 255.0;
    return half4(b * (1.0 - c.a) + c);
}

fragment half4 tint_frag_sdf(VOut in [[stage_in]], texture2d<float> dst [[texture(0)]],
                          constant float* U [[buffer(1)]], constant float* V [[buffer(2)]],
                         texture2d<half> sdfTex [[texture(7)]], constant float* Q [[buffer(7)]]) {
    if (sdfTex.get_width() > 1 && !sdf_tex_covers(lg_pt(in.position, U), Q)) discard_fragment();
    float4 s = scene_sdf(lg_pt(in.position, U), false, U, sdfTex, Q);
    float d = s.x;
    float fw = max(fwidth(d), 0.0001);
    float g;
    if (d <= V[22]) g = V[25];
    else if (d <= V[23]) g = mix(V[25], V[26], (d - V[22]) / max(V[23] - V[22], 1e-6));
    else if (d <= V[24]) g = mix(V[26], V[27], bezier_y((d - V[23]) / max(V[24] - V[23], 1e-6), float4(V[29], V[30], V[31], V[32])));
    else g = V[27];
    float fill = saturate(0.5 - (d + V[28]) / fw);
    float cov = g * fill;
    float4 b = dst.read(uint2(in.position.xy));
    if (cov <= 0.0) return half4(b);
    float4 c;
    if (V[33] > 0.0) {
        half3 x = half3(b.rgb / max(b.a, 1e-06));
        half3 v = half3(x.r * half(V[0]) + x.g * half(V[1]) + x.b * half(V[2]) + half(b.a) * half(V[3]) + half(V[4]),
                        x.r * half(V[5]) + x.g * half(V[6]) + x.b * half(V[7]) + half(b.a) * half(V[8]) + half(V[9]),
                        x.r * half(V[10]) + x.g * half(V[11]) + x.b * half(V[12]) + half(b.a) * half(V[13]) + half(V[14]));
        float a = saturate(float(x.r * half(V[15]) + x.g * half(V[16]) + x.b * half(V[17]) + half(b.a) * half(V[18]) + half(V[19])));
        float3 u = V[20] > 0.0 ? clamp(float3(v), float3(-0.75), float3(V[20])) : float3(v);
        c = float4(u * a, a) * cov;
    } else {
        c = vibrant_src(cov, b, V, V[20], 0.0);
    }
    if (V[33] > 0.0) c = rint(saturate(c) * 255.0) / 255.0;
    return half4(b * (1.0 - c.a) + c);
}

fragment half4 rim_frag(VOut in [[stage_in]], texture2d<float> dst [[texture(0)]],
                         constant float* U [[buffer(1)]], constant float* R [[buffer(2)]]) {
    float4 S = scene_sdf(lg_pt(in.position, U), false, U);
    float4 P0 = float4(R[22], R[23], R[24], R[25]), P1 = float4(R[26], R[27], R[28], R[29]);
    float4 P2 = float4(R[30], R[31], R[32], R[33]), P3 = float4(R[34], R[35], R[36], R[37]);
    float4 P4 = float4(R[38], R[39], R[40], R[41]);
    float4 C0 = float4(R[42], R[43], R[44], R[45]), C1 = float4(R[46], R[47], R[48], R[49]);
    float4 b = dst.read(uint2(in.position.xy));
    float D0 = -(P2.w + S.x);
    float il = 1.0 / sqrt(dot(S.yz, S.yz));
    float2 nn = il * S.yz;
    float D = (P4.z != 0.0 ? il : 1.0) * D0;
    float dk = dot(float2(P0.w, P1.x), nn);
    float fwD = max(fwidth(D), 0.0001);
    float t1 = saturate(D / P0.x);
    float I1 = saturate(D / fwD + 0.5) * mix(t1 < 1.0 ? 1.0 : 0.0, 1.0 - t1, P2.z) * saturate((P0.x - D) / fwD + 0.5)
             * saturate((dk - P0.y) / max(1.0 - P0.y, 1e-06));
    float t2 = saturate(D / P1.y);
    float I2 = saturate(D / fwD + 0.5) * mix(t2 < 1.0 ? 1.0 : 0.0, 1.0 - t2, P2.z) * saturate((P1.y - D) / fwD + 0.5)
             * saturate((-dk - P1.z) / max(1.0 - P1.z, 1e-06));
    float I3 = saturate(D / fwD + 0.5) * (1.0 - saturate(D / P3.x)) * saturate((P3.x - D) / fwD + 0.5)
             * saturate((dk - P3.y) / max(1.0 - P3.y, 1e-06));
    float I4 = saturate(D / fwD + 0.5) * (1.0 - saturate(D / P3.w)) * saturate((P3.w - D) / fwD + 0.5)
             * saturate((-dk - P4.x) / max(1.0 - P4.x, 1e-06));
    if ((((I2 + I1) + I3) + I4) < 1e-06 || D < -5.0) return half4(b);
    float J1 = I1 / max(fma(-P0.z, I1, P0.z + 1.0), 1e-06);
    float J2 = I2 / max(fma(-P1.w, I2, P1.w + 1.0), 1e-06);
    float J3 = I3 / max(fma(-P3.z, I3, P3.z + 1.0), 1e-06);
    float J4 = I4 / max(fma(-P4.y, I4, P4.y + 1.0), 1e-06);
    float4 src = (J3 + J1) * C0 + (J4 + J2) * C1;
    return half4(vibrant_sover(src.a * R[50], b, R, R[20], R[21]));
}

fragment half4 rim_frag_sdf(VOut in [[stage_in]], texture2d<float> dst [[texture(0)]],
                         constant float* U [[buffer(1)]], constant float* R [[buffer(2)]],
                         texture2d<half> sdfTex [[texture(7)]], constant float* Q [[buffer(7)]]) {
    if (sdfTex.get_width() > 1 && !sdf_tex_covers(lg_pt(in.position, U), Q)) discard_fragment();
    float4 S = scene_sdf(lg_pt(in.position, U), false, U, sdfTex, Q);
    float4 P0 = float4(R[22], R[23], R[24], R[25]), P1 = float4(R[26], R[27], R[28], R[29]);
    float4 P2 = float4(R[30], R[31], R[32], R[33]), P3 = float4(R[34], R[35], R[36], R[37]);
    float4 P4 = float4(R[38], R[39], R[40], R[41]);
    float4 C0 = float4(R[42], R[43], R[44], R[45]), C1 = float4(R[46], R[47], R[48], R[49]);
    float4 b = dst.read(uint2(in.position.xy));
    float D0 = -(P2.w + S.x);
    float il = 1.0 / sqrt(dot(S.yz, S.yz));
    float2 nn = il * S.yz;
    float D = (P4.z != 0.0 ? il : 1.0) * D0;
    float dk = dot(float2(P0.w, P1.x), nn);
    float fwD = max(fwidth(D), 0.0001);
    float t1 = saturate(D / P0.x);
    float I1 = saturate(D / fwD + 0.5) * mix(t1 < 1.0 ? 1.0 : 0.0, 1.0 - t1, P2.z) * saturate((P0.x - D) / fwD + 0.5)
             * saturate((dk - P0.y) / max(1.0 - P0.y, 1e-06));
    float t2 = saturate(D / P1.y);
    float I2 = saturate(D / fwD + 0.5) * mix(t2 < 1.0 ? 1.0 : 0.0, 1.0 - t2, P2.z) * saturate((P1.y - D) / fwD + 0.5)
             * saturate((-dk - P1.z) / max(1.0 - P1.z, 1e-06));
    float I3 = saturate(D / fwD + 0.5) * (1.0 - saturate(D / P3.x)) * saturate((P3.x - D) / fwD + 0.5)
             * saturate((dk - P3.y) / max(1.0 - P3.y, 1e-06));
    float I4 = saturate(D / fwD + 0.5) * (1.0 - saturate(D / P3.w)) * saturate((P3.w - D) / fwD + 0.5)
             * saturate((-dk - P4.x) / max(1.0 - P4.x, 1e-06));
    if ((((I2 + I1) + I3) + I4) < 1e-06 || D < -5.0) return half4(b);
    float J1 = I1 / max(fma(-P0.z, I1, P0.z + 1.0), 1e-06);
    float J2 = I2 / max(fma(-P1.w, I2, P1.w + 1.0), 1e-06);
    float J3 = I3 / max(fma(-P3.z, I3, P3.z + 1.0), 1e-06);
    float J4 = I4 / max(fma(-P4.y, I4, P4.y + 1.0), 1e-06);
    float4 src = (J3 + J1) * C0 + (J4 + J2) * C1;
    return half4(vibrant_sover(src.a * R[50], b, R, R[20], R[21]));
}

static float bevel(float amount, float inv_height, float x) {
    float h = saturate(inv_height * x);
    float c = saturate(sqrt((2.0 - h) * h));
    return amount - c * amount;
}

fragment half4 foreground_frag(VOut in [[stage_in]], texture2d<float> content [[texture(0)]],
                                constant float* U [[buffer(1)]], constant float* Fp [[buffer(2)]]) {
    float4 s = scene_sdf(lg_pt(in.position, U), false, U);
    if (s.w < 0.001) return half4(0.0);
    float d = s.x;
    float2 n = s.yz;
    float cov = saturate(0.5 - d / max(fwidth(d), 0.0001));
    float4 m = float4(Fp[0], Fp[1], Fp[2], Fp[3]);
    float2 rd = float2(Fp[16], Fp[17]), ad = float2(Fp[10], Fp[11]);
    float2 r1r = float2(dot(m.xy, rd), rd.x * m.y - rd.y * m.x), r2r = float2(dot(m.zw, rd), rd.x * m.w - rd.y * m.z);
    float2 r1a = float2(dot(m.xy, ad), ad.x * m.y - ad.y * m.x), r2a = float2(dot(m.zw, ad), ad.x * m.w - ad.y * m.z);
    float2 Vr = float2(dot(r1r, n), dot(r2r, n)) * shape_disp_scale(U);
    float2 Va = float2(dot(r2a, n), dot(r1a, n)) * shape_disp_scale(U);
    float2 uv = lg_pt(in.position, U) / F2(U_canvas_size);
    float2 cpx = F2(U_canvas_size) * F(U_device_scale);
    float2 corg = F2(U_origin_px);
    float2 p = uv + bevel(Fp[4], Fp[5], -d - Fp[6]) * Vr;
    float2 o = bevel(Fp[7], Fp[8], -d - Fp[9]) * Va;
    float4 acc = 0.0;
    float sumA = 0.0;
    for (int k = 0; k < 3; ++k) {
        float w = 1.0 - float(k) * 0.33333334;
        float4 c = content.sample(sPixLinear, lg_sub_origin((p + w * o) * cpx, corg));
        float ia = 1.0 / max(c.a, 1e-06);
        acc.r += c.r * ia * w; acc.g += c.g * ia * (1.0 - w); sumA += c.a;
    }
    for (int k = 0; k < 4; ++k) {
        float w = float(k) * 0.33333334;
        float4 c = content.sample(sPixLinear, lg_sub_origin((p - w * o) * cpx, corg));
        float ia = 1.0 / max(c.a, 1e-06);
        acc.g += c.g * ia * (1.0 - w); acc.b += c.b * ia * w; sumA += c.a;
    }
    float a = ((s.w * 0.14285715) * cov) * sumA;
    float3 rgb = acc.rgb * float3(0.5, 0.33333334, 0.5);
    float4 outc = float4(rgb * a * F(U_edr_scale), a);
    float es = Fp[12], ee = Fp[13];
    float t = (ee != es) ? saturate((d - es) / (ee - es)) : (d > es ? 1.0 : 0.0);
    return half4(outc * (1.0 - mix(Fp[14], Fp[15], t)));
}

fragment half4 foreground_frag_sdf(VOut in [[stage_in]], texture2d<float> content [[texture(0)]],
                                constant float* U [[buffer(1)]], constant float* Fp [[buffer(2)]],
                         texture2d<half> sdfTex [[texture(7)]], constant float* Q [[buffer(7)]]) {
    if (sdfTex.get_width() > 1 && !sdf_tex_covers(lg_pt(in.position, U), Q)) discard_fragment();
    float4 s = scene_sdf(lg_pt(in.position, U), false, U, sdfTex, Q);
    if (s.w < 0.001) return half4(0.0);
    float d = s.x;
    float2 n = s.yz;
    float cov = saturate(0.5 - d / max(fwidth(d), 0.0001));
    float4 m = float4(Fp[0], Fp[1], Fp[2], Fp[3]);
    float2 rd = float2(Fp[16], Fp[17]), ad = float2(Fp[10], Fp[11]);
    float2 r1r = float2(dot(m.xy, rd), rd.x * m.y - rd.y * m.x), r2r = float2(dot(m.zw, rd), rd.x * m.w - rd.y * m.z);
    float2 r1a = float2(dot(m.xy, ad), ad.x * m.y - ad.y * m.x), r2a = float2(dot(m.zw, ad), ad.x * m.w - ad.y * m.z);
    float2 Vr = float2(dot(r1r, n), dot(r2r, n)) * shape_disp_scale(U);
    float2 Va = float2(dot(r2a, n), dot(r1a, n)) * shape_disp_scale(U);
    float2 uv = Fp[20] > 0.0 ? (lg_pt(in.position, U) - float2(Fp[18], Fp[19])) / float2(Fp[20], Fp[21]) : lg_pt(in.position, U) / F2(U_canvas_size);
    float2 cpx = Fp[20] > 0.0 ? float2(content.get_width(), content.get_height()) : F2(U_canvas_size) * F(U_device_scale);
    float2 corg = Fp[20] > 0.0 ? float2(0.0) : F2(U_origin_px);
    float2 p = uv + bevel(Fp[4], Fp[5], -d - Fp[6]) * Vr;
    float2 o = bevel(Fp[7], Fp[8], -d - Fp[9]) * Va;
    float4 acc = 0.0;
    float sumA = 0.0;
    for (int k = 0; k < 3; ++k) {
        float w = 1.0 - float(k) * 0.33333334;
        float4 c = content.sample(sPixLinear, lg_sub_origin((p + w * o) * cpx, corg));
        float ia = 1.0 / max(c.a, 1e-06);
        acc.r += c.r * ia * w; acc.g += c.g * ia * (1.0 - w); sumA += c.a;
    }
    for (int k = 0; k < 4; ++k) {
        float w = float(k) * 0.33333334;
        float4 c = content.sample(sPixLinear, lg_sub_origin((p - w * o) * cpx, corg));
        float ia = 1.0 / max(c.a, 1e-06);
        acc.g += c.g * ia * (1.0 - w); acc.b += c.b * ia * w; sumA += c.a;
    }
    float a = ((s.w * 0.14285715) * cov) * sumA;
    float3 rgb = acc.rgb * float3(0.5, 0.33333334, 0.5);
    float4 outc = float4(rgb * a * F(U_edr_scale), a);
    float es = Fp[12], ee = Fp[13];
    float t = (ee != es) ? saturate((d - es) / (ee - es)) : (d > es ? 1.0 : 0.0);
    return half4(outc * (1.0 - mix(Fp[14], Fp[15], t)));
}

#define HF(i) half(U[i])
#define H2(i) half2(U[i], U[(i)+1])
#define HM(i) half4(F4(i))
#define EPS_H half(0.00010001659393310547)
#define EPS_HF 0.00010001659393310547

static half3 supercircle_sdf_h(float2 p, float2 h, float r, float2 s) {
    float ra = abs(r);
    float R = ra * 1.528665;
    float Rm = mix(R, ra, max(s.x, s.y));
    float2 e = float2(Rm) + (p - h);
    float2 u = abs(max(float2(0.0), ((p - h) + float2(R)) / float2(R)));
    float L = sqrt(dot(u, u));
    float mx = max(u.x, u.y), mn = min(u.x, u.y);
    float t = saturate(mn / mx);
    t = (mx == 0.0) ? 0.0 : t;
    float poly = (((3.15601 - t * 0.926054) * t + -3.64122) * t + 1.26803) * t + 0.268531;
    float A = (L + 1.0) + (-1.0 / (1.0 - ((t * t) * saturate(L)) * poly));
    float2 w2 = max(float2(0.0), u * 1.528665 + -0.528665);
    float B = sqrt(dot(w2, w2)) * 0.65416557 + 0.34583443;
    float Bx = mix(A, B, s.x), By = mix(A, B, s.y);
    float sg = (u.y > u.x) ? 1.0 : -1.0;
    float wb = saturate((0.5 - sg) + sg * t);
    half m = half(mix(Bx, By, wb) + -1.0);
    float2 ep = max(float2(0.0), e);
    float2 nf = rsqrt(dot(ep, ep)) * ep;
    half2 n = half2(half(nf.x), half(nf.y));
    half2 ax = (e.x > e.y) ? half2(1.0h, 0.0h) : half2(0.0h, 1.0h);
    half Rm2 = half(R * float(m));
    half dm = min(max(half(e.x), half(e.y)), 0.0h);
    half2 g = (n.x + n.y > 0.0h) ? n : ax;
    return half3(dm + Rm2, g);
}

static half4 sdf_finish_h(half d, half2 g, float2 p, float4 arg, float4 tr) {
    float2 pe = float2(p.x, (arg.x * p.y) / arg.y);
    float2 nef = rsqrt(dot(pe, pe)) * pe;
    half2 ne = half2(half(nef.x), half(nef.y));
    half2 m = mix(g, ne, half2(half(arg.w)));
    half2 n = rsqrt(dot(m, m)) * m;
    float nx = float(n.x), ny = float(n.y);
    return half4(d, half(tr.x * nx + tr.y * ny), half(tr.z * nx + tr.w * ny), 1.0h);
}

static half4 compute_sdf_with_mode_h(float2 p, int mode, float4 arg, float4 tr, float4 arg2) {
    float2 h = arg.xy;
    half2 sgn = half2(half(p.x >= 0.0 ? 1.0 : -1.0), half(p.y >= 0.0 ? 1.0 : -1.0));
    if (mode < 4) {
        float2 e = abs(p) - h;
        half ex = half(e.x), ey = half(e.y);
        half2 ax = (ex > ey) ? half2(1.0h, 0.0h) : half2(0.0h, 1.0h);
        return sdf_finish_h(max(ex, ey), ax * sgn, p, arg, tr);
    } else if (mode == 4) {
        half3 r = supercircle_sdf_h(abs(p), h, arg2.z, arg2.xy);
        return sdf_finish_h(r.x, r.yz * sgn, p, arg, tr);
    }
    float4 R = arg2;
    float4 avg = (float4(R.x, R.x, R.w, R.y) + float4(R.y, R.w, R.z, R.z)) * 0.5;
    float4 sm = saturate((float4(-1.528665) - h.xyxy / avg) * -1.8915572);
    sm = select(float4(1.0), sm, avg < 0.0);
    half3 c = supercircle_sdf_h(p, h, R.y, sm.xw);
    half3 t = supercircle_sdf_h(float2(-p.x, p.y), h, R.x, sm.xy);
    if (t.x > c.x) c = half3(t.x, -t.y, t.z);
    t = supercircle_sdf_h(float2(p.x, -p.y), h, R.z, sm.zw);
    if (t.x > c.x) c = half3(t.x, t.y, -t.z);
    t = supercircle_sdf_h(float2(-p.x, -p.y), h, R.w, sm.zy);
    if (t.x > c.x) c = half3(t.x, -t.y, -t.z);
    return sdf_finish_h(c.x, c.yz, p, arg, tr);
}

static half4 element_sdf_h(float2 pt, int i, bool rounded, constant float* U) {
    int b = U_elements + i * U_element_stride;
    float4 arg = F4(b + 4);
    int m = int(arg.z);
    if (rounded) m = abs(m) | 4;
    return compute_sdf_with_mode_h(pt - F2(b), m, arg, F4(U_sdf_tr), F4(b + 8));
}

static half4 scene_sdf_h(float2 pt, bool rounded, constant float* U) {
    pt = shape_local(pt, U);
    int n = int(F(U_element_count));
    half4 a = element_sdf_h(pt, 0, rounded, U);
    if (n < 2) return a;
    float4 f = float4(a);
    for (int i = 1; i < n; ++i) f = sdf_union(f, float4(element_sdf_h(pt, i, rounded, U)), F(U_smoothness));
    return half4(f);
}
static half4 scene_sdf_h(float2 pt, bool rounded, constant float* U, texture2d<half> sdfTex, constant float* Q) {
    if (sdfTex.get_width() > 1) return sdf_tex_sample(pt, sdfTex, Q);
    return scene_sdf_h(pt, rounded, U);
}

static float2 displaced_uv(half off, half2 N, float2 uv) { return float2(half2(off) * N) + uv; }

static float2 displaced_uv_half(half off, half2 N, float2 uv) {
    half2 q = half2(fma(float2(float(off)), float2(float(N.x), -float(N.y)), float2(uv.x, 1.0 - uv.y)));
    return float2(float(q.x), 1.0 - float(q.y));
}

static half lod_for_radius_h(half r) {
    half rr = (r < 2.0h) ? half(float(r) * 0.5 + 1.0) : r;
    return max(0.0h, log2(rr));
}

static half bevel_h(half amount, half inv_height, half x) {
    half h = saturate(inv_height * x);
    half c = saturate(sqrt((2.0h - h) * h));
    return amount - c * amount;
}

static half gauss_cdf_h(half x, half k) {
    half t = saturate(x * k + 0.5h) * 4.0h + -2.0h;
    half t2 = t * t;
    half p = fma(fma(fma(half(0.0029544830322265625), t2, half(-0.034454345703125)), t2, half(0.168212890625)), t2, half(-0.560546875));
    return fma(p, t, 0.5h);
}

static half3 flush_h(half3 v) { return select(v, half3(0.0h), abs(v) < half3(EPS_H)); }

static half3 unpremul_flush_h(half4 c) { return flush_h(c.rgb / max(c.a, EPS_H)); }

static half3 face_matrix_h(half3 x, constant float* U) {
    float mlc = F(U_face_color_matrix_max_luma_complement);
    if (mlc > 0.0) {
        half L = dot(half3(0.2126h, 0.7152h, 0.0722h), x);
        half k = saturate(1.0h - L * half(mlc));
        half3 xk = half3(k) * x;
        half s = (1.0h - k) * 0.3h + 1.0h;
        x = mix(half3(k * L), xk, half3(s));
    }
    half4 r0 = HM(U_face_cm0), r1 = HM(U_face_cm0 + 4), r2 = HM(U_face_cm0 + 8);
    return half3(dot(x, r0.xyz), dot(x, r1.xyz), dot(x, r2.xyz)) + half3(r0.w, r1.w, r2.w);
}

static half4 tap4_h(texture2d<half> t, float2 p, half2 o, float lod) {
    float ox = float(o.x), oy = float(o.y), nx = float(-o.x), ny = float(-o.y);
    half4 a = t.sample(sLinear, float2(ox, oy) + p, level(lod));
    half4 b = t.sample(sLinear, float2(ox, ny) + p, level(lod));
    half4 c = t.sample(sLinear, float2(nx, oy) + p, level(lod));
    half4 d = t.sample(sLinear, float2(nx, ny) + p, level(lod));
    return (((b + a) + c) + d) * 0.25h;
}

static half4 aberrate_texture_h(texture2d<half> t, float2 uv, float2 off, half r, half2 texel4) {
    half rr = (r < 2.0h) ? half(float(r) * 0.5 + 1.0) : r;
    half l = max(0.0h, log2(rr));
    half2 o = half2(l) * texel4;
    half4 acc = 0.0h;
    float w = 1.0;
    for (int k = 0; k < 3; ++k) {
        half4 s = tap4_h(t, w * off + uv, o, float(l));
        half2 rg = select(s.rg, half2(0.0h), abs(s.rg) < half2(EPS_H));
        half2 q = rg / max(s.a, EPS_H);
        acc.r = half(w * float(q.x) + float(acc.r));
        acc.g = half((1.0 - w) * float(q.y) + float(acc.g));
        acc.a = s.a + acc.a;
        w = w + -0.33333334;
    }
    w = 0.0;
    for (int k = 0; k < 4; ++k) {
        half4 s = tap4_h(t, uv - w * off, o, float(l));
        half2 gb = select(s.gb, half2(0.0h), abs(s.gb) < half2(EPS_H));
        half2 q = gb / max(s.a, EPS_H);
        acc.g = half((1.0 - w) * float(q.x) + float(acc.g));
        acc.b = half(w * float(q.y) + float(acc.b));
        acc.a = s.a + acc.a;
        w = w + 0.33333334;
    }
    half a = half(float(acc.a) * 0.14285715);
    half3 rgb = acc.rgb * half3(0.5h, half(0.333251953125), 0.5h);
    return half4(rgb.r * a, rgb.g * a, rgb.b, a * a);
}

fragment half4 glass_frag(VOut in [[stage_in]], texture2d<half> tex [[texture(0)]], constant float* U [[buffer(1)]]) {
    const bool C = F(U_flag_c) > 0.5, R = F(U_flag_r) > 0.5, E = F(U_flag_e) > 0.5;
    float2 pt = lg_pt(in.position, U);
    float2 uv = (pt - F2(U_capture_origin)) * F(U_points_to_texels) / float2(tex.get_width(0), tex.get_height(0));

    int mode = int(F(U_sdf_arg + 2));
    half alpha = 0.0h, d = 0.0h, fw = EPS_H;
    float2 n = 0.0;
    if (mode > -1) {
        half4 s = scene_sdf_h(pt, false, U);
        d = s.x;
        n = float2(s.yz);
        fw = max(fwidth(d), EPS_H);
        alpha = s.w * half(saturate(float(-d / fw) + 0.5));
    }
    half2 shSdf = 0.0h, ringSdf = 0.0h;
    if (alpha < 1.0h) shSdf = scene_sdf_h(pt + F2(U_shadow_offset), true, U).xw;
    half ringOp = C ? HF(U_ring_shadow_opacity) : 0.0h;
    half ringMask = HF(U_ring_shadow_mask);
    if (ringOp > 0.0h && (alpha > 0.0h || ringMask < 1.0h))
        ringSdf = scene_sdf_h(pt + float2(H2(U_ring_shadow_offset)), true, U).xw;
    half hasShape = mode > -1 ? 1.0h : 0.0h;

    float4 dm = F4(U_displacement_mat);
    half2 N = half2(half(dot(n, dm.xy)), half(dot(n, dm.zw)));
    if (F(U_shape_xform + 2) > 0.0) N = half2(float2(N) * shape_disp_scale(U));
    half2 sizeH = half2(half(tex.get_width(0)), half(tex.get_height(0)));
    half2 texel4 = half2(0.25h) / sizeH;
    const bool stroke = F(U_stroke_mode) > 0.5;

    half hl = 0.0h;
    half kh = HF(U_key_fill_highlight_height);
    if (C && kh > 0.0h) {
        half eo = HF(U_key_fill_highlight_effect_offset) + d;
        half neo = -eo;
        half hw = fw * 0.5h;
        bool skip = (eo >= hw) || (!stroke ? (kh + hw <= neo) : (alpha >= 1.0h));
        if (!skip && hasShape != 0.0h) {
            half ifw = 1.0h / fw;
            half f = 1.0h, gate;
            if (!stroke) {
                half t = 1.0h - saturate(neo / kh);
                f = mix(t != 0.0h ? 1.0h : 0.0h, t, 0.75h);
                gate = saturate(fma(eo + kh, ifw, 0.5h));
            } else {
                gate = 1.0h - alpha;
            }
            half m = ((f * hasShape) * gate) * saturate(fma(neo, ifw, 0.5h));
            half sp = HF(U_key_fill_highlight_spread);
            half isp = 1.0h / max(1.0h - sp, EPS_H);
            half dd = dot(H2(U_key_fill_highlight_dir), half2(n));
            half2 v = saturate((half2(dd, -dd) - half2(sp)) * half2(isp)) * half2(m);
            v = v / max(half2(HF(U_key_fill_highlight_amount)) * (1.0h - v) + 1.0h, half2(EPS_H));
            hl = v.x + v.y;
        }
    }

    half ring = 0.0h;
    if (ringOp > 0.0h && (alpha > 0.0h || ringMask < 1.0h)) {
        half ir = 1.0h / max(HF(U_ring_shadow_radius), EPS_H);
        half a = ir * ringSdf.x;
        half b = a + HF(U_ring_shadow_stroke_width) * ir;
        half g = saturate(gauss_cdf_h(a, half(0.1767578125)) - gauss_cdf_h(b, half(0.1767578125)));
        ring = ((ringOp * ringSdf.y) * g) * mix(1.0h, alpha, ringMask);
    }

    half4 shadowLayer = 0.0h;
    if (alpha < 1.0h) {
        half sx = half(F(U_shadow_inv_radius) * float(shSdf.x));
        half sh = (gauss_cdf_h(sx, 0.25h) * shSdf.y) * HF(U_shadow_opacity);
        if (alpha == 0.0h && sh < EPS_H && hl < EPS_H && ring < EPS_H) discard_fragment();
        half4 c0 = HM(U_shadow_cm0), c1 = HM(U_shadow_cm0 + 4), c2 = HM(U_shadow_cm0 + 8);
        half4 sc;
        if (E && F(U_shadow_contribution) > EPS_HF) {
            half off = bevel_h(half(F(U_shadow_amount)), half(F(U_shadow_inv_height)), -(HF(U_shadow_dist_offset) + d));
            float2 p = displaced_uv(off, N, uv);
            half lod = lod_for_radius_h(half(F(U_shadow_blur_radius)));
            half4 c = tex.sample(sLinear, p, level(float(lod)));
            half3 x = unpremul_flush_h(c);
            half k = half(F(U_shadow_contribution));
            sc.rgb = half3(dot(x, c0.xyz), dot(x, c1.xyz), dot(x, c2.xyz)) * k + half3(c0.w, c1.w, c2.w);
            sc.a = mix(half(F(U_shadow_face_opacity)), 1.0h, k);
        } else {
            sc = half4(c0.w, c1.w, c2.w, half(F(U_shadow_face_opacity)));
        }
        shadowLayer = sc * sh;
    }

    half4 body = 0.0h;
    if (alpha > 0.0h) {
        half negd = -d;
        float3 D0 = float3(float(HF(U_blur_dist0)), float(HF(U_blur_dist0 + 1)), float(HF(U_blur_dist0 + 2)));
        float3 D1 = float3(float(HF(U_blur_dist0 + 1)), float(HF(U_blur_dist0 + 2)), float(HF(U_blur_dist0 + 3)));
        half3 Ak = half3(HF(U_blur_alpha0 + 1), HF(U_blur_alpha0 + 2), HF(U_blur_alpha0 + 3));
        half alpha0 = HF(U_blur_alpha0);
        float3 iD = 1.0 / (D1 - D0);
        float3 bD = -D0 / (D1 - D0);
        half r;
        float2 uvI = uv;
        if (R) {
            half offI = bevel_h(half(F(U_inner_refraction_amount)), half(F(U_inner_refraction_inv_height)), negd);
            half dI = offI + d;
            half3 seg = half3(saturate(fma(float3(float(dI)), iD, bD)));
            half3 sk = Ak * seg;
            r = half(F(U_blur_radius) * float(alpha0 - ((sk.x + sk.y) + sk.z)));
            uvI = E ? displaced_uv_half(offI, N, uv) : displaced_uv(offI, N, uv);
        } else {
            r = alpha0 * half(F(U_blur_radius));
        }
        half4 c;
        half aberr = HF(U_aberration_amount);
        if (R && E && aberr != 0.0h) {
            float2 a = float2(H2(U_aberration_dir));
            float2 r1 = float2(dot(dm.xy, a), a.x * dm.y - a.y * dm.x);
            float2 r2 = float2(dot(dm.zw, a), a.x * dm.w - a.y * dm.z);
            float2 V = float2(dot(r2, n), dot(r1, n)) * shape_disp_scale(U);
            half xa = half(float(negd) - F(U_aberration_offset));
            half offA = bevel_h(aberr, half(F(U_inv_aberration_height)), xa);
            c = aberrate_texture_h(tex, uvI, float(offA) * V, r, texel4);
        } else {
            c = tex.sample(sLinear, R ? uvI : uv, level(float(lod_for_radius_h(r))));
            c = half4(flush_h(c.rgb), c.a);
        }
        half3 base = c.rgb / max(c.a, EPS_H);
        half4 Cc = half4(base, 1.0h);

        if (C && F(U_blur_fill_enabled) > 0.5) {
            half l = lod_for_radius_h(HF(U_blur_fill_blur_radius));
            half2 o = (R && E) ? half2(l) * texel4 : half2(l * 0.25h) / sizeH;
            half4 f0 = tex.sample(sLinear, float2(float(o.x), float(-o.y)) + uv, level(float(l)));
            half4 f1 = tex.sample(sLinear, float2(float(-o.x), float(o.y)) + uv, level(float(l)));
            half4 f = (f1 + f0) * 0.5h;
            half3 Fb = unpremul_flush_h(f);
            half dk = HF(U_blur_fill_darken_opacity), lt = HF(U_blur_fill_lighten_opacity);
            half3 t = (half3(lt) * max(base, Fb) + half3(dk) * min(base, Fb)) + half3(1.0h - (dk + lt)) * base;
            Cc = half4(mix(t, Fb, half3(HF(U_blur_fill_normal_opacity))), 1.0h);
        }
        half refrOp = HF(U_refraction_opacity);
        if (R && refrOp > 0.0h) {
            half offO = bevel_h(half(F(U_outer_refraction_amount)), half(F(U_outer_refraction_inv_height)), negd);
            half3 segO = half3(saturate(fma(float3(float(offO + d)), iD, bD)));
            half3 sk = segO * Ak;
            half rO = half(F(U_blur_radius) * float(alpha0 - ((sk.x + sk.y) + sk.z)));
            float2 pO = displaced_uv(offO, N, uv);
            half4 R4 = tex.sample(sLinear, pO, level(float(lod_for_radius_h(rO))));
            R4 = half4(flush_h(R4.rgb), R4.a);
            float t0 = F(U_refraction_threshold0), t1 = F(U_refraction_threshold1);
            float tt = saturate(fma(float(d), 1.0 / (t1 - t0), -t0 / (t1 - t0)));
            Cc = mix(Cc, R4, half4(refrOp * half(tt)));
        }
        half faceOp = HF(U_face_opacity);
        if (faceOp > 0.0h) {
            Cc.rgb = mix(Cc.rgb, face_matrix_h(Cc.rgb, U), half3(faceOp));
        }
        if (E) {
            half offB = bevel_h(half(F(U_edge_bleed_amount)), half(F(U_edge_bleed_inv_height)), negd);
            float2 pB = displaced_uv(offB, N, uv);
            half4 Bs = tex.sample(sLinear, pB, level(float(lod_for_radius_h(half(F(U_edge_bleed_blur_radius))))));
            half3 B = unpremul_flush_h(Bs);
            half4 b0 = HM(U_bleed_cm0), b1 = HM(U_bleed_cm0 + 4), b2 = HM(U_bleed_cm0 + 8);
            half3 Bc = half3(dot(B, b0.xyz), dot(B, b1.xyz), dot(B, b2.xyz)) + half3(b0.w, b1.w, b2.w);
            float e0 = float(HF(U_edge_bleed_dist0)), e1 = float(HF(U_edge_bleed_dist1));
            half t = half(saturate(fma(float(d), 1.0 / (e1 - e0), -e0 / (e1 - e0))));
            half L = saturate(dot(Cc.rgb, half3(0.2125h, 0.7154h, 0.0721h)));
            half2 bd = H2(U_bleed_darken);
            half k = bd.x * L + bd.y;
            k = (k * k) * t;
            Cc.rgb = mix(Cc.rgb, Bc, half3((k * k) * HF(U_edge_bleed_opacity)));
        }
        body = Cc;
    }

    half4 col = mix(shadowLayer, body, half4(alpha));
    col = col * (1.0h - ring) + half4(0.0h, 0.0h, 0.0h, ring);

    if (hl > EPS_H) {
        half a = col.a;
        float af = float(a);
        half3 rgb = col.rgb;
        half4 src = 0.0h;
        if (a < 1.0h) {
            half4 s0 = tex.sample(sLinear, uv, level(0.0));
            half3 s = unpremul_flush_h(s0);
            src = half4(s, 1.0h);
            half3 sp = s;
            half faceOp = HF(U_face_opacity);
            if (faceOp > 0.0h) {
                half3 f = face_matrix_h(s, U);
                if (F(U_wants_highlight_bias_correction) > 0.5)
                    f = (HF(U_key_fill_highlight_color_bias) < 0.0h) ? min(f, s) : max(f, s);
                sp = mix(s, f, half3(faceOp * hl));
            }
            rgb = sp * (1.0h - a) + rgb;
        }
        half bias = HF(U_key_fill_highlight_color_bias) * hl;
        half3 cc = fma(half3(bias), fma(half3(-2.0h), rgb, half3(3.0h)), half3(1.0h)) * rgb;
        half ext = half(F(U_highlight_extension)) * hl;
        half na = half((1.0 - af) * float(ext) + af);
        col = half4(cc - half3(1.0h - na) * src.rgb, na);
    }
    half hold = HF(U_holding_tone_opacity);
    if (hold > 0.0h) {
        half t = 1.0h - saturate((d - HF(U_sdr_shadow_dist0)) * HF(U_sdr_shadow_inv));
        half sa = saturate(col.a);
        half4 h = half4(((half(F(U_sdr_white_value)) * col.rgb) * sa) / max(col.a, EPS_H), sa);
        col = mix(col, h, half4(t * hold));
    }
    float cl = F(U_clamp_limit);
    if (cl > 0.0) {
        half clh = half(cl);
        half3 v = col.rgb / max(col.a, EPS_H);
        if (F(U_preserve_hue) > 0.5) {
            half m = max(max(v.r, v.g), v.b);
            if (m > clh) v = half3(clh / m) * v;
        } else {
            v = clamp(v, half3(-0.75h), half3(clh));
        }
        col.rgb = v * col.a;
    }
    col.rgb = half(F(U_edr_scale)) * col.rgb;
    return col;
}

fragment half4 glass_frag_sdf(VOut in [[stage_in]], texture2d<half> tex [[texture(0)]], constant float* U [[buffer(1)]],
                         texture2d<half> sdfTex [[texture(7)]], constant float* Q [[buffer(7)]]) {
    if (sdfTex.get_width() > 1 && !sdf_tex_covers(lg_pt(in.position, U), Q)) discard_fragment();
    const bool C = F(U_flag_c) > 0.5, R = F(U_flag_r) > 0.5, E = F(U_flag_e) > 0.5;
    float2 pt = lg_pt(in.position, U);
    float2 uv = (pt - F2(U_capture_origin)) * F(U_points_to_texels) / float2(tex.get_width(0), tex.get_height(0));

    int mode = int(F(U_sdf_arg + 2));
    half alpha = 0.0h, d = 0.0h, fw = EPS_H;
    float2 n = 0.0;
    if (mode > -1) {
        half4 s = scene_sdf_h(pt, false, U, sdfTex, Q);
        d = s.x;
        n = float2(s.yz);
        fw = max(fwidth(d), EPS_H);
        alpha = s.w * half(saturate(float(-d / fw) + 0.5));
    }
    half2 shSdf = 0.0h, ringSdf = 0.0h;
    if (alpha < 1.0h) shSdf = scene_sdf_h(pt + F2(U_shadow_offset), true, U, sdfTex, Q).xw;
    half ringOp = C ? HF(U_ring_shadow_opacity) : 0.0h;
    half ringMask = HF(U_ring_shadow_mask);
    if (ringOp > 0.0h && (alpha > 0.0h || ringMask < 1.0h))
        ringSdf = scene_sdf_h(pt + float2(H2(U_ring_shadow_offset)), true, U, sdfTex, Q).xw;
    half hasShape = mode > -1 ? 1.0h : 0.0h;

    float4 dm = F4(U_displacement_mat);
    half2 N = half2(half(dot(n, dm.xy)), half(dot(n, dm.zw)));
    if (F(U_shape_xform + 2) > 0.0) N = half2(float2(N) * shape_disp_scale(U));
    half2 sizeH = half2(half(tex.get_width(0)), half(tex.get_height(0)));
    half2 texel4 = half2(0.25h) / sizeH;
    const bool stroke = F(U_stroke_mode) > 0.5;

    half hl = 0.0h;
    half kh = HF(U_key_fill_highlight_height);
    if (C && kh > 0.0h) {
        half eo = HF(U_key_fill_highlight_effect_offset) + d;
        half neo = -eo;
        half hw = fw * 0.5h;
        bool skip = (eo >= hw) || (!stroke ? (kh + hw <= neo) : (alpha >= 1.0h));
        if (!skip && hasShape != 0.0h) {
            half ifw = 1.0h / fw;
            half f = 1.0h, gate;
            if (!stroke) {
                half t = 1.0h - saturate(neo / kh);
                f = mix(t != 0.0h ? 1.0h : 0.0h, t, 0.75h);
                gate = saturate(fma(eo + kh, ifw, 0.5h));
            } else {
                gate = 1.0h - alpha;
            }
            half m = ((f * hasShape) * gate) * saturate(fma(neo, ifw, 0.5h));
            half sp = HF(U_key_fill_highlight_spread);
            half isp = 1.0h / max(1.0h - sp, EPS_H);
            half dd = dot(H2(U_key_fill_highlight_dir), half2(n));
            half2 v = saturate((half2(dd, -dd) - half2(sp)) * half2(isp)) * half2(m);
            v = v / max(half2(HF(U_key_fill_highlight_amount)) * (1.0h - v) + 1.0h, half2(EPS_H));
            hl = v.x + v.y;
        }
    }

    half ring = 0.0h;
    if (ringOp > 0.0h && (alpha > 0.0h || ringMask < 1.0h)) {
        half ir = 1.0h / max(HF(U_ring_shadow_radius), EPS_H);
        half a = ir * ringSdf.x;
        half b = a + HF(U_ring_shadow_stroke_width) * ir;
        half g = saturate(gauss_cdf_h(a, half(0.1767578125)) - gauss_cdf_h(b, half(0.1767578125)));
        ring = ((ringOp * ringSdf.y) * g) * mix(1.0h, alpha, ringMask);
    }

    half4 shadowLayer = 0.0h;
    if (alpha < 1.0h) {
        half sx = half(F(U_shadow_inv_radius) * float(shSdf.x));
        half sh = (gauss_cdf_h(sx, 0.25h) * shSdf.y) * HF(U_shadow_opacity);
        if (alpha == 0.0h && sh < EPS_H && hl < EPS_H && ring < EPS_H) discard_fragment();
        half4 c0 = HM(U_shadow_cm0), c1 = HM(U_shadow_cm0 + 4), c2 = HM(U_shadow_cm0 + 8);
        half4 sc;
        if (E && F(U_shadow_contribution) > EPS_HF) {
            half off = bevel_h(half(F(U_shadow_amount)), half(F(U_shadow_inv_height)), -(HF(U_shadow_dist_offset) + d));
            float2 p = displaced_uv(off, N, uv);
            half lod = lod_for_radius_h(half(F(U_shadow_blur_radius)));
            half4 c = tex.sample(sLinear, p, level(float(lod)));
            half3 x = unpremul_flush_h(c);
            half k = half(F(U_shadow_contribution));
            sc.rgb = half3(dot(x, c0.xyz), dot(x, c1.xyz), dot(x, c2.xyz)) * k + half3(c0.w, c1.w, c2.w);
            sc.a = mix(half(F(U_shadow_face_opacity)), 1.0h, k);
        } else {
            sc = half4(c0.w, c1.w, c2.w, half(F(U_shadow_face_opacity)));
        }
        shadowLayer = sc * sh;
    }

    half4 body = 0.0h;
    if (alpha > 0.0h) {
        half negd = -d;
        float3 D0 = float3(float(HF(U_blur_dist0)), float(HF(U_blur_dist0 + 1)), float(HF(U_blur_dist0 + 2)));
        float3 D1 = float3(float(HF(U_blur_dist0 + 1)), float(HF(U_blur_dist0 + 2)), float(HF(U_blur_dist0 + 3)));
        half3 Ak = half3(HF(U_blur_alpha0 + 1), HF(U_blur_alpha0 + 2), HF(U_blur_alpha0 + 3));
        half alpha0 = HF(U_blur_alpha0);
        float3 iD = 1.0 / (D1 - D0);
        float3 bD = -D0 / (D1 - D0);
        half r;
        float2 uvI = uv;
        if (R) {
            half offI = bevel_h(half(F(U_inner_refraction_amount)), half(F(U_inner_refraction_inv_height)), negd);
            half dI = offI + d;
            half3 seg = half3(saturate(fma(float3(float(dI)), iD, bD)));
            half3 sk = Ak * seg;
            r = half(F(U_blur_radius) * float(alpha0 - ((sk.x + sk.y) + sk.z)));
            uvI = E ? displaced_uv_half(offI, N, uv) : displaced_uv(offI, N, uv);
        } else {
            r = alpha0 * half(F(U_blur_radius));
        }
        half4 c;
        half aberr = HF(U_aberration_amount);
        if (R && E && aberr != 0.0h) {
            float2 a = float2(H2(U_aberration_dir));
            float2 r1 = float2(dot(dm.xy, a), a.x * dm.y - a.y * dm.x);
            float2 r2 = float2(dot(dm.zw, a), a.x * dm.w - a.y * dm.z);
            float2 V = float2(dot(r2, n), dot(r1, n)) * shape_disp_scale(U);
            half xa = half(float(negd) - F(U_aberration_offset));
            half offA = bevel_h(aberr, half(F(U_inv_aberration_height)), xa);
            c = aberrate_texture_h(tex, uvI, float(offA) * V, r, texel4);
        } else {
            c = tex.sample(sLinear, R ? uvI : uv, level(float(lod_for_radius_h(r))));
            c = half4(flush_h(c.rgb), c.a);
        }
        half3 base = c.rgb / max(c.a, EPS_H);
        half4 Cc = half4(base, 1.0h);

        if (C && F(U_blur_fill_enabled) > 0.5) {
            half l = lod_for_radius_h(HF(U_blur_fill_blur_radius));
            half2 o = (R && E) ? half2(l) * texel4 : half2(l * 0.25h) / sizeH;
            half4 f0 = tex.sample(sLinear, float2(float(o.x), float(-o.y)) + uv, level(float(l)));
            half4 f1 = tex.sample(sLinear, float2(float(-o.x), float(o.y)) + uv, level(float(l)));
            half4 f = (f1 + f0) * 0.5h;
            half3 Fb = unpremul_flush_h(f);
            half dk = HF(U_blur_fill_darken_opacity), lt = HF(U_blur_fill_lighten_opacity);
            half3 t = (half3(lt) * max(base, Fb) + half3(dk) * min(base, Fb)) + half3(1.0h - (dk + lt)) * base;
            Cc = half4(mix(t, Fb, half3(HF(U_blur_fill_normal_opacity))), 1.0h);
        }
        half refrOp = HF(U_refraction_opacity);
        if (R && refrOp > 0.0h) {
            half offO = bevel_h(half(F(U_outer_refraction_amount)), half(F(U_outer_refraction_inv_height)), negd);
            half3 segO = half3(saturate(fma(float3(float(offO + d)), iD, bD)));
            half3 sk = segO * Ak;
            half rO = half(F(U_blur_radius) * float(alpha0 - ((sk.x + sk.y) + sk.z)));
            float2 pO = displaced_uv(offO, N, uv);
            half4 R4 = tex.sample(sLinear, pO, level(float(lod_for_radius_h(rO))));
            R4 = half4(flush_h(R4.rgb), R4.a);
            float t0 = F(U_refraction_threshold0), t1 = F(U_refraction_threshold1);
            float tt = saturate(fma(float(d), 1.0 / (t1 - t0), -t0 / (t1 - t0)));
            Cc = mix(Cc, R4, half4(refrOp * half(tt)));
        }
        half faceOp = HF(U_face_opacity);
        if (faceOp > 0.0h) {
            Cc.rgb = mix(Cc.rgb, face_matrix_h(Cc.rgb, U), half3(faceOp));
        }
        if (E) {
            half offB = bevel_h(half(F(U_edge_bleed_amount)), half(F(U_edge_bleed_inv_height)), negd);
            float2 pB = displaced_uv(offB, N, uv);
            half4 Bs = tex.sample(sLinear, pB, level(float(lod_for_radius_h(half(F(U_edge_bleed_blur_radius))))));
            half3 B = unpremul_flush_h(Bs);
            half4 b0 = HM(U_bleed_cm0), b1 = HM(U_bleed_cm0 + 4), b2 = HM(U_bleed_cm0 + 8);
            half3 Bc = half3(dot(B, b0.xyz), dot(B, b1.xyz), dot(B, b2.xyz)) + half3(b0.w, b1.w, b2.w);
            float e0 = float(HF(U_edge_bleed_dist0)), e1 = float(HF(U_edge_bleed_dist1));
            half t = half(saturate(fma(float(d), 1.0 / (e1 - e0), -e0 / (e1 - e0))));
            half L = saturate(dot(Cc.rgb, half3(0.2125h, 0.7154h, 0.0721h)));
            half2 bd = H2(U_bleed_darken);
            half k = bd.x * L + bd.y;
            k = (k * k) * t;
            Cc.rgb = mix(Cc.rgb, Bc, half3((k * k) * HF(U_edge_bleed_opacity)));
        }
        body = Cc;
    }

    half4 col = mix(shadowLayer, body, half4(alpha));
    col = col * (1.0h - ring) + half4(0.0h, 0.0h, 0.0h, ring);

    if (hl > EPS_H) {
        half a = col.a;
        float af = float(a);
        half3 rgb = col.rgb;
        half4 src = 0.0h;
        if (a < 1.0h) {
            half4 s0 = tex.sample(sLinear, uv, level(0.0));
            half3 s = unpremul_flush_h(s0);
            src = half4(s, 1.0h);
            half3 sp = s;
            half faceOp = HF(U_face_opacity);
            if (faceOp > 0.0h) {
                half3 f = face_matrix_h(s, U);
                if (F(U_wants_highlight_bias_correction) > 0.5)
                    f = (HF(U_key_fill_highlight_color_bias) < 0.0h) ? min(f, s) : max(f, s);
                sp = mix(s, f, half3(faceOp * hl));
            }
            rgb = sp * (1.0h - a) + rgb;
        }
        half bias = HF(U_key_fill_highlight_color_bias) * hl;
        half3 cc = fma(half3(bias), fma(half3(-2.0h), rgb, half3(3.0h)), half3(1.0h)) * rgb;
        half ext = half(F(U_highlight_extension)) * hl;
        half na = half((1.0 - af) * float(ext) + af);
        col = half4(cc - half3(1.0h - na) * src.rgb, na);
    }
    half hold = HF(U_holding_tone_opacity);
    if (hold > 0.0h) {
        half t = 1.0h - saturate((d - HF(U_sdr_shadow_dist0)) * HF(U_sdr_shadow_inv));
        half sa = saturate(col.a);
        half4 h = half4(((half(F(U_sdr_white_value)) * col.rgb) * sa) / max(col.a, EPS_H), sa);
        col = mix(col, h, half4(t * hold));
    }
    float cl = F(U_clamp_limit);
    if (cl > 0.0) {
        half clh = half(cl);
        half3 v = col.rgb / max(col.a, EPS_H);
        if (F(U_preserve_hue) > 0.5) {
            half m = max(max(v.r, v.g), v.b);
            if (m > clh) v = half3(clh / m) * v;
        } else {
            v = clamp(v, half3(-0.75h), half3(clh));
        }
        col.rgb = v * col.a;
    }
    col.rgb = half(F(U_edr_scale)) * col.rgb;
    return col;
}

struct GCOut {
    float4 position [[position]];
    float2 pt;
    float4 org [[flat]];
};

vertex GCOut gc_vert(uint vid [[vertex_id]], constant float* C [[buffer(1)]]) {
    float2 c = float2((vid & 1) ? 1.0 : 0.0, (vid & 2) ? 1.0 : 0.0);
    GCOut o;
    o.position = float4(c.x * 2.0 - 1.0, 1.0 - c.y * 2.0, 0.0, 1.0);
    o.pt = c * float2(C[0], C[1]);
    o.org = float4(C[2], C[3], C[4], 0.0);
    return o;
}

static float2 gc_pt(GCOut in) { return (in.position.xy + in.org.xy) / in.org.z; }

static float gc_rrect(float2 p, float4 r, float rad, thread float2& n) {
    float2 h = 0.5 * r.zw;
    float2 c = r.xy + h;
    float rr = min(rad, min(h.x, h.y));
    float2 dp = p - c;
    float2 q = abs(dp) - (h - rr);
    float2 qm = max(q, float2(0.0));
    float L = length(qm);
    float d = L + min(max(q.x, q.y), 0.0) - rr;
    float2 sg = float2(dp.x >= 0.0 ? 1.0 : -1.0, dp.y >= 0.0 ? 1.0 : -1.0);
    if (L > 0.0) n = qm / L * sg;
    else n = (q.x > q.y) ? float2(sg.x, 0.0) : float2(0.0, sg.y);
    return d;
}

static float gc_cov(float d, float scale) { return saturate(0.5 - d * scale); }

static float gc_squircle(float2 pt, float4 r, float rad) {
    float2 h = r.zw * 0.5;
    float rr = min(max(0.01, rad), min(h.x, h.y));
    float2 sm = saturate((-1.528665 + h / rr) * -1.8915572);
    return compute_sdf_with_mode(pt - (r.xy + h), 4, float4(h, 4.0, 0.0), float4(1.0, 0.0, 0.0, 1.0), float4(sm, rr, 0.0)).x;
}
static float gc_shape(float2 pt, float4 r, float rad, bool cont, thread float2& n) {
    return cont ? gc_squircle(pt, r, rad) : gc_rrect(pt, r, rad, n);
}

static float gc_erf(float x) {
    float s = x < 0.0 ? -1.0 : 1.0;
    float a = abs(x);
    float t = 1.0 / (1.0 + 0.3275911 * a);
    float y = 1.0 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-a * a);
    return s * y;
}

static float gc_box_shadow(float2 p, float2 c, float h, float sg) {
    float k = 1.0 / (sg * 1.41421356);
    float2 u = p - c;
    float fx = 0.5 * (gc_erf((u.x + h) * k) - gc_erf((u.x - h) * k));
    float fy = 0.5 * (gc_erf((u.y + h) * k) - gc_erf((u.y - h) * k));
    return fx * fy;
}

constant uchar gc_noise_a[1024] = {\#(MetalGlassGlowTables.list(MetalGlassGlowTables.noise))};

constant int4 gc_shadow_d[6] = {int4(0, 75, 21, 53), int4(5625, 60, 17, 42), int4(9225, 53, 15, 37), int4(12034, 49, 14, 34), int4(14435, 64, 18, 45), int4(18531, 57, 16, 40)};
constant uchar gc_shadow_a[21780] = {\#(MetalGlassGlowTables.list(MetalGlassGlowTables.shadowTexels))};
static float gc_shadow_tex(int t, int i, int j) {
    int4 d = gc_shadow_d[t];
    int cx = i + d.z, ry = d.w - j;
    return (cx < 0 || cx >= d.y || ry < 0 || ry >= d.y) ? 0.0 : float(gc_shadow_a[d.x + ry * d.y + cx]);
}

static float4 gc_q16(float4 x) {
    float4 a = abs(x);
    float4 e = floor(log2(max(a, float4(6.103515625e-05))));
    float4 st = exp2(e - 10.0);
    float4 r = rint(x / st) * st;
    return select(r, x, a == 0.0);
}
static float gc_q16(float x) { return gc_q16(float4(x)).x; }

static half4 gc_sover_h(half4 dst, half4 c) {
    float ia = gc_q16(1.0 - float(c.a));
    float4 t = gc_q16(float4(dst) * ia);
    return half4(gc_q16(t + float4(c)));
}

static half4 gc_vibrant_src_p(half srcA, float4 dstf, constant float* M, float clampv) {
    half4 dst = half4(dstf);
    half3 x = dst.rgb / max(dst.a, half(0.00010001659393310547));
    half4 c0 = half4(half(M[0]), half(M[5]), half(M[10]), half(M[15]));
    half4 c1 = half4(half(M[1]), half(M[6]), half(M[11]), half(M[16]));
    half4 c2 = half4(half(M[2]), half(M[7]), half(M[12]), half(M[17]));
    half4 c3 = half4(half(M[3]), half(M[8]), half(M[13]), half(M[18]));
    half4 bb = half4(half(M[4]), half(M[9]), half(M[14]), half(M[19]));
    half4 v = x.r * c0 + x.g * c1 + x.b * c2 + c3 * dst.a + bb;
    half a = saturate(v.a);
    half4 c = half4(v.rgb * a, a) * srcA;
    if (clampv > 0.0) {
        half3 u = c.rgb / max(c.a, half(0.00010001659393310547));
        u = clamp(u, half3(-0.75h), half3(half(clampv)));
        c.rgb = u * c.a;
    }
    return c;
}
static half4 gc_sover_p(half4 dst, half4 c) { return dst * (1.0h - c.a) + c; }
static half4 gc_vibrant_src_h(half srcA, float4 dstf, constant float* M, float clampv) {
    float4 dst = float4(half4(dstf));
    float3 x = gc_q16(float4(dst.rgb / max(dst.a, 0.00010001659393310547), 0.0)).xyz;
    float4 c0 = float4(half4(half(M[0]), half(M[5]), half(M[10]), half(M[15])));
    float4 c1 = float4(half4(half(M[1]), half(M[6]), half(M[11]), half(M[16])));
    float4 c2 = float4(half4(half(M[2]), half(M[7]), half(M[12]), half(M[17])));
    float4 c3 = float4(half4(half(M[3]), half(M[8]), half(M[13]), half(M[18])));
    float4 bb = float4(half4(half(M[4]), half(M[9]), half(M[14]), half(M[19])));
    float4 v = gc_q16(x.r * c0);
    v = gc_q16(fma(float4(x.g), c1, v));
    v = gc_q16(fma(float4(x.b), c2, v));
    v = gc_q16(fma(c3, float4(dst.a), v));
    v = gc_q16(v + bb);
    float a = saturate(v.a);
    float4 c = gc_q16(float4(gc_q16(float4(v.rgb * a, 0.0)).xyz, a) * float(srcA));
    if (clampv > 0.0) {
        float3 u = gc_q16(float4(c.rgb / max(c.a, 0.00010001659393310547), 0.0)).xyz;
        u = clamp(u, float3(-0.75), float3(float(half(clampv))));
        c.rgb = gc_q16(float4(u * c.a, 0.0)).xyz;
    }
    return half4(c);
}

static float4 gc_vibrant(GCOut in, float4 dst, constant float* P, texture2d<float> mask);

fragment half4 gc_vibrant_frag(GCOut in [[stage_in]], half4 dst [[color(0)]], constant float* P [[buffer(2)]],
                               texture2d<float> mask [[texture(0)]]) {
    return half4(gc_vibrant(in, float4(dst), P, mask));
}

fragment half4 gc_vibrant_frag_tex(GCOut in [[stage_in]], constant float* P [[buffer(2)]], texture2d<float> mask [[texture(0)]],
                                   texture2d<half> fbIn [[texture(6)]]) {
    return half4(gc_vibrant(in, float4(fbIn.read(uint2(in.position.xy))), P, mask));
}

fragment float4 gc_vibrant_off_frag(GCOut in [[stage_in]], constant float* P [[buffer(2)]], texture2d<float> mask [[texture(0)]],
                                    texture2d<float> backdrop [[texture(1)]]) {
    return gc_vibrant(in, backdrop.read(uint2(in.position.xy)), P, mask);
}

fragment float4 gc_soften_frag(GCOut in [[stage_in]], constant float* B [[buffer(2)]], texture2d<float> src [[texture(0)]]) {
    float2 p = in.position.xy, step = float2(B[4], B[5]);
    float2 low = max(float2(B[0], B[1]), 0.0), high = min(float2(B[2], B[3]), float2(src.get_width(), src.get_height()));
    if (any(p < low) || any(p >= high)) return src.read(uint2(p));
    int reach = int(ceil(B[6] * 3.0));
    float4 sum = float4(0.0);
    float total = 0.0;
    for (int i = -reach; i <= reach; ++i) {
        float2 q = p + step * float(i);
        if (any(q < low) || any(q >= high)) continue;
        float w = exp(-float(i * i) / (2.0 * B[6] * B[6]));
        sum += src.read(uint2(q)) * w;
        total += w;
    }
    return sum / total;
}

fragment half4 gc_group_frag(GCOut in [[stage_in]], half4 dst [[color(0)]], constant float* X [[buffer(2)]],
                             texture2d<half> src [[texture(0)]]) {
    half4 c = src.read(uint2(in.position.xy)) * half(X[0]);
    return dst * (1.0h - c.a) + c;
}

fragment half4 gc_group_frag_tex(GCOut in [[stage_in]], constant float* X [[buffer(2)]], texture2d<half> src [[texture(0)]],
                                 texture2d<half> fbIn [[texture(6)]]) {
    half4 c = src.read(uint2(in.position.xy)) * half(X[0]);
    half4 dst = fbIn.read(uint2(in.position.xy));
    return dst * (1.0h - c.a) + c;
}

fragment half4 gc_over_p_frag(GCOut in [[stage_in]], constant float* X [[buffer(2)]], texture2d<half> src [[texture(0)]]) {
    return src.read(uint2(in.position.xy)) * half(X[0]);
}

fragment half4 gc_over_frag(GCOut in [[stage_in]], texture2d<half> src [[texture(0)]]) {
    return src.read(uint2(in.position.xy));
}

static float4 gc_vibrant(GCOut in, float4 dst, constant float* P, texture2d<float> mask) {
    constexpr sampler sm(coord::normalized, address::clamp_to_zero, filter::linear);
    float s = P[22];
    float2 n;
    bool off = P[69] > 0.5;
    float cov = P[21];
    float clipc = 1.0;
    bool cont = P[46] > 0.5;
    if (P[29] > 0.5) cov *= gc_cov(gc_shape(gc_pt(in), float4(P[24], P[25], P[26], P[27]), P[28], cont, n), s);
    if (P[36] > 0.5) {
        float2 uv = (gc_pt(in) - float2(P[32], P[33])) / float2(P[34], P[35]);
        cov *= mask.sample(sm, uv).r;
    }
    if (P[45] > 0.5) clipc = gc_cov(gc_shape(gc_pt(in), float4(P[40], P[41], P[42], P[43]), P[44], cont, n), s);
    if (!off) cov *= clipc;
    if (P[53] > 0.5) cov *= 1.0 - gc_cov(gc_shape(gc_pt(in), float4(P[48], P[49], P[50], P[51]), P[52], cont, n), s);
    if (P[56] > 0.5) {
        float sh;
        if (P[70] > 0.0) {
            float pitch = P[70], rt = P[59] / pitch;
            float sg = 0.9153 * rt + 0.1518, k = 1.0 / (sg * 1.41421356), R = 3.05 * sg;
            float2 uv = float2(gc_pt(in).x - (P[57] - P[59]), gc_pt(in).y - (P[58] - P[59])) / pitch - 0.5;
            float2 i0 = floor(uv), fr = uv - i0;
            float2 t0 = i0 + 0.5, t1 = t0 + 1.0;
            float4 tt = float4(t0.x, t1.x, t0.y, t1.y);
            float4 f;
            for (int q = 0; q < 4; ++q) {
                float t = tt[q];
                f[q] = (t + R < 0.0 || t - 2.0 * rt > R) ? 0.0 : 0.5 * (gc_erf(min(t, R) * k) - gc_erf(max(t - 2.0 * rt, -R) * k));
            }
            float A = 0.7783 * 255.0;
            float t00 = rint(A * f.x * f.z), t10 = rint(A * f.y * f.z), t01 = rint(A * f.x * f.w), t11 = rint(A * f.y * f.w);
            if (P[73] > 0.5) {
                int t = int(P[73]) - 1, ix = int(i0.x), iy = int(i0.y);
                t00 = gc_shadow_tex(t, ix, iy); t10 = gc_shadow_tex(t, ix + 1, iy);
                t01 = gc_shadow_tex(t, ix, iy + 1); t11 = gc_shadow_tex(t, ix + 1, iy + 1);
            }
            sh = mix(mix(t00, t10, fr.x), mix(t01, t11, fr.x), fr.y) / 255.0;
        } else {
            sh = P[61] * gc_box_shadow(gc_pt(in), float2(P[57], P[58]), P[59], P[60]);
            if (off) sh = rint(sh * 255.0) / 255.0;
        }
        cov *= sh;
    }
    if (cov <= 0.0 || clipc <= 0.0) return P[47] > 1.5 ? float4(0.0) : dst;
    float dn = 0.0;
    bool dith = false;
    if (P[63] > 0.5) {
        float2 px = floor(gc_pt(in) * s);
        float yu = P[68] - 1.0 - px.y;
        if (px.x >= P[64] && px.x < P[66] && yu >= P[65] && yu < P[67]) {
            uint ix = uint(px.x - P[64]) & 31u, iy = uint(yu - P[65]) & 31u;
            dn = float(gc_noise_a[iy * 32u + ix]) / 255.0 - 0.5;
            dith = true;
        }
    }
    if (off) {
        float a = cov;
        if (dith && a > 0.0 && a < 1.0) a = saturate(a + dn * P[71]);
        if (P[47] > 0.5) {
            half4 ch = (int(P[72]) & 1) ? gc_vibrant_src_h(half(a), dst, P, P[20]) : gc_vibrant_src_p(half(a), dst, P, P[20]);
            if (P[69] > 1.5) return mix(dst, float4(half4(dst) * (1.0h - ch.a) + ch), clipc);
            half4 c = half4(rint(saturate(float4(ch)) * 255.0) / 255.0) * half(clipc);
            if (P[47] > 1.5) return float4(c);
            return float4(half4(dst) * (1.0h - c.a) + c);
        }
        if (P[69] > 1.5) return mix(dst, vibrant_sover(a, dst, P, P[20], 0.0), clipc);
        float4 c = rint(saturate(vibrant_src(a, dst, P, P[20], 0.0)) * 255.0) / 255.0;
        return dst * (1.0 - clipc * c.a) + clipc * c;
    }
    if (P[62] > 0.5) {
        if (P[47] > 0.5) {
            bool q = int(P[72]) & 2, qs = int(P[72]) & 18;
            half4 c = half4(rint(saturate(float4(q ? gc_vibrant_src_h(half(cov), dst, P, P[20]) : gc_vibrant_src_p(half(cov), dst, P, P[20]))) * 255.0) / 255.0);
            return float4(qs ? gc_sover_h(half4(dst), c) : gc_sover_p(half4(dst), c));
        }
        float4 c = vibrant_src(cov, dst, P, P[20], 0.0);
        c = rint(saturate(c) * 255.0) / 255.0;
        return dst * (1.0 - c.a) + c;
    }
    if (P[47] > 0.5) {
        bool q = int(P[72]) & 4, qs = int(P[72]) & 12;
        half4 c = q ? gc_vibrant_src_h(half(cov), dst, P, P[20]) : gc_vibrant_src_p(half(cov), dst, P, P[20]);
        return float4(qs ? gc_sover_h(half4(dst), c) : gc_sover_p(half4(dst), c));
    }
    return vibrant_sover(cov, dst, P, P[20], 0.0);
}

fragment float4 gc_displace_frag(GCOut in [[stage_in]], float4 dst [[color(0)]], constant float* D [[buffer(2)]],
                                 texture2d<float> snap [[texture(0)]], texture2d<float> clip [[texture(1)]]) {
    constexpr sampler sm(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 n;
    float2 sc = D[12] > 0.0 ? float2(D[12], D[13]) : float2(1.0);
    float2 lp = D[12] > 0.0 ? float2(D[10], D[11]) + (gc_pt(in) - float2(D[10], D[11])) / sc : gc_pt(in);
    float d = gc_rrect(lp, float4(D[0], D[1], D[2], D[3]), D[4], n);
    float mask = gc_cov(d, D[7]);
    mask *= clip.read(uint2(in.position.xy)).a;
    if (mask <= 0.0) return dst;
    float h = saturate(-d / D[5]);
    float m = sqrt(saturate(1.0 - (1.0 - h) * (1.0 - h)));
    float2 v = n * (1.0 - m) * sc;
    constexpr sampler sp(coord::pixel, address::clamp_to_edge, filter::linear);
    float4 c = snap.sample(sp, lg_sub_origin((gc_pt(in) + D[6] * v) * in.org.z, in.org.xy));
    return mix(dst, c, mask);
}

fragment float4 gc_displace_native_frag(GCOut in [[stage_in]], float4 dst [[color(0)]], constant float* D [[buffer(2)]],
                                        constant float* U [[buffer(3)]], texture2d<float> snap [[texture(0)]],
                                        texture2d<float> clip [[texture(1)]]) {
    float2 px = in.position.xy + in.org.xy;
    half4 s = scene_sdf_h(gc_pt(in) / D[6], false, U);
    float e = float(-s.x);
    float fw = max(fwidth(e), 0.0001);
    bool inside = px.x >= D[0] && px.x < D[2] && px.y >= D[1] && px.y < D[3];
    if (!inside) return dst;
    float cov = saturate(e / fw + 0.5) * float(s.w);
    if (e < -5.0) cov = 0.0;
    float H = D[4];
    float h = saturate(e / H);
    float m = sqrt(1.0 - (1.0 - h) * (1.0 - h));
    half2 v = half(1.0 - m) * s.yz;
    v = v * half(saturate((H - e) / fw + 0.5));
    half z = half(cov);
    if (float(z) < 0.003921569) return dst;
    v = half2(float2(v) * shape_disp_scale(U));
    constexpr sampler sl(coord::pixel, address::clamp_to_edge, filter::linear);
    half4 c = half4(snap.sample(sl, lg_sub_origin(px + D[5] * float2(v), in.org.xy))) * z;
    float4 c8 = rint(saturate(float4(c)) * 255.0) / 255.0;
    float k = clip.read(uint2(in.position.xy)).a;
    return dst * (1.0 - k * c8.a) + k * c8;
}

fragment float4 gc_clip_frag(VOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float* U [[buffer(1)]]) {
    float4 s = scene_sdf(lg_pt(in.position, U), false, U);
    float cov = saturate(0.5 - s.x / max(fwidth(s.x), 0.0001));
    return src.read(uint2(in.position.xy)) * cov;
}

fragment float4 gc_mix_frag(GCOut in [[stage_in]], float4 cur [[color(0)]], texture2d<float> before [[texture(0)]],
                            constant float* X [[buffer(2)]]) {
    float4 b = before.read(uint2(in.position.xy));
    return mix(b, cur, X[0]);
}
fragment float4 gc_displace_frag_tex(GCOut in [[stage_in]], texture2d<float> fbIn [[texture(6)]], constant float* D [[buffer(2)]],
                                 texture2d<float> snap [[texture(0)]], texture2d<float> clip [[texture(1)]]) {
    float4 dst = fbIn.read(uint2(in.position.xy));
    constexpr sampler sm(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 n;
    float2 sc = D[12] > 0.0 ? float2(D[12], D[13]) : float2(1.0);
    float2 lp = D[12] > 0.0 ? float2(D[10], D[11]) + (gc_pt(in) - float2(D[10], D[11])) / sc : gc_pt(in);
    float d = gc_rrect(lp, float4(D[0], D[1], D[2], D[3]), D[4], n);
    float mask = gc_cov(d, D[7]);
    mask *= clip.read(uint2(in.position.xy)).a;
    if (mask <= 0.0) return dst;
    float h = saturate(-d / D[5]);
    float m = sqrt(saturate(1.0 - (1.0 - h) * (1.0 - h)));
    float2 v = n * (1.0 - m) * sc;
    constexpr sampler sp(coord::pixel, address::clamp_to_edge, filter::linear);
    float4 c = snap.sample(sp, lg_sub_origin((gc_pt(in) + D[6] * v) * in.org.z, in.org.xy));
    return mix(dst, c, mask);
}

fragment float4 gc_displace_native_frag_tex(GCOut in [[stage_in]], texture2d<float> fbIn [[texture(6)]], constant float* D [[buffer(2)]],
                                        constant float* U [[buffer(3)]], texture2d<float> snap [[texture(0)]],
                                        texture2d<float> clip [[texture(1)]]) {
    float4 dst = fbIn.read(uint2(in.position.xy));
    float2 px = in.position.xy + in.org.xy;
    half4 s = scene_sdf_h(gc_pt(in) / D[6], false, U);
    float e = float(-s.x);
    float fw = max(fwidth(e), 0.0001);
    bool inside = px.x >= D[0] && px.x < D[2] && px.y >= D[1] && px.y < D[3];
    if (!inside) return dst;
    float cov = saturate(e / fw + 0.5) * float(s.w);
    if (e < -5.0) cov = 0.0;
    float H = D[4];
    float h = saturate(e / H);
    float m = sqrt(1.0 - (1.0 - h) * (1.0 - h));
    half2 v = half(1.0 - m) * s.yz;
    v = v * half(saturate((H - e) / fw + 0.5));
    half z = half(cov);
    if (float(z) < 0.003921569) return dst;
    v = half2(float2(v) * shape_disp_scale(U));
    constexpr sampler sl(coord::pixel, address::clamp_to_edge, filter::linear);
    half4 c = half4(snap.sample(sl, lg_sub_origin(px + D[5] * float2(v), in.org.xy))) * z;
    float4 c8 = rint(saturate(float4(c)) * 255.0) / 255.0;
    float k = clip.read(uint2(in.position.xy)).a;
    return dst * (1.0 - k * c8.a) + k * c8;
}

fragment float4 gc_mix_frag_tex(GCOut in [[stage_in]], texture2d<float> fbIn [[texture(6)]], texture2d<float> before [[texture(0)]],
                            constant float* X [[buffer(2)]]) {
    float4 cur = fbIn.read(uint2(in.position.xy));
    float4 b = before.read(uint2(in.position.xy));
    return mix(b, cur, X[0]);
}
#include <metal_stdlib>
using namespace metal;

struct SdfGenOut {
    float4 position [[position]];
    float2 uv;
};

vertex SdfGenOut sdf_gen_vert(uint vid [[vertex_id]]) {
    float2 c = float2((vid & 1) ? 1.0 : 0.0, (vid & 2) ? 1.0 : 0.0);
    SdfGenOut o;
    o.position = float4(c.x * 2.0 - 1.0, 1.0 - c.y * 2.0, 0.0, 1.0);
    o.uv = c;
    return o;
}

constexpr sampler sdfGenZero(coord::normalized, address::clamp_to_zero, filter::nearest);

static half sdf_gen_alpha(texture2d<half> mask, int2 p) {
    if (p.x < 0 || p.y < 0 || p.x >= int(mask.get_width()) || p.y >= int(mask.get_height())) return 0.0h;
    return mask.read(uint2(p)).a;
}

static uint2 sdf_gen_seed(texture2d<uint> seeds, int2 p) {
    if (p.x < 0 || p.y < 0 || p.x >= int(seeds.get_width()) || p.y >= int(seeds.get_height())) return uint2(0);
    return seeds.read(uint2(p)).xy;
}

fragment uint4 brim_init(SdfGenOut in [[stage_in]], texture2d<half> mask [[texture(0)]], constant half* u [[buffer(0)]]) {
    half c = mask.sample(sdfGenZero, in.uv).a;
    half l = mask.sample(sdfGenZero, in.uv, int2(-1, 0)).a;
    half r = mask.sample(sdfGenZero, in.uv, int2(1, 0)).a;
    half t = mask.sample(sdfGenZero, in.uv, int2(0, -1)).a;
    half b = mask.sample(sdfGenZero, in.uv, int2(0, 1)).a;
    half thr = u[0];
    bool edge = min(min(l, r), min(t, b)) <= thr && c > thr;
    return edge ? uint4(uint2(floor(in.position.xy)), 0, 0) : uint4(0);
}

fragment uint4 brim_jump(SdfGenOut in [[stage_in]], texture2d<uint> seeds [[texture(0)]], texture2d<half> mask [[texture(1)]],
                         constant half* u [[buffer(0)]]) {
    uint2 pos = uint2(floor(in.position.xy));
    int jump = int(uint(u[0]));
    int off = int(uint(u[1]));
    half thr = u[2];
    bool inside = mask.sample(sdfGenZero, in.uv).a > thr;
    half best = INFINITY;
    uint2 seed = pos;
    for (int i = -1; i < 2; ++i) {
        for (int j = -1; j < 2; ++j) {
            uint2 s = sdf_gen_seed(seeds, int2(pos) + int2(i, j) * jump);
            if (s.x == 0) continue;
            float2 dv = float2(pos) - float2(s);
            float L = sqrt(dot(dv, dv));
            float a = float(sdf_gen_alpha(mask, int2(s) - int2(off)));
            float cand = (inside ? a : 1.0 - a) + L;
            if (cand < float(best)) {
                seed = s;
                best = half(cand);
            }
        }
    }
    return isinf(best) ? uint4(0) : uint4(seed, 0, 0);
}

fragment half4 sdf_gen_field(SdfGenOut in [[stage_in]], texture2d<uint> seeds [[texture(0)]], texture2d<half> mask [[texture(1)]],
                             constant float4& u [[buffer(0)]]) {
    int2 pos = int2(in.position.xy);
    int off = int(u.y);
    uint2 s = sdf_gen_seed(seeds, pos);
    bool inside = u.x < float(sdf_gen_alpha(mask, pos - int2(off)));
    float2 dv = float2(pos) - float2(s);
    float L = sqrt(dot(dv, dv));
    float a = float(sdf_gen_alpha(mask, int2(s) - int2(off)));
    float d = ((inside ? -L : L) + 0.5 - a) * u.z + u.w;
    return half4(half(d), 0.0h, 0.0h, 1.0h);
}

fragment float4 sdf_gen_path(SdfGenOut in [[stage_in]], constant float2& u [[buffer(0)]], constant float4* s [[buffer(1)]]) {
    float2 p = in.position.xy * u.x;
    float best = INFINITY;
    int winding = 0;
    for (int i = 0; i < int(u.y); ++i) {
        float2 a = s[i].xy, e = s[i].zw - a, w = p - a;
        float2 q = w - saturate(dot(w, e) / max(dot(e, e), 1e-12)) * e;
        best = min(best, dot(q, q));
        bool below = a.y <= p.y, above = s[i].w > p.y;
        if (below == above) {
            float side = e.x * w.y - e.y * w.x;
            if (below && side > 0.0) ++winding;
            if (!below && side < 0.0) --winding;
        }
    }
    float d = sqrt(best);
    return float4(winding != 0 ? -d : d, 0.0, 0.0, 1.0);
}

fragment half4 sdf_gen_blur(SdfGenOut in [[stage_in]], texture2d<half> field [[texture(0)]], constant float* u [[buffer(0)]]) {
    int2 pos = int2(in.position.xy);
    int2 dir = int2(int(u[0]), int(u[1]));
    float sigma = u[2];
    int r = int(ceil(sigma * 3.0));
    int2 hi = int2(field.get_width(), field.get_height()) - 1;
    float acc = 0.0, wsum = 0.0;
    for (int k = -r; k <= r; ++k) {
        float w = exp(-0.5 * float(k * k) / (sigma * sigma));
        acc += w * float(field.read(uint2(clamp(pos + dir * k, int2(0), hi))).x);
        wsum += w;
    }
    return half4(half(acc / wsum), 0.0h, 0.0h, 1.0h);
}

fragment half4 sdf_gen_gradients(SdfGenOut in [[stage_in]], texture2d<float> field [[texture(0)]], texture2d<half> nfield [[texture(1)]],
                                 constant float* u [[buffer(0)]]) {
    int2 pos = int2(in.position.xy);
    int2 hi = int2(nfield.get_width(), nfield.get_height()) - 1;
    float D = float(field.read(uint2(pos)).x);
    float l = float(nfield.read(uint2(clamp(pos + int2(-1, 0), int2(0), hi))).x);
    float r = float(nfield.read(uint2(clamp(pos + int2(1, 0), int2(0), hi))).x);
    float t = float(nfield.read(uint2(clamp(pos + int2(0, -1), int2(0), hi))).x);
    float b = float(nfield.read(uint2(clamp(pos + int2(0, 1), int2(0), hi))).x);
    float2 g = float2(r - l, t - b);
    float2 n = g * rsqrt(dot(g, g));
    half2 nn = half(u[2]) * half2(n) + half(u[3]);
    if (u[4] != u[5]) D = u[4] + float(half(saturate((u[4] - D) / (u[4] - u[5])))) * (u[5] - u[4]);
    return half4(half(u[0] * D + u[1]), nn.x, nn.y, 1.0h);
}

fragment half4 sdf_group_union(SdfGenOut in [[stage_in]], texture2d<half> acc [[texture(0)]], texture2d<half> el [[texture(1)]],
                               constant float4& u [[buffer(0)]]) {
    int2 pos = int2(in.position.xy);
    half4 a = acc.read(uint2(pos));
    int2 q = pos - int2(u.xy);
    if (q.x < 0 || q.y < 0 || q.x >= int(el.get_width()) || q.y >= int(el.get_height())) return a;
    half4 e = el.read(uint2(q));
    float db = min(float(e.x), u.w);
    float2 nb = float2(e.yz);
    if (a.w <= 0.0h) return half4(half(db), half(nb.x), half(nb.y), 1.0h);
    float da = float(a.x);
    float2 na = float2(a.yz);
    float k = u.z * clamp(0.5 - 0.5 * dot(na, nb), 0.0, 1.0);
    float h = k > 0.0 ? clamp(0.5 + 0.5 * (db - da) / k, 0.0, 1.0) : (da <= db ? 1.0 : 0.0);
    float d = mix(db, da, h) - k * h * (1.0 - h);
    float2 n = mix(nb, na, h);
    return half4(half(d), half(n.x), half(n.y), 1.0h);
}

fragment half4 loom_sdf_rounded_frag(SdfGenOut in [[stage_in]], constant float* u [[buffer(0)]]) {
    float2 p = float2(u[0] + in.position.x / u[2], u[1] - in.position.y / u[2]);
    return compute_sdf_with_mode_h(p, 4, float4(u[4], u[5], u[6], u[7]), float4(1.0, 0.0, 0.0, 1.0), float4(u[8], u[9], u[10], u[11]));
}

fragment half4 loom_glass_over_frag(GCOut in [[stage_in]], texture2d<half> src [[texture(0)]], constant int2& at [[buffer(0)]]) {
    return src.read(uint2(int2(in.position.xy) - at));
}

fragment float4 loom_glass_diff_frag(GCOut in [[stage_in]], texture2d<float> composite [[texture(0)]],
                                     texture2d<float> backdrop [[texture(1)]]) {
    uint2 p = uint2(in.position.xy);
    float4 c = composite.read(p);
    float4 b = backdrop.read(p);
    return all(c == b) ? float4(0.0) : c;
}

fragment float4 loom_glass_diff_keep_frag(GCOut in [[stage_in]], texture2d<float> composite [[texture(0)]],
                                          texture2d<float> backdrop [[texture(1)]], constant float* keep [[buffer(0)]]) {
    uint2 p = uint2(in.position.xy);
    float4 c = composite.read(p);
    float4 b = backdrop.read(p);
    bool inside = false;
    for (int k = 0; k < 10; k += 5) {
        float2 low = float2(keep[k], keep[k + 1]), high = float2(keep[k + 2], keep[k + 3]);
        float2 q = abs(in.position.xy - (low + high) / 2) - (high - low) / 2 + keep[k + 4];
        inside = inside || length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) < keep[k + 4] || (keep[k + 4] == 0 && max(q.x, q.y) < 0);
    }
    return (inside || any(c != b)) ? c : float4(0.0);
}

"""#

    static let pyramid = #"""
#include <metal_stdlib>
using namespace metal;

#pragma METAL fp math_mode(safe)

constexpr sampler sPix(coord::pixel, address::clamp_to_edge, filter::linear);
constexpr sampler sNorm(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::nearest);

kernel void lg_capture(texture2d<half, access::sample> src [[texture(0)]],
                       texture2d<half, access::write> dst [[texture(1)]],
                       constant float* P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(P[2]) || gid.y >= uint(P[3])) return;
    float cpx = P[4];
    float2 u0 = float2(P[0], P[1]);
    float2 pos = (u0 * cpx + 0.5 * cpx) + cpx * float2(gid);
    half4 v;
    if (P[5] < 0.5) {
        float2 lo = max(u0 * cpx, 0.0) + 0.5;
        float2 hi = float2(P[6], P[7]) - 0.5;
        v = src.sample(sPix, -float2(P[9], P[10]) + clamp(pos, lo, hi));
    } else {
        float o = cpx == 3.0 ? 0.81649658 : 0.25 * cpx;
        float oy = P[8] > 0.5 ? -o : o;
        half4 acc = fma(src.sample(sPix, -float2(P[9], P[10]) + pos + float2(-o, oy)), half4(0.25h), half4(0.0h));
        acc = fma(src.sample(sPix, -float2(P[9], P[10]) + pos + float2(o, oy)), half4(0.25h), acc);
        acc = fma(src.sample(sPix, -float2(P[9], P[10]) + pos + float2(-o, -oy)), half4(0.25h), acc);
        acc = fma(src.sample(sPix, -float2(P[9], P[10]) + pos + float2(o, -oy)), half4(0.25h), acc);
        v = acc;
    }
    dst.write(v, gid);
}

struct LGLossyV { float4 p [[position]]; };
vertex LGLossyV lg_lossy_vert(uint i [[vertex_id]]) {
    LGLossyV o; float2 t = float2((i << 1) & 2, i & 2); o.p = float4(t * 2.0 - 1.0, 0.0, 1.0); return o;
}
fragment half4 lg_lossy_frag(LGLossyV in [[stage_in]], texture2d<half, access::read> src [[texture(0)]],
                             constant uint& flip [[buffer(0)]]) {
    uint2 g = uint2(in.p.xy);
    return src.read(flip != 0 ? uint2(g.x, src.get_height() - 1 - g.y) : g);
}
kernel void lg_lossy_back(texture2d<half, access::read> src [[texture(0)]], texture2d<half, access::write> dst [[texture(1)]],
                          constant uint* P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    uint2 r = P[0] != 0 ? uint2(gid.x, dst.get_height() - 1 - gid.y) : gid;
    dst.write(src.read(r, P[1]), gid);
}

fragment half4 lg_lossy_cap_frag(LGLossyV in [[stage_in]], texture2d<half, access::read> src [[texture(0)]],
                                 constant uint* P [[buffer(0)]]) {
    uint2 g = uint2(in.p.xy);
    if (g.x >= P[0] || g.y >= P[1]) return half4(0.0h);
    return src.read(uint2(g.x, P[1] - 1 - g.y));
}
kernel void lg_lossy_cap_back(texture2d<half, access::read> src [[texture(0)]], texture2d<half, access::write> dst [[texture(1)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(src.read(uint2(gid.x, dst.get_height() - 1 - gid.y)), gid);
}

kernel void lg_copy_tex(texture2d<float, access::read> src [[texture(0)]],
                        texture2d<float, access::write> dst [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    dst.write(src.read(gid), gid);
}

static half4 lg_fetch(texture2d<half, access::read> cap, int2 t, constant int* P) {
    int2 q = t + int2(P[0], P[1]);
    int2 hi = int2(P[2], P[3]);
    int mode = P[6];
    if (mode == 2) {
        q = select(q, -q, q < 0);
        q = select(q, 2 * hi - q, q > hi);
    } else if (mode == 0) {
        if (any(q < 0) || any(q > hi)) return half4(0.0h);
    }
    q = clamp(q, int2(0), hi);
    if (P[7] != 0) q.y = P[8] - 1 - q.y;
    return cap.read(uint2(q));
}

__attribute__((noinline)) static half4 lg_box(texture2d<half, access::read> cap, int2 s, constant int* P) {
    int2 t = 2 * s;
    half4 v00 = lg_fetch(cap, t, P);
    half4 v10 = lg_fetch(cap, t + int2(1, 0), P);
    half4 v01 = lg_fetch(cap, t + int2(0, 1), P);
    half4 v11 = lg_fetch(cap, t + int2(1, 1), P);
    return (((v01 + v11) + v10) + v00) * 0.25h;
}

static half4 lg_flush(half4 r) {
    half3 c = select(r.rgb, half3(0.0h), abs(r.rgb) < half3(0.0001h));
    return half4(c, r.a);
}

constant half W0 = 0.10546875h;
constant half W1 = 0.0902099609375h;
constant half W2 = 0.07708740234375h;
constant half W3 = 0.05633544921875h;

static half4 lg_diamond(half4 c, half4 ax1, half4 dg, half4 ax2) {
    return fma(ax2, half4(W3), fma(ax1, half4(W1), fma(dg, half4(W2), c * W0)));
}

kernel void lg_copy_base(texture2d<half, access::read> cap [[texture(0)]],
                         texture2d<half, access::write> dst [[texture(1)]],
                         constant int* P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(P[4]) || gid.y >= uint(P[5])) return;
    int2 s = int2(gid);
    if (P[7] != 0) s.y = P[5] - 1 - s.y;
    dst.write(lg_fetch(cap, s, P), gid);
}

kernel void lg_copy_blur(texture2d<half, access::read> cap [[texture(0)]],
                         texture2d<half, access::write> dst [[texture(1)]],
                         constant int* P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(P[4]) || gid.y >= uint(P[5])) return;
    int2 s = int2(gid);
    if (P[7] != 0) s.y = P[5] - 1 - s.y;
    half4 c = lg_box(cap, s, P);
    half4 ax1 = ((lg_box(cap, s + int2(-1, 0), P) + lg_box(cap, s + int2(0, -1), P)) + lg_box(cap, s + int2(1, 0), P)) + lg_box(cap, s + int2(0, 1), P);
    half4 dg = ((lg_box(cap, s + int2(1, -1), P) + lg_box(cap, s + int2(-1, -1), P)) + lg_box(cap, s + int2(-1, 1), P)) + lg_box(cap, s + int2(1, 1), P);
    half4 ax2 = ((lg_box(cap, s + int2(-2, 0), P) + lg_box(cap, s + int2(0, -2), P)) + lg_box(cap, s + int2(2, 0), P)) + lg_box(cap, s + int2(0, 2), P);
    half4 r = lg_diamond(c, ax1, dg, ax2);
    dst.write(lg_flush(r), gid);
}

static half4 lg_tap(texture2d<half, access::sample> src, float2 base, float2 d, int2 o, bool flip) {
    float2 uv = base + float2(o) * d;
    if (flip) uv.y = 1.0 - uv.y;
    return src.sample(sNorm, uv, level(0.0));
}

kernel void lg_downsample(texture2d<half, access::sample> src [[texture(0)]],
                          texture2d<half, access::write> dst [[texture(1)]],
                          constant float* P [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(P[0]) || gid.y >= uint(P[1])) return;
    float2 d = float2(P[2], P[3]);
    bool f = P[4] > 0.5;
    float2 g = float2(gid);
    if (f) g.y = P[1] - 1.0 - g.y;
    float2 b = d * (g + 0.5);
    half4 c = lg_tap(src, b, d, int2(0, 0), f);
    half4 dg = ((lg_tap(src, b, d, int2(1, -1), f) + lg_tap(src, b, d, int2(-1, -1), f)) + lg_tap(src, b, d, int2(-1, 1), f)) + lg_tap(src, b, d, int2(1, 1), f);
    half4 ax1 = ((lg_tap(src, b, d, int2(-1, 0), f) + lg_tap(src, b, d, int2(0, -1), f)) + lg_tap(src, b, d, int2(1, 0), f)) + lg_tap(src, b, d, int2(0, 1), f);
    half4 ax2 = ((lg_tap(src, b, d, int2(-2, 0), f) + lg_tap(src, b, d, int2(0, -2), f)) + lg_tap(src, b, d, int2(2, 0), f)) + lg_tap(src, b, d, int2(0, 2), f);
    half4 r = lg_diamond(c, ax1, dg, ax2);
    dst.write(lg_flush(r), gid);
}

"""#
}
