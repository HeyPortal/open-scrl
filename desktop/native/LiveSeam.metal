#include <metal_stdlib>
using namespace metal;

// Direct Metal live compositor for plain opaque photo/video layers and refined seam blends.
// Matches the math of macos/OpenSCRL/Rendering/SeamBlend.metal in y-down output pixel space
// without Core Image graph compilation overhead per frame.

struct SolidParams {
    float4 color;
    uint2 size;
};

struct LayerParams {
    // Layer frame in slide output pixels (y-down): (lx, ly, lw, lh).
    float4 frame;
    // Media cover rect in slide output pixels (y-down): (mx, my, mw, mh).
    float4 media;
    // Pixel clip rect in slide output pixels: (x0, y0, x1, y1).
    uint4 clip;
    float opacity;
    uint isVideo;
    // YCbCr -> RGB transform for video inputs (unused for RGBA/BGRA photos).
    float4x4 ycbcrToRGB;
};

struct SeamParams {
    // Foreground frame in slide output pixels (y-down): (lx, ly, lw, lh).
    float4 frame;
    // Foreground media cover rect in slide output pixels (y-down): (mx, my, mw, mh).
    float4 media;
    // Overlap rect in slide output pixels: (ox0, oy0, ow, oh).
    uint4 overlapPx;
    // Overlap bounds in foreground local y-down output pixels: (minX, minY, w, h).
    float4 bounds;
    // size: (lw, lh, horizontal ? 1 : 0, reversed ? -1 : 1).
    float4 size;
    // seam: (position, pathCount, detailWidth, soft ? 1 : 0).
    float4 seam;
    // prepare: (regionCount, alignReach, colorMatch, colorReach).
    float4 prepare;
    // bands: (firstSigma, levelCount, softness, 0).
    float4 bands;
    // style: (kind, amplitude, noiseScale, seed).
    float4 style;
    // unit: (unitX, unitY).
    float2 unit;
    // shape: (tilt * 0.9, -curve * forward, wave, waveCount).
    float4 shape;
    // extra: (taper, phase, hasPrepare ? 1 : 0, reach).
    float4 extra;
    // Foreground clip rect in slide output pixels: (x0, y0, x1, y1).
    uint4 clip;
    // Active UV scale (logicalSize / textureSize) for each of the 6 blur pyramid textures.
    float4 levelScale01;
    float4 levelScale23;
    float4 levelScale45;
    uint isVideo;
    float4x4 ycbcrToRGB;
};

struct BlurParams {
    uint2 srcSize;
    uint2 dstSize;
    float2 srcScale;
    float2 invTexSize;
    int radius;
    uint horizontal;
    uint pairCount;
    float centerWeight;
    // Bilinear tap pairs for interior pixels: (pixel offset, combined normalized weight).
    float2 pairs[12];
    // Exact normalized weights for k = 1..=radius (index 0 unused) for border pixels.
    float weights[25];
};

static inline float3 srgbToLinear(float3 s) {
    return select(pow((s + 0.055f) / 1.055f, float3(2.4f)), s / 12.92f, s <= 0.04045f);
}

static inline float3 linearToSrgb(float3 s) {
    return select(1.055f * pow(s, float3(1.0f / 2.4f)) - 0.055f, s * 12.92f, s <= 0.0031308f);
}

static inline float smoother(float t) {
    t = clamp(t, 0.0f, 1.0f);
    return t * t * t * (t * (t * 6.0f - 15.0f) + 10.0f);
}

static inline float seamStep(float d, float width) {
    return smoothstep(0.0f, 1.0f, d / width + 0.5f);
}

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

static inline float seamFBM(float2 p) {
    float sum = 0.0f, amplitude = 0.5f;
    for (int i = 0; i < 4; ++i) {
        sum += amplitude * seamValueNoise(p);
        p = float2(p.x * 1.6f - p.y * 1.2f, p.x * 1.2f + p.y * 1.6f) + 17.0f;
        amplitude *= 0.5f;
    }
    return sum / 0.9375f;
}

