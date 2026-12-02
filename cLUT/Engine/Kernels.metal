#include <metal_stdlib>
#include <CoreImage/CoreImage.h>
using namespace metal;

static inline float grainHash(float2 p) {
    float3 q = fract(float3(p.x, p.y, p.x) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static inline float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = grainHash(i);
    float b = grainHash(i + float2(1.0, 0.0));
    float c = grainHash(i + float2(0.0, 1.0));
    float d = grainHash(i + float2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

static inline float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

static inline float3 rgb2hsv(float3 c) {
    float4 K = float4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
    float4 p = mix(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = mix(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    float e = 1.0e-10;
    return float3(abs(q.z + (q.w - q.y) / (6.0 * d + e)), d / (q.x + e), q.x);
}

static inline float3 hsv2rgb(float3 c) {
    float3 p = abs(fract(c.xxx + float3(1.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
    return c.z * mix(float3(1.0), clamp(p - 1.0, 0.0, 1.0), c.y);
}

static inline float3 pushTo(float3 c, float k) {
    return k > 0.0 ? c + (1.0 - c) * k : c + c * k;
}

/// HSL bands: red, orange, yellow, green, aqua, blue, purple, magenta.
/// Neighbouring bands blend linearly; the weights add up to 1.
static inline void bandWeights(float h, thread float w[8]) {
    const float centers[9] = { 0.0, 30.0, 60.0, 120.0, 180.0, 240.0, 270.0, 300.0, 360.0 };
    float deg = h * 360.0;
    for (int i = 0; i < 8; i++) { w[i] = 0.0; }
    for (int i = 0; i < 8; i++) {
        if (deg >= centers[i] && deg <= centers[i + 1]) {
            float t = (deg - centers[i]) / (centers[i + 1] - centers[i]);
            w[i] = 1.0 - t;
            w[(i + 1) % 8] += t;
            break;
        }
    }
}

extern "C" {
namespace coreimage {

float4 blur19(sampler src, float2 dir, destination dest) {
    float2 dc = dest.coord();
    float3 acc = float3(0.0);
    float ws = 0.0;
    for (int i = -9; i <= 9; i++) {
        float w = exp(-0.5 * float(i * i) / 9.0);
        acc += w * src.sample(src.transform(dc + dir * float(i))).rgb;
        ws += w;
    }
    return float4(acc / ws, 1.0);
}

/// Film grain, strongest in the midtones.
float4 grain(sample_t s, float amount, float cellsPerPixel, float2 offset, destination dest) {
    float2 p = dest.coord() * cellsPerPixel + offset;
    float n = (valueNoise(p) + 0.5 * valueNoise(p * 2.03 + 17.0)) / 1.5 - 0.5;
    float3 c = clamp(s.rgb, 0.0, 1.0);
    float y = luma(c);
    c += n * amount * 0.32 * (0.35 + 2.6 * y * (1.0 - y));
    return float4(clamp(c, 0.0, 1.0), 1.0);
}

/// Highlights act above mid-grey, blacks in the deep shadows.
float4 toneHB(sample_t s, float highlights, float blacks) {
    float3 c = clamp(s.rgb, 0.0, 1.0);
    float y = luma(c);
    float wh = smoothstep(0.45, 1.0, y);
    float wb = 1.0 - smoothstep(0.0, 0.35, y);
    c = pushTo(c, highlights * 0.30 * wh);
    c = pushTo(c, blacks * 0.25 * wb);
    return float4(clamp(c, 0.0, 1.0), 1.0);
}

/// Hue, saturation and luminance per HSL band; each float4 carries four bands.
float4 hslAdjust(sample_t s, float4 h0, float4 h1, float4 s0, float4 s1, float4 l0, float4 l1) {
    float3 c = clamp(s.rgb, 0.0, 1.0);
    float3 hsv = rgb2hsv(c);
    float w[8];
    bandWeights(hsv.x, w);
    float hues[8] = { h0.x, h0.y, h0.z, h0.w, h1.x, h1.y, h1.z, h1.w };
    float sats[8] = { s0.x, s0.y, s0.z, s0.w, s1.x, s1.y, s1.z, s1.w };
    float lums[8] = { l0.x, l0.y, l0.z, l0.w, l1.x, l1.y, l1.z, l1.w };
    float dh = 0.0, ds = 0.0, dl = 0.0;
    for (int i = 0; i < 8; i++) {
        dh += w[i] * hues[i];
        ds += w[i] * sats[i];
        dl += w[i] * lums[i];
    }
    float colorful = smoothstep(0.0, 0.2, hsv.y);
    hsv.x = fract(hsv.x + dh * colorful * (30.0 / 360.0) + 1.0);
    hsv.y = clamp(hsv.y * (1.0 + ds * colorful), 0.0, 1.0);
    hsv.z = clamp(hsv.z * (1.0 + dl * 0.5 * colorful), 0.0, 1.0);
    return float4(hsv2rgb(hsv), 1.0);
}

float4 curves(sampler src, sampler table, destination dest) {
    float3 c = clamp(src.sample(src.transform(dest.coord())).rgb, 0.0, 1.0);
    float r = table.sample(table.transform(float2(c.r * 255.0 + 0.5, 0.5))).r;
    float g = table.sample(table.transform(float2(c.g * 255.0 + 0.5, 0.5))).g;
    float b = table.sample(table.transform(float2(c.b * 255.0 + 0.5, 0.5))).b;
    return float4(r, g, b, 1.0);
}

/// Split toning: separate tints for shadows and highlights; brightness is preserved.
float4 splitTone(sample_t s, float3 shadowTint, float3 highlightTint,
                 float shadowAmount, float highlightAmount, float balance) {
    float3 c = clamp(s.rgb, 0.0, 1.0);
    float y = luma(c);
    float t = smoothstep(0.0, 1.0, clamp((y - (0.5 - balance * 0.25)) * 1.6 + 0.5, 0.0, 1.0));
    c += (shadowTint - luma(shadowTint)) * shadowAmount * 0.35 * (1.0 - t);
    c += (highlightTint - luma(highlightTint)) * highlightAmount * 0.35 * t;
    return float4(clamp(c, 0.0, 1.0), 1.0);
}

/// Fade lifts the blacks and softens the whites. Dehaze removes (or adds) a haze veil.
float4 fadeDehaze(sample_t s, float fade, float dehaze) {
    float3 c = clamp(s.rgb, 0.0, 1.0);
    if (dehaze > 0.0) {
        float k = dehaze * 0.12;
        c = clamp((c - k) / (1.0 - k), 0.0, 1.0);
        float y = luma(c);
        c = y + (c - y) * (1.0 + dehaze * 0.35);
    } else if (dehaze < 0.0) {
        c = mix(c, float3(0.82), -dehaze * 0.35);
    }
    c = c * (1.0 - 0.20 * fade) + 0.14 * fade;
    return float4(clamp(c, 0.0, 1.0), 1.0);
}

float4 brightPass(sample_t s) {
    float3 c = clamp(s.rgb, 0.0, 1.0);
    float k = smoothstep(0.55, 1.0, luma(c));
    return float4(c * k, 1.0);
}

float4 glowMix(sample_t base, sample_t glow, float amount) {
    float3 g = clamp(glow.rgb * amount * 1.2, 0.0, 1.0);
    float3 c = 1.0 - (1.0 - clamp(base.rgb, 0.0, 1.0)) * (1.0 - g);
    return float4(c, 1.0);
}

/// Unsharp mask: original + (original − blurred) · amount.
float4 unsharp(sample_t base, sample_t blurred, float amount) {
    float3 c = base.rgb + (base.rgb - blurred.rgb) * amount;
    return float4(clamp(c, 0.0, 1.0), 1.0);
}

/// Vignette: negative amounts darken the corners, positive amounts lighten them.
float4 vignette(sample_t s, float amount, float2 center, float2 halfSize, destination dest) {
    float2 d = (dest.coord() - center) / halfSize;
    float r = length(d) / 1.41421356;
    float m = smoothstep(0.25, 1.0, r);
    float3 c = clamp(s.rgb, 0.0, 1.0);
    c = amount < 0.0 ? c * (1.0 + amount * 0.75 * m) : c + (1.0 - c) * amount * 0.6 * m;
    return float4(clamp(c, 0.0, 1.0), 1.0);
}

}
}
