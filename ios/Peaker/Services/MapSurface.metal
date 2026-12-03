#include <metal_stdlib>
#include <RealityKit/RealityKit.h>
using namespace metal;

// The map's terrain layers: the style texture (colour, shading, land cover) with contours and country borders
// drawn per screen pixel on top, so they stay sharp at any zoom. The line data comes from `MapLines.texture`
// (PeakerKit, MapStyle.swift): R/G (height + 500 m) << 2 | kind of ground, B distance to a border.
// Custom parameter: x contour interval (m), y contours shown (0/1), z every n-th contour is an index contour.

constant float heightOffset = 500.0;
constant float borderLimit = 12.0;

struct LineSample {
    float height;
    float land;  // 0 water, 0.5 land without downloaded data, 1 downloaded land
    float border;
};

static LineSample decode(half4 t) {
    float packed = round(float(t.r) * 255.0) * 256.0 + round(float(t.g) * 255.0);
    float kind = fmod(packed, 4.0);
    LineSample s;
    s.height = floor(packed / 4.0) - heightOffset;
    s.land = kind * 0.5;
    s.border = float(t.b) * borderLimit;
    return s;
}

[[visible]]
void mapSurface(realitykit::surface_parameters params)
{
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    constexpr sampler nearestSampler(coord::normalized, address::clamp_to_edge, filter::nearest);

    float2 uv = params.geometry().uv0();
    uv.y = 1.0 - uv.y;
    float3 color = float3(params.textures().base_color().sample(linearSampler, uv).rgb);
    float4 custom = params.uniforms().custom_parameter();

    // Bilinear interpolation by hand: the packed values can't be filtered by the sampler.
    auto lines = params.textures().custom();
    float2 size = float2(lines.get_width(), lines.get_height());
    float2 p = uv * size - 0.5;
    float2 cell = floor(p);
    float2 f = p - cell;
    float2 t00 = (cell + 0.5) / size;
    float2 dx = float2(1.0 / size.x, 0.0), dy = float2(0.0, 1.0 / size.y);
    LineSample a = decode(lines.sample(nearestSampler, t00));
    LineSample b = decode(lines.sample(nearestSampler, t00 + dx));
    LineSample c = decode(lines.sample(nearestSampler, t00 + dy));
    LineSample d = decode(lines.sample(nearestSampler, t00 + dx + dy));
    float height = mix(mix(a.height, b.height, f.x), mix(c.height, d.height, f.x), f.y);
    float land = mix(mix(a.land, b.land, f.x), mix(c.land, d.land, f.x), f.y);
    float border = mix(mix(a.border, b.border, f.x), mix(c.border, d.border, f.x), f.y);

    // Derivatives outside any branch.
    float interval = max(custom.x, 1.0);
    float level = height / interval;
    float levelsPerPixel = max(fwidth(level), 1e-5);
    float2 texels = fwidth(p);
    float texelsPerPixel = max(max(texels.x, texels.y), 1e-4);

    // Line colours in linear RGB: brown on downloaded land, grey elsewhere.
    float3 brown = float3(0.10, 0.051, 0.027);
    float3 grey = float3(0.06, 0.06, 0.06);
    float3 lineColor = mix(grey, brown, saturate((land - 0.5) * 2.0));
    float onLand = saturate(land * 4.0 - 1.0);

    if (custom.y > 0.5) {
        float n = round(level);
        float distance = abs(level - n) / levelsPerPixel;  // pixels to the nearest contour
        bool isIndex = fmod(abs(n), max(custom.z, 1.0)) < 0.5;
        float halfWidth = isIndex ? 1.1 : 0.65;
        float coverage = saturate(halfWidth + 0.5 - distance);
        // Where contours crowd (cliffs, far away) the ordinary ones fade out first, then the index ones.
        float spacing = (isIndex ? max(custom.z, 1.0) : 1.0) / levelsPerPixel;
        float fade = saturate((spacing - 4.0) / 4.0);
        float alpha = coverage * fade * (isIndex ? 0.6 : 0.4) * onLand;
        color = mix(color, lineColor, alpha);
    }

    // Borders: about 3 pixels wide, at least ~1.6 texture pixels when zoomed in close.
    float borderPixels = border / texelsPerPixel;
    float borderHalf = max(1.5, 0.8 / texelsPerPixel);
    float borderAlpha = saturate(borderHalf + 0.5 - borderPixels) * step(border, borderLimit - 0.5) * 0.8 * onLand;
    color = mix(color, lineColor, borderAlpha);

    // Unlit: RealityKit shows the emissive colour; the base colour is set too, to the same.
    params.surface().set_emissive_color(half3(color));
    params.surface().set_base_color(half3(color));
}
