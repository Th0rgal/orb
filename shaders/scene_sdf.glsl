// LeanUI Unified Scene SDF + Glyph Atlas Shader (Vulkan 1.3 / GLSL 450)
// Premultiplied RGBA8 output with VK_BLEND_FACTOR_ONE / VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA.
// Supports instanced draws for:
//   kind = 0: SDF rounded rectangle fill (r4 per-corner radii)
//   kind = 1: SDF rounded rectangle border (asymmetric uvRect=(bt,br,bb,bl) + r4 radii)
//   kind = 2: Compute-blurred drop shadow mask composite (uAuxTex)
//   kind = 3: R8 coverage glyph / mask sample from 8-layer uAtlas
//   kind = 4: Premultiplied color glyph sample from 8-layer uAtlas
//   kind = 5: Rounded-rect premultiplied RGBA8 image quad (uImage) or solid placeholder
//   kind = 6: Two-stop CSS angled linear gradient in SDF rounded rect
//   kind = 7: Offscreen opacity layer composite from 4-layer uLayers
#version 450

layout(push_constant) uniform PushConstants {
    vec2 viewportSize;
    vec2 atlasSize;
    vec2 layerTexSize;
    vec2 imageTexSize;
} pc;

struct PrimInstance {
    ivec4 dstRect;     // (x, y, w, h) in device pixels
    ivec4 uvRect;      // (u, v, uw, vh) in source texels; for kind=1: (bt, br, bb, bl)
    ivec4 clipRect;    // (cx, cy, cw, ch) axis-aligned scissor in device pixels
    uvec4 radii;       // (tl, tr, br, bl) in device pixels
    uvec4 packedColor; // .x = 0xRRGGBBAA
                       // .y = kind (0..7) | (roundedClipIdx << 8)
                       // .z = aux0 (c1 / blur / atlasPageIdx / layerSlot / texSlot)
                       // .w = aux1 (layerAlpha[7:0] | angleDeg[23:8] | flags[31:24])
};

struct ClipNode {
    ivec4 rect;        // (x, y, w, h) in device pixels
    uvec4 radii;       // (tl, tr, br, bl) in device pixels
    uvec4 meta;        // .x = parentIdx (1-based; 0 = root)
};

layout(std430, set = 0, binding = 0) readonly buffer InstanceBuffer {
    PrimInstance instances[];
} ssbo;

layout(set = 0, binding = 1) uniform sampler2DArray uAtlas;

layout(std430, set = 0, binding = 2) readonly buffer ClipBuffer {
    ClipNode clips[];
} clipBuf;

layout(set = 0, binding = 3) uniform sampler2DArray uLayers;
layout(set = 0, binding = 4) uniform sampler2D uAuxTex;
// Prim.image texture (LeanUI ImageStore slot 0, e.g. the web view's frame); uvRect in its texels.
layout(set = 0, binding = 5) uniform sampler2D uImage;

#ifdef VERTEX_SHADER
layout(location = 0) out vec2 vFragCoord;
layout(location = 1) out vec2 vUV;
layout(location = 2) flat out uint vInstanceIndex;

void main() {
    uint idx = gl_InstanceIndex;
    PrimInstance inst = ssbo.instances[idx];
    vec2 corner = vec2(float(gl_VertexIndex & 1), float((gl_VertexIndex >> 1) & 1));
    vec2 pos = vec2(inst.dstRect.xy) + corner * vec2(inst.dstRect.zw);
    vec2 ndc = (pos / max(pc.viewportSize, vec2(1.0))) * 2.0 - 1.0;
    gl_Position = vec4(ndc, 0.0, 1.0);
    vFragCoord = pos;
    uint kind = inst.packedColor.y & 0xFFu;
    if (kind == 2u) {
        vUV = (vec2(inst.uvRect.xy) + corner * vec2(inst.uvRect.zw)) / max(pc.imageTexSize, vec2(1.0));
    } else if (kind == 5u) {
        // Unused: the fragment stage picks its texel from gl_FragCoord with integer arithmetic.
        vUV = vec2(0.0);
    } else if (kind == 7u) {
        vUV = pos / max(pc.layerTexSize, vec2(1.0));
    } else {
        vUV = (vec2(inst.uvRect.xy) + corner * vec2(inst.uvRect.zw)) / max(pc.atlasSize, vec2(1.0));
    }
    vInstanceIndex = idx;
}
#endif