static inline float seamStreaks(float2 p) {
    float sum = 0.0f, amplitude = 0.5f;
    for (int i = 0; i < 4; ++i) {
        sum += amplitude * seamValueNoise(p);
        p = p * float2(2.0f, 1.3f) + 11.0f;
        amplitude *= 0.5f;
    }
    return sum / 0.9375f;
}

// Looks up a movie's color in sRGB.
static inline float3 movieColor(texture3d<float> colors, float3 rgb) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float n = float(colors.get_width());
    return clamp(colors.sample(s, (clamp(rgb, 0.0f, 1.0f) * (n - 1.0f) + 0.5f) / n).rgb, 0.0f, 1.0f);
}

static inline float4 sampleMedia(
    float2 slidePx,
    float4 media,
    uint isVideo,
    float4x4 ycbcrToRGB,
    texture2d<float> rgbaTex,
    texture2d<float> yTex,
    texture2d<float> cbcrTex,
    texture3d<float> colors
) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = (slidePx - media.xy) / media.zw;
    if (isVideo != 0u) {
        float y = yTex.sample(s, uv).r;
        float2 cbcr = cbcrTex.sample(s, uv).rg;
        return float4(movieColor(colors, (ycbcrToRGB * float4(y, cbcr.x, cbcr.y, 1.0f)).rgb), 1.0f);
    }
    return rgbaTex.sample(s, uv);
}

// How much of a pixel the frame covers, as in sceneOutline, so edges between pixels stay soft.
static inline float frameCoverage(float2 local, float2 size) {
    float2 q = abs(local - size * 0.5f) - size * 0.5f;
    float distance = length(max(q, float2(0.0f))) + min(max(q.x, q.y), 0.0f);
    return clamp(0.5f - distance, 0.0f, 1.0f);
}

struct SeamPoint {
    float d;
    float along;
    float roomPartner;
    float roomFore;
    float widthScale;
};

static inline float2 samplePath(device const float2* path, float along, float count) {
    float f = clamp(along, 0.0f, 1.0f) * max(0.0f, count - 1.0f);
    int i0 = int(floor(f));
    int last = max(0, int(count) - 1);
    int i1 = min(last, i0 + 1);
    float frac = f - float(i0);
    return mix(path[clamp(i0, 0, last)], path[i1], frac);
}

static inline SeamPoint seamGeometry(
    float2 local,
    device const float2* path,
    float4 size,
    float4 bounds,
    float2 seam,
    float4 shape,
    float2 extra
) {
    bool horizontal = size.z > 0.5f;
    float cross = horizontal ? local.x : local.y;
    float minCross = horizontal ? bounds.x : bounds.y;
    float crossSize = max(horizontal ? bounds.z : bounds.w, 0.0001f);
    float alongSize = max(horizontal ? bounds.w : bounds.z, 0.0001f);
    float along = clamp(((horizontal ? local.y : local.x) - (horizontal ? bounds.y : bounds.x)) / alongSize, 0.0f, 1.0f);
    float2 profile = samplePath(path, along, seam.y);
    float t = along - 0.5f;
    float ratio = alongSize / crossSize;
    float angle = 6.2831853f * shape.w * along + extra.y;
    float offset = shape.x * t + shape.y * 0.4f * (1.0f - 4.0f * t * t) + shape.z * 0.25f * sin(angle);
    float position = seam.x + profile.x - 0.5f + offset;
    float clamped = clamp(position, 0.05f, 0.95f);
    float slope = clamped == position
        ? (shape.x - 3.2f * shape.y * t + 1.5707963f * shape.z * shape.w * cos(angle)) / ratio
        : 0.0f;
    float norm = sqrt(1.0f + slope * slope);
    float boundary = minCross + clamped * crossSize;
    float before = (boundary - minCross) / norm;
    float after = (minCross + crossSize - boundary) / norm;
    bool forward = size.w > 0.0f;
    SeamPoint pt;
    pt.d = (cross - boundary) * size.w / norm;
    pt.along = along;
    pt.roomPartner = forward ? before : after;
    pt.roomFore = forward ? after : before;
    pt.widthScale = max(0.25f, profile.y) * exp2(extra.x * 1.2f * (2.0f * along - 1.0f));
    return pt;
}

