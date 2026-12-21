#include <metal_stdlib>
#include <RealityKit/RealityKit.h>
using namespace metal;

// The map's terrain layers: the style texture (colour, shading, land cover) with contours, rivers and country
// borders drawn per screen pixel on top, so they stay sharp at any zoom. The line data comes from
// `MapLines.texture` (PeakerKit, MapStyle.swift): R/G (height + 500 m) << 2 | kind of ground, B distance to a
// border, A distance to a river or stream (low 7 bits; top bit: stream).
// Custom parameter: x contour interval (m), y flags (1 contours, 2 rivers), z every n-th contour is an index
// contour, w metres per texture pixel.

constant float heightOffset = 500.0;
constant float borderLimit = 12.0;
constant float waterLimit = 8.0;

struct LineSample {
    float height;
    float land;  // 0 water, 0.5 land without downloaded data, 1 downloaded land
    float border;
    float water;   // texture pixels to the nearest river or stream
    float stream;  // 1 if that is a stream
};

static LineSample decode(float4 t) {
    float packed = round(float(t.r) * 255.0) * 256.0 + round(float(t.g) * 255.0);
    float kind = fmod(packed, 4.0);
    LineSample s;
    s.height = floor(packed / 4.0) - heightOffset;
    s.land = kind * 0.5;
    s.border = float(t.b) * borderLimit;
    float w = round(float(t.a) * 255.0);
    s.stream = step(128.0, w);
    s.water = (w - 128.0 * s.stream) / 127.0 * waterLimit;
    return s;
}

// Contours, rivers and country borders from the line data, drawn per screen pixel over `color` (shared by the map
// and the peak finder's terrain). `flags`: 1 contours, 2 rivers; borders always.
template <typename Lines>
static float3 drawLines(float3 color, Lines lines, float2 uv, float interval, int flags, float indexEvery,
                        float metresPerTexel)
{
    constexpr sampler nearestSampler(coord::normalized, address::clamp_to_edge, filter::nearest);

    // Bilinear interpolation by hand: the packed values can't be filtered by the sampler.
    float2 size = float2(lines.get_width(), lines.get_height());
    float2 p = uv * size - 0.5;
    float2 cell = floor(p);
    float2 f = p - cell;
    float2 t00 = (cell + 0.5) / size;
    float2 dx = float2(1.0 / size.x, 0.0), dy = float2(0.0, 1.0 / size.y);
    LineSample a = decode(float4(lines.sample(nearestSampler, t00)));
    LineSample b = decode(float4(lines.sample(nearestSampler, t00 + dx)));
    LineSample c = decode(float4(lines.sample(nearestSampler, t00 + dy)));
    LineSample d = decode(float4(lines.sample(nearestSampler, t00 + dx + dy)));
    float height = mix(mix(a.height, b.height, f.x), mix(c.height, d.height, f.x), f.y);
    float land = mix(mix(a.land, b.land, f.x), mix(c.land, d.land, f.x), f.y);
    float border = mix(mix(a.border, b.border, f.x), mix(c.border, d.border, f.x), f.y);
    float water = mix(mix(a.water, b.water, f.x), mix(c.water, d.water, f.x), f.y);
    float stream = mix(mix(a.stream, b.stream, f.x), mix(c.stream, d.stream, f.x), f.y);

    // Derivatives outside any branch.
    interval = max(interval, 1.0);
    indexEvery = max(indexEvery, 1.0);
    float level = height / interval;
    float levelsPerPixel = max(fwidth(level), 1e-5);
    float2 texels = fwidth(p);
    float texelsPerPixel = max(max(texels.x, texels.y), 1e-4);

    // Line colours (linear RGB): contours black, rivers light blue, borders dark blue.
    float3 contourColor = float3(0.0, 0.0, 0.0);
    float3 waterColor = float3(0.12, 0.29, 0.46);
    float3 borderColor = float3(0.02, 0.13, 0.69);
    float onLand = saturate(land * 4.0 - 1.0);
    float metresPerPixel = max(metresPerTexel, 1.0) * texelsPerPixel;

    if ((flags & 1) != 0) {
        float n = round(level);
        float distance = abs(level - n) / levelsPerPixel;  // pixels to the nearest contour
        bool isIndex = fmod(abs(n), indexEvery) < 0.5;
        float halfWidth = isIndex ? 1.1 : 0.65;
        float coverage = saturate(halfWidth + 0.5 - distance);
        // Where contours crowd (cliffs, far away) the ordinary ones fade out first, then the index ones.
        float spacing = (isIndex ? indexEvery : 1.0) / levelsPerPixel;
        float fade = saturate((spacing - 4.0) / 4.0);
        float alpha = coverage * fade * (isIndex ? 0.5 : 0.3) * onLand;
        color = mix(color, contourColor, alpha);
    }

    // The unsigned distance field can't resolve arbitrarily narrow strokes. Keep a
    // soft edge at close zoom so diagonal lines stay connected without a thick blue core.
    if ((flags & 2) != 0) {
        float halfWidth = mix(max(0.85, 8.0 / metresPerPixel), max(0.5, 2.0 / metresPerPixel), stream);
        float edge = max(halfWidth * texelsPerPixel, 0.75);
        float feather = max(0.5 * texelsPerPixel, 0.45);
        float coverage = 1.0 - smoothstep(max(0.0, edge - feather), edge + feather, water);
        float shown = mix(saturate((1500.0 - metresPerPixel) / 750.0), saturate((45.0 - metresPerPixel) / 25.0), stream);
        // The distance field ends `waterLimit` texture pixels from a line. Where a screen pixel spans several of
        // them (far away in a tilted view) the stroke would reach past that end and fill the whole band evenly:
        // a thick, hard-edged blue ribbon. Fade the line out before its edge gets there.
        float fits = saturate((waterLimit - 0.3 - (edge + feather)) / 2.0);
        float waterAlpha = coverage * step(water, waterLimit - 0.3) * shown * fits * mix(0.48, 0.28, stream) * onLand;
        color = mix(color, waterColor, waterAlpha);
    }

    // Borders: about 3 pixels wide, at least ~1.6 texture pixels when zoomed in close.
    float borderPixels = border / texelsPerPixel;
    float borderHalf = max(1.5, 0.8 / texelsPerPixel);
    float borderAlpha = saturate(borderHalf + 0.5 - borderPixels) * step(border, borderLimit - 0.5) * 0.8 * onLand;
    return mix(color, borderColor, borderAlpha);
}

