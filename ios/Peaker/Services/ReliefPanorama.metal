#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The shaded landscape under the peak finder's outlines: for every screen pixel, the direction it looks in, looked up
// in the panorama picture made by `ReliefPanorama` (PeakerKit), which holds the same mapping and colours for saved
// pictures; keep both in step. World axes: x north, y west, z up; `focal` and `center` in points.
[[ stitchable ]] half4 reliefPanorama(float2 position, half4 color, float3 forward, float3 right, float3 up,
                                      float focal, float2 center, texture2d<half> panorama)
{
    constexpr sampler smooth(coord::normalized, s_address::repeat, t_address::clamp_to_edge, filter::linear);
    float3 d = normalize(forward * focal + right * (position.x - center.x) - up * (position.y - center.y));

    float azimuth = atan2(-d.y, d.x) / (2.0 * M_PI_F);
    float altitude = asin(clamp(d.z, -1.0, 1.0)) * 180.0 / M_PI_F;
    // Column centres lie on whole steps of the azimuth; rows are finer towards the horizon.
    float u = azimuth + 0.5 / float(panorama.get_width());
    float v = 0.5 - 0.5 * altitude / (abs(altitude) + 30.0) * (120.0 / 90.0);
    float3 s = float3(panorama.sample(smooth, float2(u, v)).rgb);  // light, haze, terrain

    float3 dark = float3(0.045, 0.06, 0.10), bright = float3(0.46, 0.55, 0.68), air = float3(0.36, 0.45, 0.59);
    float3 near = mix(dark, bright, smoothstep(0.15, 1.0, s.r)) * (0.5 + 0.5 * smoothstep(0.0, 0.07, s.g));
    float alpha = smoothstep(0.25, 0.75, s.b);
    return half4(half3(mix(near, air, 0.62 * s.g) * alpha), half(alpha)) * color.a;
}