static inline float4 samplePrepared(
    float2 local,
    SeamPoint geom,
    constant SeamParams& p,
    device const float4* profileBuf,
    texture2d<float> rgbaTex,
    texture2d<float> yTex,
    texture2d<float> cbcrTex,
    texture3d<float> colors
) {
    float4 original = sampleMedia(p.frame.xy + local, p.media, p.isVideo, p.ycbcrToRGB, rgbaTex, yTex, cbcrTex, colors)
                    * frameCoverage(local, p.size.xy);
    if (p.extra.z < 0.5f || original.a <= 0.0f) {
        return original;
    }
    int regions = max(1, int(p.prepare.x + 0.5f));
    float rf = geom.along * float(regions - 1);
    int r0 = clamp(int(floor(rf)), 0, regions - 1);
    int r1 = min(regions - 1, r0 + 1);
    float rfrac = rf - float(r0);
    // profileBuf layout: [0..regions) = gain, [regions..2*regions) = bias, [2*regions..3*regions) = shift.
    float2 shift = mix(profileBuf[2 * regions + r0].xy, profileBuf[2 * regions + r1].xy, rfrac);
    float d = geom.d;
    float alignRamp = d <= 0.0f ? 1.0f : 1.0f - smoother(d / max(p.prepare.y, 1.0f));
    float colorRamp = p.prepare.w <= 0.0f || d <= 0.0f ? 1.0f : 1.0f - smoother(d / p.prepare.w);
    float4 pixel = original;
    if (alignRamp > 0.0f && any(abs(shift) > 0.01f)) {
        float2 sampleLocal = clamp(local - shift * alignRamp, float2(0.5f), p.size.xy - 0.5f);
        float4 sampled = sampleMedia(p.frame.xy + sampleLocal, p.media, p.isVideo, p.ycbcrToRGB, rgbaTex, yTex, cbcrTex, colors);
        if (sampled.a > 1.0f / 255.0f) {
            pixel.rgb = clamp(sampled.rgb / sampled.a, 0.0f, 1.0f) * original.a;
        }
    }
    if (p.prepare.z > 0.0f && colorRamp > 0.0f) {
        float3 lin = srgbToLinear(clamp(pixel.rgb / pixel.a, 0.0f, 1.0f));
        float3 gain = mix(profileBuf[r0].rgb, profileBuf[r1].rgb, rfrac);
        float3 bias = mix(profileBuf[regions + r0].rgb, profileBuf[regions + r1].rgb, rfrac);
        lin = mix(lin, clamp(lin * gain + bias, 0.0f, 1.0f), colorRamp * p.prepare.z);
        pixel.rgb = clamp(linearToSrgb(lin), 0.0f, 1.0f) * pixel.a;
    }
    return pixel;
}

kernel void liveFillSolid(
    texture2d<half, access::write> dst [[texture(0)]],
    constant SolidParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= p.size.x || gid.y >= p.size.y) return;
    dst.write(half4(p.color), gid);
}