[[visible]]
void mapSurface(realitykit::surface_parameters params)
{
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

    float2 uv = params.geometry().uv0();
    uv.y = 1.0 - uv.y;
    float3 color = float3(params.textures().base_color().sample(linearSampler, uv).rgb);
    float4 custom = params.uniforms().custom_parameter();
    color = drawLines(color, params.textures().custom(), uv, custom.x, int(round(custom.y)), custom.z, custom.w);

    // Unlit: RealityKit shows the emissive colour; the base colour is set too, to the same.
    params.surface().set_emissive_color(half3(color));
    params.surface().set_base_color(half3(color));
}

// MARK: - Peak finder terrain view (FinderScene)

// Both shaders share the custom parameter: xyz the direction to the sun (scene axes: x east, y up, z south), w how
// much daylight there is (0 at night, 1 by day) plus 2 × the line flags (1 contours, 2 rivers); see
// `FinderScene.parameter`.

// Colours in linear RGB. The sky is lightest at the horizon, where distant ridges fade into the haze.
constant float3 skyZenith = float3(0.045, 0.17, 0.53);
constant float3 skyHorizon = float3(0.62, 0.74, 0.88);
constant float3 hazeColor = float3(0.44, 0.54, 0.70);
constant float3 nightZenith = float3(0.006, 0.009, 0.026);
constant float3 nightHorizon = float3(0.04, 0.055, 0.1);
constant float3 duskGlow = float3(1.0, 0.42, 0.16);
// Distance (km) over which the haze reaches ~63 %, and the most haze there is (the farthest ridges stay visible).
constant float hazeDistance = 75.0;
constant float maxHaze = 0.85;
// Colour saturation of the lit terrain (1: the map's colours as they are).
constant float finderSaturation = 1.45;
// The map style's contours (`MapStyle.alpine`): every 100 m, every 5th stronger.
constant float finderContourInterval = 100.0;
constant float finderIndexEvery = 5.0;

// How low the sun is: 1 at the horizon, 0 from ~15° up (warm light, glow in the sky).
static float lowSun(float3 sun) {
    return 1.0 - saturate(sun.y * 4.0);
}

// Daylight (0…1) and line flags out of the custom parameter's w.
static float daylightOf(float4 custom) {
    return saturate(custom.w - 2.0 * floor(custom.w * 0.5));
}