#ifdef FRAGMENT_SHADER
layout(location = 0) in vec2 vFragCoord;
layout(location = 1) in vec2 vUV;
layout(location = 2) flat in uint vInstanceIndex;
layout(location = 0) out vec4 outColor;

vec4 unpackRGBA(uint c) {
    return vec4(
        float((c >> 24u) & 0xFFu) / 255.0,
        float((c >> 16u) & 0xFFu) / 255.0,
        float((c >>  8u) & 0xFFu) / 255.0,
        float( c         & 0xFFu) / 255.0
    );
}

float sdRoundedBox16(vec2 p, vec2 b, vec4 r) {
    vec2 rSel = (p.x >= 0.0) ? r.yz : r.xw; // (tr, br) vs (tl, bl)
    float rawRad = floor((p.y >= 0.0) ? rSel.y : rSel.x);
    float maxR = floor(min(b.x, b.y));
    float rad = floor(min(rawRad, maxR));
    vec2 b16 = round(b * 16.0);
    vec2 p16 = round(abs(p * 16.0));
    float rad16 = rad * 16.0;
    vec2 q16 = p16 - b16 + vec2(rad16);
    vec2 m16 = max(q16, vec2(0.0));
    float maxM = max(m16.x, m16.y);
    float outLen16;
    bool isCircleCap = (rad <= 1.0) || (rawRad > maxR) || (b16.x == b16.y && rawRad >= maxR);
    // Circle caps inset the radius by 0.5 px (8 in 1/16 px) so the 1 px AA ramp sits inside dstRect.
    // Straight rectangles (rad == 0) stay razor-sharp: rad16 is untouched.
    float radEff16 = (isCircleCap && rad >= 2.0) ? rad16 - 8.0 : rad16;
    if (maxM >= rad16 + 16.0) {
        outLen16 = maxM;
    } else if (isCircleCap && maxM < 46341.0) {
        // Exact floor(sqrt(d2)) in 32-bit integers (d2 < 2^32 here): float32 squares round, and
        // accepted a root one too large near 4161^2, off the CPU rasterizer's isqrt.
        uint ux = uint(m16.x), uy = uint(m16.y);
        uint d2 = ux * ux + uy * uy;
        uint s = uint(floor(sqrt(float(d2))));
        for (int adj = 0; adj < 2; ++adj) {
            if (s * s > d2) s -= 1u;
            if ((s + 1u) * (s + 1u) <= d2) s += 1u;
        }
        outLen16 = float(s);
    } else if (isCircleCap) {
        outLen16 = floor(sqrt(dot(m16, m16)));
    } else {
        uint ux = uint(m16.x), uy = uint(m16.y);
        uint sx = ux * ux, sy = uy * uy;
        uint hx, lx, hy, ly, carry;
        umulExtended(sx, sx, hx, lx);
        umulExtended(sy, sy, hy, ly);
        uint lo = uaddCarry(lx, ly, carry);
        uint hi = hx + hy + carry;
        uint k = uint(floor(sqrt(sqrt(float(sx) * float(sx) + float(sy) * float(sy)))));
        for (int adj = 0; adj < 2; ++adj) {
            if (k > 0u) {
                uint k2 = k * k, kh, kl;
                umulExtended(k2, k2, kh, kl);
                if (kh > hi || (kh == hi && kl > lo)) k -= 1u;
            }
            uint kp = k + 1u, kp2 = kp * kp, kph, kpl;
            umulExtended(kp2, kp2, kph, kpl);
            if (kph < hi || (kph == hi && kpl <= lo)) k = kp;
        }
        outLen16 = float(k);
    }
    return min(max(q16.x, q16.y), 0.0) + outLen16 - radEff16;
}

float covOut16(float d16) {
    if (d16 <= -8.0) return 1.0;
    if (d16 >= 8.0) return 0.0;
    return floor((8.0 - d16) * 255.0 / 16.0) / 255.0;
}

float covIn16(float d16) {
    if (d16 >= 8.0) return 1.0;
    if (d16 <= -8.0) return 0.0;
    return floor((d16 + 8.0) * 255.0 / 16.0) / 255.0;
}

