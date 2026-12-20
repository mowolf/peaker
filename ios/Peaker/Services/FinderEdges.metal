#include <metal_stdlib>
using namespace metal;

// Outlines for the peak finder's 3D terrain (`FinderEdges.swift`), drawn after RealityKit has rendered the frame:
// a dark line on the near side wherever the depth jumps (a ridge in front of the slopes behind it, the skyline), as
// in a drawn panorama. Inverse distance is linear across a plane on screen, so its second difference is ~0 on any
// slope and large only at such a jump; the line sits on the nearer side (the neighbour is much farther than a
// straight continuation). Lines are lighter far away.
// params: x, y the projection's z terms (distance = x / (depth + y), in scene km; works for normal and reversed
// depth), z line strength 0…1.

static float inverseDistance(depth2d<float, access::read> depth, int2 p, float2 scale, float4 params) {
    float2 limit = float2(depth.get_width() - 1, depth.get_height() - 1);
    uint2 q = uint2(clamp((float2(p) + 0.5) * scale, float2(0.0), limit));
    return (depth.read(q) + params.y) / params.x;
}

kernel void finderEdges(texture2d<half, access::read> source [[texture(0)]],
                        depth2d<float, access::read> depth [[texture(1)]],
                        texture2d<half, access::write> target [[texture(2)]],
                        constant float4 &params [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]])
{
    uint width = target.get_width(), height = target.get_height();
    if (gid.x >= width || gid.y >= height) return;
    half4 color = source.read(gid);
    float2 scale = float2(depth.get_width(), depth.get_height()) / float2(width, height);
    int2 p = int2(gid);
    float c = inverseDistance(depth, p, scale, params);
    float edge = 0.0;
    for (int r = 1; r <= 2; r++) {
        float left = inverseDistance(depth, p - int2(r, 0), scale, params);
        float right = inverseDistance(depth, p + int2(r, 0), scale, params);
        float up = inverseDistance(depth, p - int2(0, r), scale, params);
        float down = inverseDistance(depth, p + int2(0, r), scale, params);
        float ex = (2.0 * c - left - right) / max(c, 1e-9);
        float ey = (2.0 * c - up - down) / max(c, 1e-9);
        edge = max(edge, max(ex, ey));
    }
    float distance = 1.0 / max(c, 1e-9);
    float alpha = smoothstep(0.06, 0.3, edge) * mix(0.8, 0.3, saturate(distance / 120.0)) * saturate(params.z);
    half3 ink = half3(0.09, 0.10, 0.13);
    target.write(half4(mix(color.rgb, ink, half(alpha)), color.a), gid);
}