kernel void liveDrawLayer(
    texture2d<half, access::read_write> dst [[texture(0)]],
    texture2d<float> rgbaTex [[texture(1)]],
    texture2d<float> yTex [[texture(2)]],
    texture2d<float> cbcrTex [[texture(3)]],
    texture3d<float> colors [[texture(14)]],
    constant LayerParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint x = p.clip.x + gid.x;
    uint y = p.clip.y + gid.y;
    if (x >= p.clip.z || y >= p.clip.w) return;
    float2 slidePx = float2(float(x) + 0.5f, float(y) + 0.5f);
    if (slidePx.x < p.frame.x || slidePx.x >= p.frame.x + p.frame.z ||
        slidePx.y < p.frame.y || slidePx.y >= p.frame.y + p.frame.w) return;
    float4 src = sampleMedia(slidePx, p.media, p.isVideo, p.ycbcrToRGB, rgbaTex, yTex, cbcrTex, colors)
               * p.opacity * frameCoverage(slidePx - p.frame.xy, p.frame.zw);
    if (src.a >= 0.999f) {
        dst.write(half4(src), uint2(x, y));
    } else {
        float4 bg = float4(dst.read(uint2(x, y)));
        dst.write(half4(src + bg * (1.0f - src.a)), uint2(x, y));
    }
}

kernel void liveSeamDifference(
    texture2d<half, access::read> canvasTex [[texture(0)]],
    texture2d<float> rgbaTex [[texture(1)]],
    texture2d<float> yTex [[texture(2)]],
    texture2d<float> cbcrTex [[texture(3)]],
    texture3d<float> colors [[texture(14)]],
    texture2d<half, access::write> diffTex [[texture(4)]],
    device const float2* pathBuf [[buffer(0)]],
    device const float4* profileBuf [[buffer(1)]],
    constant SeamParams& p [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x > p.overlapPx.z || gid.y > p.overlapPx.w) return;
    if (gid.x == p.overlapPx.z || gid.y == p.overlapPx.w) {
        if (gid.x < diffTex.get_width() && gid.y < diffTex.get_height()) diffTex.write(half4(0.0h), gid);
        return;
    }
    uint sx = p.overlapPx.x + gid.x;
    uint sy = p.overlapPx.y + gid.y;
    float2 slidePx = float2(float(sx) + 0.5f, float(sy) + 0.5f);
    float2 local = slidePx - p.frame.xy;
    if (local.x < 0.0f || local.x >= p.size.x || local.y < 0.0f || local.y >= p.size.y) {
        diffTex.write(half4(0.0h), gid);
        return;
    }
    SeamPoint geom = seamGeometry(local, pathBuf, p.size, p.bounds, p.seam.xy, p.shape, p.extra.xy);
    float4 a = samplePrepared(local, geom, p, profileBuf, rgbaTex, yTex, cbcrTex, colors);
    float4 b = float4(canvasTex.read(uint2(sx, sy)));
    float weight = a.a * b.a;
    if (weight <= 0.0f) {
        diffTex.write(half4(0.0h), gid);
        return;
    }
    float3 diff = clamp(a.rgb / a.a, 0.0f, 1.0f) - clamp(b.rgb / b.a, 0.0f, 1.0f);
    diffTex.write(half4(float4((0.5f + 0.5f * diff) * weight, weight)), gid);
}

kernel void liveDownsample2x(
    texture2d<half, access::sample> src [[texture(0)]],
    texture2d<half, access::write> dst [[texture(1)]],
    constant BlurParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x > p.dstSize.x || gid.y > p.dstSize.y) return;
    if (gid.x == p.dstSize.x || gid.y == p.dstSize.y) {
        if (gid.x < dst.get_width() && gid.y < dst.get_height()) dst.write(half4(0.0h), gid);
        return;
    }
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    float2 step = p.srcScale / float2(p.dstSize);
    float2 center = (float2(gid) + 0.5f) * step;
    float2 d = step * 0.25f;
    float4 sum = float4(src.sample(s, center + float2(-d.x, -d.y)))
               + float4(src.sample(s, center + float2( d.x, -d.y)))
               + float4(src.sample(s, center + float2(-d.x,  d.y)))
               + float4(src.sample(s, center + float2( d.x,  d.y)));
    dst.write(half4(sum * 0.25f), gid);
}

