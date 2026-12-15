import Foundation

/// Metal shading language source, compiled at launch via
/// `MTLDevice.makeLibrary(source:)` so the app does not depend on the
/// downloadable Metal Toolchain component of Xcode.
let metalShaderSource = """
#include <metal_stdlib>
using namespace metal;

// MARK: - Shared layouts (mirrored in SnowSimulation.swift)

struct FlakeRenderData {
    float x, y, size, alpha, rot, depth;
};

struct ColumnRenderData {
    float x, y, w, h, seed, alpha, settle;
};

struct RenderUniforms {
    float2 viewportPoints;   // drawable size in points (y-down space of the sim)
    float pointToPixel;      // contentsScale
};

// MARK: - Flakes

struct FlakeVSOut {
    float4 position [[position]];
    float2 uv;        // -1..1 across the quad
    float alpha;
    float rot;
    float depth;
};

vertex FlakeVSOut flakeVS(uint vid [[vertex_id]],
                          uint iid [[instance_id]],
                          constant FlakeRenderData* flakes [[buffer(0)]],
                          constant RenderUniforms& u [[buffer(1)]]) {
    // Triangle strip: 0:(-1,-1) 1:(1,-1) 2:(-1,1) 3:(1,1)
    float2 corner = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
    constant FlakeRenderData& f = flakes[iid];
    float2 p = float2(f.x, f.y) + corner * f.size * 0.5;
    float2 pixel = p * u.pointToPixel;
    float2 viewportPx = u.viewportPoints * u.pointToPixel;
    float2 ndc = float2(pixel.x / viewportPx.x * 2.0 - 1.0,
                        1.0 - pixel.y / viewportPx.y * 2.0);
    FlakeVSOut o;
    o.position = float4(ndc, 0.0, 1.0);
    o.uv = corner;
    o.alpha = f.alpha;
    o.rot = f.rot;
    o.depth = f.depth;
    return o;
}

fragment float4 flakeFS(FlakeVSOut in [[stage_in]]) {
    float r = length(in.uv);
    if (r > 1.0) discard_fragment();
    float ang = atan2(in.uv.y, in.uv.x) + in.rot;
    // Soft snowy puff: mostly round body, faint six-fold hint, glowing core.
    float arms = 0.85 + 0.15 * cos(ang * 6.0);
    float body = smoothstep(1.0, 0.35, r * (2.0 - arms));
    float core = smoothstep(0.5, 0.0, r);
    float a = clamp(body * 0.55 + core * 0.5, 0.0, 1.0) * in.alpha;
    // Far flakes are a touch dimmer and bluer: cheap atmospheric depth.
    float3 col = mix(float3(0.82, 0.88, 0.98), float3(1.0, 1.0, 1.0), in.depth);
    return float4(col, a);
}

// MARK: - Accumulated snow columns

struct ColumnVSOut {
    float4 position [[position]];
    float2 localPx;    // pixel-space position inside the quad
    float2 quadSizePx;
    float seed;
    float alpha;
    float settle;      // 0 = window cap, 1 = ground drift
};

vertex ColumnVSOut columnVS(uint vid [[vertex_id]],
                            uint iid [[instance_id]],
                            constant ColumnRenderData* columns [[buffer(0)]],
                            constant RenderUniforms& u [[buffer(1)]]) {
    float2 corner = float2((vid & 1) ? 1.0 : 0.0, (vid & 2) ? 1.0 : 0.0);
    constant ColumnRenderData& c = columns[iid];
    float2 p = float2(c.x, c.y) + corner * float2(c.w, c.h);
    float2 pixel = p * u.pointToPixel;
    float2 viewportPx = u.viewportPoints * u.pointToPixel;
    float2 ndc = float2(pixel.x / viewportPx.x * 2.0 - 1.0,
                        1.0 - pixel.y / viewportPx.y * 2.0);
    ColumnVSOut o;
    o.position = float4(ndc, 0.0, 1.0);
    o.localPx = corner * float2(c.w, c.h) * u.pointToPixel;
    o.quadSizePx = float2(c.w, c.h) * u.pointToPixel;
    o.seed = c.seed;
    o.alpha = c.alpha;
    o.settle = c.settle;
    return o;
}

static float snowHash(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
}

fragment float4 columnFS(ColumnVSOut in [[stage_in]]) {
    float2 p = in.localPx;
    float h = in.quadSizePx.y;

    // Powdery irregular snow line: two octaves of value noise shift the
    // top edge a few pixels so it never reads as a straight ruler cut.
    float n1 = snowHash(float2(in.seed * 517.0, floor(p.x / 3.0)));
    float n2 = snowHash(float2(in.seed * 977.0, floor(p.x / 7.0)));
    float edgeNoise = (n1 - 0.5) * 2.4 + (n2 - 0.5) * 3.4;
    float topSoft = smoothstep(edgeNoise, edgeNoise + 4.5, p.y);
    if (topSoft < 0.004) discard_fragment();

    // Bright top surface, slightly cooler and softer toward the base.
    float t = clamp(p.y / max(h, 1.0), 0.0, 1.0);
    float3 col = mix(float3(1.0, 1.0, 1.0), float3(0.84, 0.90, 0.99), t);
    float a = mix(0.99, 0.90, t);

    // Window caps dissolve into the window content below instead of
    // ending in a hard line; the ground drift stays dense.
    float bottomFade = 1.0;
    if (in.settle < 0.5) {
        bottomFade = smoothstep(0.0, 4.0, h - p.y) * 0.35 + 0.65;
    }

    // Fine grain texture — no vertical striping.
    float grain = snowHash(floor(p / 2.0) + in.seed * 131.0);
    col *= 0.97 + 0.03 * grain;

    // Sparse glints.
    float sparkle = snowHash(floor(p * 0.8) + in.seed * 913.0);
    if (sparkle > 0.992) {
        col = float3(1.0);
        a = 1.0;
    }

    return float4(col, a * topSoft * bottomFade * in.alpha);
}
"""
