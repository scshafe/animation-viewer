// The prototype's own outline for 3D models (docs/design-3d.md, part 3): a screen
// pass that reads the finished picture, finds the model against the page colour
// and draws a line of constant pixel width around its silhouette. It reads only
// the picture, so it does not care about skinning or what the file contains.
#include <metal_stdlib>
using namespace metal;

struct OutlineVertexIn {
    // SCNVertexSemanticPosition is 0.
    float4 position [[attribute(0)]];
};

struct OutlineVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex OutlineVertexOut outlineVertex(OutlineVertexIn in [[stage_in]]) {
    OutlineVertexOut out;
    out.position = in.position;
    out.uv = float2(in.position.x * 0.5 + 0.5, 0.5 - in.position.y * 0.5);
    return out;
}

// 1 where the pixel is the model, 0 where it is the page colour.
static float modelMask(float4 color, float4 page) {
    return smoothstep(0.02, 0.12, distance(color.rgb, page.rgb));
}

fragment float4 outlineFragment(OutlineVertexOut in [[stage_in]],
                                texture2d<float, access::sample> colorSampler [[texture(0)]],
                                constant float &radius [[buffer(0)]],
                                constant float4 &outlineColor [[buffer(1)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float4 here = colorSampler.sample(s, in.uv);
    // The page colour is whatever the picture shows in its corner.
    float4 page = colorSampler.sample(s, float2(0.002, 0.002));
    float onModel = modelMask(here, page);
    if (onModel > 0.999) {
        return here;
    }
    // If the values did not arrive, still draw something visible and plain.
    float r = (radius >= 0.5 && radius <= 40.0) ? radius : 6.0;
    float4 ink = (outlineColor.a > 0.5) ? float4(outlineColor.rgb, 1.0) : float4(0.08, 0.08, 0.10, 1.0);
    float2 texel = 1.0 / float2(colorSampler.get_width(), colorSampler.get_height());
    float cover = 0.0;
    for (int ring = 1; ring <= 4; ring++) {
        float rr = r * float(ring) / 4.0;
        for (int k = 0; k < 12; k++) {
            float angle = 6.2831853 * float(k) / 12.0;
            float2 offset = float2(cos(angle), sin(angle)) * rr * texel;
            cover = max(cover, modelMask(colorSampler.sample(s, in.uv + offset), page));
        }
    }
    float4 edge = mix(here, ink, cover);
    return mix(edge, here, onModel);
}