// The terrain seen from the viewpoint: the map's colours (height tints, land cover) and its lines (contours, rivers,
// borders, as switched on), lit by the sun where it really is: slopes facing it bright (warm when it is low), the
// others only in the light of the sky, everything dim after sunset. Distant ridges fade into a bluish haze. The
// viewpoint is the scene's origin. Textures: base colour, the surface normals in the
// emissive slot (`HeightGrid.normalTexture`; not the normal slot, which RealityKit treats as a tangent-space normal
// map), the line data in the custom slot (`MapLines.texture`), the cast shadows in the ambient occlusion slot.
[[visible]]
void finderSurface(realitykit::surface_parameters params)
{
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 uv = params.geometry().uv0();
    uv.y = 1.0 - uv.y;
    float3 color = float3(params.textures().base_color().sample(linearSampler, uv).rgb);
    float4 custom = params.uniforms().custom_parameter();
    float daylight = daylightOf(custom);
    int flags = int(floor(custom.w * 0.5));
    float3 sun = custom.xyz;
    float3 p = params.geometry().world_position();

    // Metres per texture pixel: the layer's side (scene km per unit of uv) over the texture's width.
    auto lines = params.textures().custom();
    float du = abs(dfdx(uv.x)) + abs(dfdy(uv.x));
    float dxKm = abs(dfdx(p.x)) + abs(dfdy(p.x));
    float metresPerTexel = dxKm / max(du, 1e-9) * 1000.0 / float(lines.get_width());
    color = drawLines(color, lines, uv, finderContourInterval, flags, finderIndexEvery, metresPerTexel);

    float3 normal = float3(params.textures().emissive_color().sample(linearSampler, uv).rgb) * 2.0 - 1.0;
    normal = normalize(normal + float3(0.0, 1e-4, 0.0));
    // Cast shadows (`TerrainShadow`, in the ambient occlusion slot): 1 in the sun, 0 in a mountain's shadow.
    float shadow = float(params.textures().ambient_occlusion().sample(linearSampler, uv).r);
    float direct = saturate(dot(normal, sun)) * daylight * shadow;
    float3 sunColor = mix(float3(1.0, 0.97, 0.92), float3(1.0, 0.6, 0.34), lowSun(sun));
    // Sky light from above: less on steep faces, which see less of the sky.
    float ambient = mix(0.12, 0.45, daylight) * (0.7 + 0.3 * saturate(normal.y));
    float3 skyLight = mix(float3(0.55, 0.65, 1.0), float3(0.92, 0.97, 1.08), daylight);
    color *= ambient * skyLight + 0.65 * direct * sunColor;
    // The map's colours are muted for a view from above; seen across the land, with the sky light and haze on
    // top, they turn grey. More saturated, about as green as meadows and forest look in the sun.
    float luma = dot(color, float3(0.2126, 0.7152, 0.0722));
    color = max(mix(float3(luma), color, finderSaturation), 0.0);

    float haze = (1.0 - exp(-length(p.xz) / hazeDistance)) * maxHaze;
    color = mix(color, hazeColor * mix(0.16, 1.0, daylight), haze);
    params.surface().set_emissive_color(half3(color));
    params.surface().set_base_color(half3(color));
}

// The sky behind the terrain: a large sphere around the viewpoint, coloured by the altitude of each point (deep
// blue overhead, pale at the horizon, haze below it where the terrain ends), darkening after sunset, with a warm
// glow around a low sun.
[[visible]]
void finderSky(realitykit::surface_parameters params)
{
    float3 direction = normalize(params.geometry().world_position());
    float4 custom = params.uniforms().custom_parameter();
    float3 sun = custom.xyz;
    float daylight = daylightOf(custom);
    float altitude = direction.y;  // sine of the altitude
    float3 zenith = mix(nightZenith, skyZenith, daylight);
    float3 horizon = mix(nightHorizon, skyHorizon, daylight);
    float3 color;
    if (altitude >= 0.0) {
        color = mix(horizon, zenith, pow(saturate(altitude), 0.45));
    } else {
        color = mix(horizon, hazeColor * mix(0.14, 1.0, daylight), saturate(-altitude * 12.0));
    }
    // Glow towards a low sun, strongest near the horizon.
    float toSun = saturate(dot(direction, normalize(sun)));
    float glow = pow(toSun, 6.0) * lowSun(sun) * saturate(daylight * 1.5) * (1.0 - saturate(abs(altitude) * 3.0));
    color = mix(color, duskGlow, glow * 0.45);
    // The sun itself: a bright halo around it by day (the disc is drawn over the view with the sun path).
    float halo = pow(toSun, 400.0) * 0.6 + pow(toSun, 30.0) * 0.12;
    color += float3(1.0, 0.93, 0.75) * halo * saturate(daylight * 1.5) * step(0.0, sun.y + 0.02);
    params.surface().set_emissive_color(half3(color));
    params.surface().set_base_color(half3(color));
}