void main() {
    PrimInstance inst = ssbo.instances[vInstanceIndex];
    vec2 fragPos = gl_FragCoord.xy;
    if (fragPos.x < float(inst.clipRect.x) ||
        fragPos.y < float(inst.clipRect.y) ||
        fragPos.x >= float(inst.clipRect.x + inst.clipRect.z) ||
        fragPos.y >= float(inst.clipRect.y + inst.clipRect.w)) {
        discard;
    }

    float clipCov = 1.0;
    uint clipIdx = inst.packedColor.y >> 8u;
    for (int step = 0; step < 8 && clipIdx != 0u; ++step) {
        ClipNode cn = clipBuf.clips[clipIdx - 1u];
        vec2 cHalf = 0.5 * vec2(cn.rect.zw);
        vec2 cCenter = vec2(cn.rect.xy) + cHalf;
        float dClip16 = sdRoundedBox16(fragPos - cCenter, cHalf, vec4(cn.radii));
        clipCov *= covOut16(dClip16);
        if (clipCov <= 0.0) {
            discard;
        }
        clipIdx = cn.meta.x;
    }

    vec4 baseColor = unpackRGBA(inst.packedColor.x);
    uint kind = inst.packedColor.y & 0xFFu;
    float layerAlpha = float(inst.packedColor.w & 0xFFu) / 255.0;
    vec2 halfSize = 0.5 * vec2(inst.dstRect.zw);
    vec2 center = vec2(inst.dstRect.xy) + halfSize;
    vec2 p = fragPos - center;

    if (kind == 0u) {
        float cov = covOut16(sdRoundedBox16(p, halfSize, vec4(inst.radii))) * clipCov;
        float effA = baseColor.a * cov * layerAlpha;
        outColor = vec4(baseColor.rgb * effA, effA);
    } else if (kind == 1u) {
        vec4 bw = vec4(inst.uvRect); // (bt, br, bb, bl)
        float bt = bw.x, brW = bw.y, bbW = bw.z, blW = bw.w;
        vec2 innerHalf = max(halfSize - 0.5 * vec2(blW + brW, bt + bbW), vec2(0.0));
        vec2 pInner = p - 0.5 * vec2(blW - brW, bt - bbW);
        vec4 innerRadii = max(
            vec4(inst.radii) - vec4(max(bt, blW), max(bt, brW), max(bbW, brW), max(bbW, blW)),
            vec4(0.0)
        );
        float cOut = covOut16(sdRoundedBox16(p, halfSize, vec4(inst.radii)));
        float cIn = covIn16(sdRoundedBox16(pInner, innerHalf, innerRadii));
        float cov = cOut * cIn * clipCov;
        float effA = baseColor.a * cov * layerAlpha;
        outColor = vec4(baseColor.rgb * effA, effA);
    } else if (kind == 2u) {
        float cov = texture(uAuxTex, vUV).a * clipCov;
        float effA = baseColor.a * cov * layerAlpha;
        outColor = vec4(baseColor.rgb * effA, effA);
    } else if (kind == 3u) {
        uint pageIdx = clamp(inst.packedColor.z, 0u, 7u);
        float cov = texture(uAtlas, vec3(vUV, float(pageIdx))).a * clipCov;
        float effA = baseColor.a * cov * layerAlpha;
        outColor = vec4(baseColor.rgb * effA, effA);
    } else if (kind == 4u) {
        uint pageIdx = clamp(inst.packedColor.z, 0u, 7u);
        vec4 tex = texture(uAtlas, vec3(vUV, float(pageIdx)));
        float modA = baseColor.a * clipCov * layerAlpha;
        outColor = vec4(tex.rgb * modA, tex.a * modA);
    } else if (kind == 5u) {
        float cov = covOut16(sdRoundedBox16(p, halfSize, vec4(inst.radii))) * clipCov;
        if (inst.uvRect.z > 0 && inst.uvRect.w > 0) {
            // Clamped-to-src bilinear, same fixed-point rule as the CPU rasterizer (Vulkan.lean
            // drawImage): u256 = ((2 d + 1) n * 128) / dstSize - 128, clamped to [0, (n - 1) * 256],
            // i0 = u256 >> 8, i1 = min(n - 1, i0 + 1), f = u256 & 255. d is the pixel offset in dst,
            // taken from gl_FragCoord (exact framebuffer pixels, unlike the float-interpolated quad).
            // Both taps stay inside [src, src + n - 1], so atlas neighbors never bleed in.
            // Pixels outside the integer dst are the CPU's too: none. GLSL `int` is 32-bit.
            // RasterImage.dstFits keeps dstSize <= 2^22 and scaleFits keeps
            // numer = (2 d + 1) n < 2^31, so the exact quotient splits in signed 32-bit with no
            // int64 and no shaderInt64 capability (vkCreateDevice does not enable it):
            //   ((2 d + 1) n * 128) / dstSize = q * 128 + (rem * 128) / dstSize
            //   q = numer / dstSize, and 0 <= q * dstSize <= numer < 2^31, so that product
            //   never overflows signed 32-bit int;
            //   rem = numer - q * dstSize, and 0 <= rem < dstSize <= 2^22, so rem * 128 < 2^29.
            ivec2 d = ivec2(gl_FragCoord.xy) - inst.dstRect.xy;
            if (any(lessThan(d, ivec2(0))) || any(greaterThanEqual(d, inst.dstRect.zw))) discard;
            ivec2 n = inst.uvRect.zw;
            ivec2 dstSize = max(inst.dstRect.zw, ivec2(1));
            ivec2 numer = (2 * d + 1) * n;
            ivec2 q = numer / dstSize;
            ivec2 rem = numer - q * dstSize;
            ivec2 raw = q * 128 + (rem * 128) / dstSize;
            ivec2 u256 = min((n - 1) * 256, max(ivec2(0), raw - 128));
            ivec2 i0 = u256 >> 8;
            ivec2 i1 = min(n - 1, i0 + 1);
            ivec2 f = u256 & 255;
            ivec2 base = inst.uvRect.xy;
            vec4 c00 = texelFetch(uImage, base + i0, 0);
            vec4 c10 = texelFetch(uImage, base + ivec2(i1.x, i0.y), 0);
            vec4 c01 = texelFetch(uImage, base + ivec2(i0.x, i1.y), 0);
            vec4 c11 = texelFetch(uImage, base + i1, 0);
            // Same truncating integer blend as Vulkan.lean drawImage. A float weight sum rounds
            // to the next unorm and disagrees with the CPU by 1 on exact DMA-BUF imports.
            ivec4 b00 = ivec4(round(c00 * 255.0));
            ivec4 b10 = ivec4(round(c10 * 255.0));
            ivec4 b01 = ivec4(round(c01 * 255.0));
            ivec4 b11 = ivec4(round(c11 * 255.0));
            ivec4 w = ivec4((256 - f.x) * (256 - f.y), f.x * (256 - f.y),
                            (256 - f.x) * f.y, f.x * f.y);
            ivec4 acc = (b00 * w.x + b10 * w.y + b01 * w.z + b11 * w.w) / 65536;
            vec4 tex = vec4(acc) / 255.0;
            float modA = cov * layerAlpha;
            outColor = vec4(tex.rgb * modA, tex.a * modA);
        } else {
            float effA = baseColor.a * cov * layerAlpha;
            outColor = vec4(baseColor.rgb * effA, effA);
        }
    } else if (kind == 6u) {
        vec4 c1 = unpackRGBA(inst.packedColor.z);
        float angleDeg = float((inst.packedColor.w >> 8u) & 0xFFFFu);
        float rad = radians(mod(angleDeg, 360.0));
        vec2 dir = vec2(sin(rad), -cos(rad));
        float halfLen = max(abs(dir.x) * halfSize.x + abs(dir.y) * halfSize.y, 1e-4);
        float t = clamp(dot(p, dir) / (2.0 * halfLen) + 0.5, 0.0, 1.0);
        vec4 gradCol = mix(baseColor, c1, t);
        float cov = covOut16(sdRoundedBox16(p, halfSize, vec4(inst.radii))) * clipCov;
        float effA = gradCol.a * cov * layerAlpha;
        outColor = vec4(gradCol.rgb * effA, effA);
    } else {
        uint layerSlot = clamp(inst.packedColor.z, 0u, 3u);
        vec4 tex = texture(uLayers, vec3(vUV, float(layerSlot)));
        float modA = layerAlpha * clipCov;
        outColor = vec4(tex.rgb * modA, tex.a * modA);
    }
}
#endif
