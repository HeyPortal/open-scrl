#ifndef BLEND_MATH_H
#define BLEND_MATH_H

// Math shared by SeamBlend.metal, which draws stills and exports through Core Image, and
// desktop/native/LiveSeam.metal, which draws blends while they change. Keeping it here keeps
// both looking the same. Colors are straight sRGB unless a name says linear.

static inline float3 blendLinear(float3 s) {
    return select(pow((s + 0.055f) / 1.055f, float3(2.4f)), s / 12.92f, s <= 0.04045f);
}
static inline float3 blendEncoded(float3 s) {
    return select(1.055f * pow(s, float3(1.0f / 2.4f)) - 0.055f, s * 12.92f, s <= 0.0031308f);
}

// Changes a linear color's exposure by k and rolls off toward white, so black stays black and
// white stays white. Light above white passes through.
static inline float3 toneCurve(float3 linear, float3 k) {
    float3 x = clamp(linear, 0.0f, 1.0f);
    return x * k / (1.0f + x * (k - 1.0f)) + max(linear - 1.0f, float3(0.0f));
}

// MARK: - Edge textures

static inline float seamHash(int2 p) {
    uint h = uint(p.x) * 0x8da6b343u ^ uint(p.y) * 0xd8163841u;
    h ^= h >> 13; h *= 0x5bd1e995u; h ^= h >> 15;
    return float(h & 0xffffu) / 32767.5f - 1.0f;
}

static inline float seamValueNoise(float2 p) {
    float2 i = floor(p), f = p - i;
    float2 u = f * f * (3.0f - 2.0f * f);
    int2 c = int2(i);
    return mix(mix(seamHash(c), seamHash(c + int2(1, 0)), u.x),
               mix(seamHash(c + int2(0, 1)), seamHash(c + int2(1, 1)), u.x), u.y);
}

// Four rotated octaves, roughly within [-1, 1].
static inline float seamFBM(float2 p) {
    float sum = 0.0f, amplitude = 0.5f;
    for (int i = 0; i < 4; ++i) {
        sum += amplitude * seamValueNoise(p);
        p = float2(p.x * 1.6f - p.y * 1.2f, p.x * 1.2f + p.y * 1.6f) + 17.0f;
        amplitude *= 0.5f;
    }
    return sum / 0.9375f;
}

// Four unrotated octaves that stay stretched along y, roughly within [-1, 1].
static inline float seamStreaks(float2 p) {
    float sum = 0.0f, amplitude = 0.5f;
    for (int i = 0; i < 4; ++i) {
        sum += amplitude * seamValueNoise(p);
        p = p * float2(2.0f, 1.3f) + 11.0f;
        amplitude *= 0.5f;
    }
    return sum / 0.9375f;
}

// Each variation reads a different, bounded part of the noise field.
static inline float2 seamVariation(float2 local, float seed) {
    return local + float2(fmod(seed, 97.0f) * 37.0f, fmod(seed, 89.0f) * 53.0f);
}

// How far a texture moves the seam here, in [-1, 1]. `local` is y-down project units in the
// foreground; the kinds are those of SeamTexture in SeamBlend.swift.
static inline float seamTexture(int kind, float2 local, float scale, float seed, bool horizontal) {
    float2 p = seamVariation(local, seed);
    float2 q = horizontal ? float2(p.y, p.x) : p;
    if (kind == 1) return seamFBM(p / scale);  // Organic drifts in two dimensions, like mist.
    // The first brush varies quickly along the seam and slowly across it.
    if (kind == 3) return seamStreaks(float2(q.x / (scale * 0.15f), q.y / (scale * 2.0f)));
    if (kind == 4) {
        // Grain dissolves the photos into each other in fine, rounded specks, clumped by
        // coarser noise. Rotating the fine noise keeps the specks off the pixel grid.
        float2 r = float2(p.x * 0.8f - p.y * 0.6f, p.x * 0.6f + p.y * 0.8f) / scale;
        float fine = 0.6f * seamValueNoise(r) + 0.4f * seamValueNoise(r * 2.3f + 31.0f);
        return clamp(1.1f * fine + 0.35f * seamValueNoise(p / (scale * 4.0f)), -1.0f, 1.0f);
    }
    if (kind == 5) {
        // Brush: separate strokes end at different places, and bristles split each end.
        float bend = q.x + scale * 0.1f * seamValueNoise(q / (scale * 1.2f) + 7.0f);
        float stroke = seamValueNoise(float2(bend / (scale * 0.45f), q.y / (scale * 4.0f)));
        float bristle = seamStreaks(float2(bend / (scale * 0.055f), q.y / (scale * 1.1f)));
        return clamp(0.4f * stroke + 1.1f * bristle, -1.0f, 1.0f);
    }
    return 0.0f;
}