kernel void liveBlur1D(
    texture2d<half, access::sample> src [[texture(0)]],
    texture2d<half, access::write> dst [[texture(1)]],
    constant BlurParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x > p.dstSize.x || gid.y > p.dstSize.y) return;
    if (gid.x == p.dstSize.x || gid.y == p.dstSize.y) {
        if (gid.x < dst.get_width() && gid.y < dst.get_height()) dst.write(half4(0.0h), gid);
        return;
    }
    int maxCoord = int(p.horizontal != 0u ? p.srcSize.x : p.srcSize.y);
    int base = int(p.horizontal != 0u ? gid.x : gid.y);
    float4 acc = float4(src.read(gid)) * p.centerWeight;
    if (base >= p.radius && base + p.radius < maxCoord) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 uv = (float2(gid) + 0.5f) * p.invTexSize;
        float2 axis = p.horizontal != 0u ? float2(p.invTexSize.x, 0.0f) : float2(0.0f, p.invTexSize.y);
        for (uint i = 0u; i < p.pairCount; ++i) {
            float2 d = axis * p.pairs[i].x;
            float w = p.pairs[i].y;
            acc += (float4(src.sample(s, uv + d)) + float4(src.sample(s, uv - d))) * w;
        }
    } else {
        for (int k = 1; k <= p.radius; ++k) {
            float w = p.weights[k];
            int c0 = base - k;
            if (c0 >= 0) {
                uint2 coord = p.horizontal != 0u ? uint2(uint(c0), gid.y) : uint2(gid.x, uint(c0));
                acc += float4(src.read(coord)) * w;
            }
            int c1 = base + k;
            if (c1 < maxCoord) {
                uint2 coord = p.horizontal != 0u ? uint2(uint(c1), gid.y) : uint2(gid.x, uint(c1));
                acc += float4(src.read(coord)) * w;
            }
        }
    }
    dst.write(half4(acc), gid);
}

static inline float3 sampleBand(texture2d<half> level, float2 ouv, float2 scale) {
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    float4 val = float4(level.sample(s, ouv * scale));
    return val.a > 0.0001f ? (val.rgb / val.a - 0.5f) * 2.0f : float3(0.0f);
}

kernel void liveSeamComposite(
    texture2d<half, access::read_write> canvasTex [[texture(0)]],
    texture2d<float> rgbaTex [[texture(1)]],
    texture2d<float> yTex [[texture(2)]],
    texture2d<float> cbcrTex [[texture(3)]],
    texture3d<float> colors [[texture(14)]],
    texture2d<half> level0 [[texture(4)]],
    texture2d<half> level1 [[texture(5)]],
    texture2d<half> level2 [[texture(6)]],
    texture2d<half> level3 [[texture(7)]],
    texture2d<half> level4 [[texture(8)]],
    texture2d<half> level5 [[texture(9)]],
    device const float2* pathBuf [[buffer(0)]],
    device const float4* profileBuf [[buffer(1)]],
    constant SeamParams& p [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint sx = p.clip.x + gid.x;
    uint sy = p.clip.y + gid.y;
    if (sx >= p.clip.z || sy >= p.clip.w) return;
    float2 slidePx = float2(float(sx) + 0.5f, float(sy) + 0.5f);
    float2 local = slidePx - p.frame.xy;
    if (local.x < 0.0f || local.x >= p.size.x || local.y < 0.0f || local.y >= p.size.y) return;
    bool inOverlap = (sx >= p.overlapPx.x && sx < p.overlapPx.x + p.overlapPx.z &&
                      sy >= p.overlapPx.y && sy < p.overlapPx.y + p.overlapPx.w);
    if (!inOverlap && p.extra.z < 0.5f) {
        float4 src = sampleMedia(slidePx, p.media, p.isVideo, p.ycbcrToRGB, rgbaTex, yTex, cbcrTex, colors)
                     * frameCoverage(local, p.size.xy);
        if (src.a >= 0.999f) {
            canvasTex.write(half4(src), uint2(sx, sy));
        } else {
            float4 bg = float4(canvasTex.read(uint2(sx, sy)));
            canvasTex.write(half4(src + bg * (1.0f - src.a)), uint2(sx, sy));
        }
        return;
    }
    SeamPoint geom = seamGeometry(local, pathBuf, p.size, p.bounds, p.seam.xy, p.shape, p.extra.xy);
    float4 a = samplePrepared(local, geom, p, profileBuf, rgbaTex, yTex, cbcrTex, colors);
    if (!inOverlap) {
        if (a.a >= 0.999f) {
            canvasTex.write(half4(a), uint2(sx, sy));
        } else {
            float4 bg = float4(canvasTex.read(uint2(sx, sy)));
            canvasTex.write(half4(a + bg * (1.0f - a.a)), uint2(sx, sy));
        }
        return;
    }
    float4 b = float4(canvasTex.read(uint2(sx, sy)));
    float covered = b.a;
    if (covered <= 0.0f) {
        canvasTex.write(half4(a), uint2(sx, sy));
        return;
    }
    float d0 = geom.d;
    float d = d0;
    float room = max(0.0f, min(geom.roomPartner, geom.roomFore));
    float widthScale = geom.widthScale;
    float reach = max(1.0f, p.extra.w * widthScale);
    float ends = min(geom.roomPartner + d0, geom.roomFore - d0);

    int kind = int(p.style.x + 0.5f);
    if (kind != 0) {
        float2 localUnits = local / p.unit;
        float2 q = localUnits + float2(fmod(p.style.w, 97.0f) * 37.0f, fmod(p.style.w, 89.0f) * 53.0f);
        float tex = 0.0f;
        if (kind == 1) {
            tex = seamFBM(q / p.style.z);
        } else if (kind == 3) {
            float2 bq = p.size.z > 0.5f ? float2(q.y, q.x) : q;
            tex = seamStreaks(float2(bq.x / (p.style.z * 0.15f), bq.y / (p.style.z * 2.0f)));
        } else if (kind == 4) {
            float2 r = float2(q.x * 0.8f - q.y * 0.6f, q.x * 0.6f + q.y * 0.8f) / p.style.z;
            float fine = 0.6f * seamValueNoise(r) + 0.4f * seamValueNoise(r * 2.3f + 31.0f);
            tex = clamp(1.1f * fine + 0.35f * seamValueNoise(q / (p.style.z * 4.0f)), -1.0f, 1.0f);
        }
        d += p.style.y * tex * smoothstep(0.0f, max(reach, p.style.y), ends);
    }

    float3 fore = a.a > 0.0f ? clamp(a.rgb / a.a, 0.0f, 1.0f) : float3(0.0f);
    float3 back = clamp(b.rgb / b.a, 0.0f, 1.0f);
    float mask = seamStep(d, max(1.0f, min(p.seam.z * widthScale, 2.0f * room)));
    float3 result = mix(back, fore, mask);
    if (p.seam.w > 0.5f) {
        float2 ouv = (float2(float(sx - p.overlapPx.x) + 0.5f, float(sy - p.overlapPx.y) + 0.5f))
                   / float2(float(p.overlapPx.z), float(p.overlapPx.w));
        int levels = int(p.bands.y + 0.5f);
        float sigma = p.bands.x;
        float previous = mask;
        for (int i = 1; i <= levels; ++i) {
            float bw = max(1.0f, min(max(p.seam.z, 4.0f * sigma * p.bands.z) * widthScale, 2.0f * room));
            float next = seamStep(d, bw);
            float3 band = i == 1 ? sampleBand(level0, ouv, p.levelScale01.xy)
                        : i == 2 ? sampleBand(level1, ouv, p.levelScale01.zw)
                        : i == 3 ? sampleBand(level2, ouv, p.levelScale23.xy)
                        : i == 4 ? sampleBand(level3, ouv, p.levelScale23.zw)
                        : i == 5 ? sampleBand(level4, ouv, p.levelScale45.xy)
                        : sampleBand(level5, ouv, p.levelScale45.zw);
            result += (next - previous) * band;
            previous = next;
            sigma *= 2.0f;
        }
        mask = previous;
    }
    float4 feathered = a * (1.0f - covered * (1.0f - mask));
    float solid = smoothstep(0.96f, 1.0f, covered) * a.a;
    float4 out = mix(feathered, float4(clamp(result, 0.0f, 1.0f), 1.0f), solid);
    // Composite `out` over `b` (matches GPUSceneRenderer output = image.composited(over: output)).
    float4 blended = out + b * (1.0f - out.a);
    canvasTex.write(half4(blended), uint2(sx, sy));
}

// Writes 2x2 pixels of sRGB canvasTex into full-range BT.601 NV12 (matching GPUI's surface_fragment).
kernel void liveToNV12(
    texture2d<half, access::read> src [[texture(0)]],
    texture2d<half, access::write> yDst [[texture(1)]],
    texture2d<half, access::write> cbcrDst [[texture(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = yDst.get_width();
    uint h = yDst.get_height();
    uint x0 = gid.x * 2u;
    uint y0 = gid.y * 2u;
    if (x0 >= w || y0 >= h) return;
    uint x1 = min(x0 + 1u, w - 1u);
    uint y1 = min(y0 + 1u, h - 1u);

    float3 c00 = clamp(float3(src.read(uint2(x0, y0)).rgb), 0.0f, 1.0f);
    float3 c10 = clamp(float3(src.read(uint2(x1, y0)).rgb), 0.0f, 1.0f);
    float3 c01 = clamp(float3(src.read(uint2(x0, y1)).rgb), 0.0f, 1.0f);
    float3 c11 = clamp(float3(src.read(uint2(x1, y1)).rgb), 0.0f, 1.0f);

    const float3 ky = float3(0.299000f, 0.587000f, 0.114000f);
    yDst.write(half4(half(dot(c00, ky)), 0.0h, 0.0h, 1.0h), uint2(x0, y0));
    if (x1 != x0) yDst.write(half4(half(dot(c10, ky)), 0.0h, 0.0h, 1.0h), uint2(x1, y0));
    if (y1 != y0) yDst.write(half4(half(dot(c01, ky)), 0.0h, 0.0h, 1.0h), uint2(x0, y1));
    if (x1 != x0 && y1 != y0) yDst.write(half4(half(dot(c11, ky)), 0.0h, 0.0h, 1.0h), uint2(x1, y1));

    float3 avg = (c00 + c10 + c01 + c11) * 0.25f;
    float cb = clamp(-0.168736f * avg.r - 0.331264f * avg.g + 0.500000f * avg.b + 0.5f, 0.0f, 1.0f);
    float cr = clamp( 0.500000f * avg.r - 0.418688f * avg.g - 0.081312f * avg.b + 0.5f, 0.0f, 1.0f);
    cbcrDst.write(half4(half(cb), half(cr), 0.0h, 1.0h), gid);
}

struct VideoConvertParams {
    uint2 dstSize;
    uint orientation; // CGImagePropertyOrientation rawValue (1..8)
    uint isVideo;     // 1 = NV12, 0 = BGRA
    float4x4 ycbcrToRGB;
};

static inline float2 orientedUV(float2 uv, uint orientation) {
    switch (orientation) {
        case 2u: return float2(1.0f - uv.x, uv.y);          // upMirrored
        case 3u: return float2(1.0f - uv.x, 1.0f - uv.y);   // down
        case 4u: return float2(uv.x, 1.0f - uv.y);          // downMirrored
        case 5u: return float2(uv.y, uv.x);                 // leftMirrored
        case 6u: return float2(uv.y, 1.0f - uv.x);          // right (90 CW)
        case 7u: return float2(1.0f - uv.y, 1.0f - uv.x);   // rightMirrored
        case 8u: return float2(1.0f - uv.y, uv.x);          // left (90 CCW)
        default: return uv;                                 // up
    }
}

static inline float3 sampleVideoRGB(
    float2 uv,
    constant VideoConvertParams& p,
    texture2d<float> rgbaTex,
    texture2d<float> yTex,
    texture2d<float> cbcrTex,
    texture3d<float> colors
) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 suv = orientedUV(uv, p.orientation);
    if (p.isVideo != 0u) {
        float y = yTex.sample(s, suv).r;
        float2 cbcr = cbcrTex.sample(s, suv).rg;
        return movieColor(colors, (p.ycbcrToRGB * float4(y, cbcr.x, cbcr.y, 1.0f)).rgb);
    }
    return clamp(rgbaTex.sample(s, suv).rgb, 0.0f, 1.0f);
}

// Converts a decoded movie frame (any YCbCr matrix/range and EXIF orientation) directly
// into GPUI's full-range BT.601 NV12 surface, without running the scene compositor.
kernel void liveVideoToNV12(
    texture2d<float> rgbaTex [[texture(0)]],
    texture2d<float> yTex [[texture(1)]],
    texture2d<float> cbcrTex [[texture(2)]],
    texture3d<float> colors [[texture(14)]],
    texture2d<half, access::write> yDst [[texture(3)]],
    texture2d<half, access::write> cbcrDst [[texture(4)]],
    constant VideoConvertParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint w = p.dstSize.x;
    uint h = p.dstSize.y;
    uint x0 = gid.x * 2u;
    uint y0 = gid.y * 2u;
    if (x0 >= w || y0 >= h) return;
    uint x1 = min(x0 + 1u, w - 1u);
    uint y1 = min(y0 + 1u, h - 1u);
    float2 inv = 1.0f / float2(float(w), float(h));

    float3 c00 = sampleVideoRGB((float2(float(x0), float(y0)) + 0.5f) * inv, p, rgbaTex, yTex, cbcrTex, colors);
    float3 c10 = sampleVideoRGB((float2(float(x1), float(y0)) + 0.5f) * inv, p, rgbaTex, yTex, cbcrTex, colors);
    float3 c01 = sampleVideoRGB((float2(float(x0), float(y1)) + 0.5f) * inv, p, rgbaTex, yTex, cbcrTex, colors);
    float3 c11 = sampleVideoRGB((float2(float(x1), float(y1)) + 0.5f) * inv, p, rgbaTex, yTex, cbcrTex, colors);

    const float3 ky = float3(0.299000f, 0.587000f, 0.114000f);
    yDst.write(half4(half(dot(c00, ky)), 0.0h, 0.0h, 1.0h), uint2(x0, y0));
    if (x1 != x0) yDst.write(half4(half(dot(c10, ky)), 0.0h, 0.0h, 1.0h), uint2(x1, y0));
    if (y1 != y0) yDst.write(half4(half(dot(c01, ky)), 0.0h, 0.0h, 1.0h), uint2(x0, y1));
    if (x1 != x0 && y1 != y0) yDst.write(half4(half(dot(c11, ky)), 0.0h, 0.0h, 1.0h), uint2(x1, y1));

    float3 avg = (c00 + c10 + c01 + c11) * 0.25f;
    float cb = clamp(-0.168736f * avg.r - 0.331264f * avg.g + 0.500000f * avg.b + 0.5f, 0.0f, 1.0f);
    float cr = clamp( 0.500000f * avg.r - 0.418688f * avg.g - 0.081312f * avg.b + 0.5f, 0.0f, 1.0f);
    cbcrDst.write(half4(half(cb), half(cr), 0.0h, 1.0h), gid);
}