// MARK: - Double exposure

// Mixes two photos the way light adds up on film. look: mode, mix, partner contrast,
// foreground color. Modes: 0 film, 1 screen, 2 lighten, 3 multiply, 4 overlay. A mix of 0
// returns the partner and 1 the foreground, whatever the mode.
static inline float3 doubleExposure(float3 fore, float3 back, float4 look) {
    // Light above white, in HDR photos, is added afterwards, because these modes only make
    // sense up to white.
    float3 brighter = max(fore - 1.0f, float3(0.0f)), brighterBack = max(back - 1.0f, float3(0.0f));
    fore = min(fore, float3(1.0f)); back = min(back, float3(1.0f));
    float3 weights = float3(0.2126f, 0.7152f, 0.0722f);
    fore = mix(float3(dot(fore, weights)), fore, look.w);
    // A steeper curve turns the partner into a silhouette for the foreground to fill.
    back = mix(back, smoothstep(float3(0.14f), float3(0.86f), back), look.z);
    float f = min(1.0f, 2.0f * look.y), b = min(1.0f, 2.0f - 2.0f * look.y);
    int mode = int(look.x + 0.5f);
    float3 result;
    if (mode == 1) {
        result = 1.0f - (1.0f - fore * f) * (1.0f - back * b);
    } else if (mode == 2) {
        result = max(fore * f, back * b);
    } else if (mode == 3) {
        result = mix(float3(1.0f), fore, f) * mix(float3(1.0f), back, b);
        brighter = float3(0.0f); brighterBack = float3(0.0f);
    } else if (mode == 4) {
        float3 light = mix(float3(0.5f), fore, f);
        float3 over = select(1.0f - 2.0f * (1.0f - back) * (1.0f - light), 2.0f * back * light, back < 0.5f);
        result = mix(fore, over, b);
    } else {
        // Two exposures on one frame: linear light adds up, each held back a little so the
        // pair is exposed well, and film rolls off instead of clipping.
        float both = 4.0f * look.y * (1.0f - look.y);
        float3 sum = (blendLinear(fore) * f + blendLinear(back) * b) * mix(1.0f, 0.82f, both);
        float3 rolled = select(0.55f + 0.45f * (1.0f - exp(-(sum - 0.55f) / 0.45f)), sum, sum < 0.55f);
        result = blendEncoded(mix(min(sum, float3(1.0f)), rolled, both));
    }
    return clamp(result, 0.0f, 1.0f) + brighter * f + brighterBack * b;
}

// How much of the double exposure shows: it can fade toward the edges of the overlap. `local`
// and `bounds` (x, y, width, height) are y-down output pixels in the foreground.
static inline float exposureFade(float2 local, float4 bounds, float fade) {
    if (fade <= 0.0f) return 1.0f;
    float2 inside = min(local - bounds.xy, bounds.xy + bounds.zw - local);
    float reach = max(1.0f, 0.5f * fade * min(bounds.z, bounds.w));
    float2 edge = clamp(inside / reach, 0.0f, 1.0f);
    edge = edge * edge * (3.0f - 2.0f * edge);
    return edge.x * edge.y;
}

// Lays a double exposure over what's beneath. a and b are premultiplied; the result is drawn
// over b, so a translucent or missing partner leaves the foreground as it was.
static inline float4 exposureOver(float4 a, float4 b, float4 look, float amount) {
    if (a.a <= 0.0f || b.a <= 0.0f) return a;
    float3 back = max(b.rgb / b.a, float3(0.0f));
    float3 mixed = doubleExposure(max(a.rgb / a.a, float3(0.0f)), back, look);
    return float4(a.rgb * (1.0f - b.a) + mix(back, mixed, amount) * a.a * b.a, a.a);
}

#endif
