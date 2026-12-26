#include <metal_stdlib>
using namespace metal;

// Draws a map layer's textures (`MapLayerRenderer`): the same pictures as `MapStyle.render(_:countries:…)`,
// `MapStyle.grayOut` and `MapLines.texture` (PeakerKit), which the tests compare them with. Change both together.
//
// A layer is drawn in strips. Heights, classes and "known" lie in scratch buffers holding the strip's rows and a few
// more above and below. No height is ever NaN here: what the tiles don't cover comes from the world relief, and
// `known` says which is which (fast math may not see a NaN).

struct LayerParameters {
    uint width;
    uint height;
    uint firstRow;      // of the layer: the first row in the scratch buffers
    uint rowCount;      // rows in the scratch buffers
    uint outputRow;     // of the layer: the first row to draw
    uint stopCount;
    uint hasCover;
    float cell;
    float exaggeration;
    float shading;
    float flatShade;
    float padding;
    float4 water;
    float4 coast;
};

// `LayerSampling.Pair`
struct SamplePair {
    uint first;
    uint second;
    float fraction;
};

struct TilePlace {
    uint stride;   // samples per row in the source buffer
    uint row;      // in the scratch buffers
    uint column;
};

constant ushort lake = 65535;       // CountryOutlines.lake
constant uint waterClass = 8;       // LandCoverClass.water
constant float heightOffset = 500;  // MapLines.heightOffset

template <typename T>
static float mixed(device const T* heights, uint stride, SamplePair r, SamplePair c) {
    uint a = r.first * stride, b = r.second * stride;
    float top = float(heights[a + c.first]) * (1 - c.fraction) + float(heights[a + c.second]) * c.fraction;
    float bottom = float(heights[b + c.first]) * (1 - c.fraction) + float(heights[b + c.second]) * c.fraction;
    return top * (1 - r.fraction) + bottom * r.fraction;
}

// First for every pixel: the world relief, its coasts moved to the country outlines (`HeightGrid.alignCoasts`).
kernel void layerRelief(constant LayerParameters& p [[buffer(0)]],
                        device const ushort* relief [[buffer(1)]],
                        device const SamplePair* rows [[buffer(2)]],
                        device const SamplePair* columns [[buffer(3)]],
                        constant uint& stride [[buffer(4)]],
                        device const ushort* countries [[buffer(5)]],
                        device float* heights [[buffer(6)]],
                        device uchar* known [[buffer(7)]],
                        device uchar* classes [[buffer(8)]],
                        uint2 at [[thread_position_in_grid]])
{
    uint row = p.firstRow + at.y, i = at.y * p.width + at.x;
    float h = mixed(relief, stride, rows[row], columns[at.x]);
    ushort country = countries[row * p.width + at.x];
    if (country == 0) {
        h = 0;
    } else if (country != lake && !(h > 0.5)) {
        h = 1;
    }
    heights[i] = h;
    known[i] = 0;
    classes[i] = 0;
}

// Then the pixels of each downloaded tile.
kernel void layerElevation(constant LayerParameters& p [[buffer(0)]],
                           device const short* tile [[buffer(1)]],
                           device const SamplePair* rows [[buffer(2)]],
                           device const SamplePair* columns [[buffer(3)]],
                           constant TilePlace& place [[buffer(4)]],
                           device float* heights [[buffer(6)]],
                           device uchar* known [[buffer(7)]],
                           uint2 at [[thread_position_in_grid]])
{
    uint i = (place.row + at.y) * p.width + place.column + at.x;
    heights[i] = mixed(tile, place.stride, rows[at.y], columns[at.x]);
    known[i] = 1;
}

kernel void layerCover(constant LayerParameters& p [[buffer(0)]],
                       device const uchar* tile [[buffer(1)]],
                       device const uint* rows [[buffer(2)]],
                       device const uint* columns [[buffer(3)]],
                       constant TilePlace& place [[buffer(4)]],
                       device uchar* classes [[buffer(8)]],
                       uint2 at [[thread_position_in_grid]])
{
    classes[(place.row + at.y) * p.width + place.column + at.x] = tile[rows[at.y] * place.stride + columns[at.x]];
}

static float3 tint(float h, constant float4* stops, uint count) {
    if (h <= stops[0].x) { return stops[0].yzw; }
    for (uint j = 1; j < count; j++) {
        if (h <= stops[j].x) {
            float t = (h - stops[j - 1].x) / (stops[j].x - stops[j - 1].x);
            return stops[j - 1].yzw + (stops[j].yzw - stops[j - 1].yzw) * t;
        }
    }
    return stops[count - 1].yzw;
}

static float shade(float dzdx, float dzdy) {
    return saturate((0.70710678 + 0.5 * (dzdx - dzdy)) / sqrt(1 + dzdx * dzdx + dzdy * dzdy));
}

// The CPU cuts colours off to whole bytes.
static float3 bytes(float3 color) { return floor(clamp(color * 255, 0.0, 255.0)); }

// The styles' colours are sRGB. Loading a picture, RealityKit converts it to Display P3, the colours it draws in; a texture
// it gets from here it takes as it is, so the same conversion happens here. (The transfer curve is the same in both.)
static float3 displayP3(float3 color) {
    float3 linear = select(pow((color + 0.055) / 1.055, 2.4), color / 12.92, color <= 0.04045);
    linear = float3(dot(linear, float3(0.8224620, 0.1775380, 0)), dot(linear, float3(0.0331942, 0.9668058, 0)),
                    dot(linear, float3(0.0170826, 0.0723974, 0.9105199)));
    return select(1.055 * pow(linear, 1 / 2.4) - 0.055, linear * 12.92, linear <= 0.0031308);
}

kernel void layerColor(constant LayerParameters& p [[buffer(0)]],
                       constant float4* stops [[buffer(1)]],
                       constant float4* paint [[buffer(2)]],
                       device const ushort* countries [[buffer(5)]],
                       device const float* heights [[buffer(6)]],
                       device const uchar* known [[buffer(7)]],
                       device const uchar* classes [[buffer(8)]],
                       texture2d<float, access::write> out [[texture(0)]],
                       uint2 at [[thread_position_in_grid]])
{
    uint row = p.outputRow + at.y, w = p.width;
    uint i = (row - p.firstRow) * w + at.x, m = row * w + at.x;
    // The neighbours; at the edge the pixel itself.
    uint west = at.x > 0 ? 1 : 0, east = at.x + 1 < w ? 1 : 0;
    uint north = row > 0 ? w : 0, south = row + 1 < p.height ? w : 0;
    float h = heights[i];
    bool isLake = countries[m] == lake;
    uint2 target = uint2(at.x, row);

    if (isLake || h <= 0.5) {
        // Coast: water next to land, drawn on the water side.
        bool coast = !(countries[m - west] == lake || heights[i - west] <= 0.5)
            || !(countries[m + east] == lake || heights[i + east] <= 0.5)
            || !(countries[m - north] == lake || heights[i - north] <= 0.5)
            || !(countries[m + south] == lake || heights[i + south] <= 0.5);
        out.write(float4(displayP3(bytes(coast ? p.coast.rgb : p.water.rgb) / 255), 1), target);
        return;
    }

    float3 color = tint(h, stops, p.stopCount);
    float dzdx = (heights[i + east] - heights[i - west]) / (2 * p.cell) * p.exaggeration;
    float dzdy = (heights[i - north] - heights[i + south]) / (2 * p.cell) * p.exaggeration;
    if (p.hasCover != 0) {
        // Lakes are flat: "water" on a slope is deep shadow the satellite took for water; the height tint shows there.
        bool sloped = !(length(float2(dzdx, dzdy)) / p.exaggeration < 0.1);
        uint k[5] = {classes[i], classes[i - west], classes[i + east], classes[i - north], classes[i + south]};
        float4 cover = 0;
        for (int j = 0; j < 5; j++) {
            cover += (sloped && k[j] == waterClass ? paint[0] : paint[k[j]]) * (j == 0 ? 0.4 : 0.15);
        }
        color = color * (1 - cover.a) + cover.rgb;
    }
    float s = shade(dzdx, dzdy) / p.flatShade;
    color *= 1 + (s - 1) * p.shading * 0.6;
    float3 b = bytes(color);
    // Land without downloaded data in grey (`MapStyle.grayOut`).
    if (known[i] == 0) { b = floor(dot(b, float3(0.3, 0.59, 0.11))); }
    out.write(float4(displayP3(b / 255), 1), target);
}

// The heights smoothed twice with the 5×5 binomial kernel (`MapStyle.smoothed`), here both times at once: first along
// the rows, then (in `layerLines`) along the columns. At the layer's edge the nearest sample is repeated each time.
constant float binomial[5] = {1, 4, 6, 4, 1};
constant float binomialTwice[9] = {1, 8, 28, 56, 70, 56, 28, 8, 1};

template <typename Read>
static float smoothedTwice(int at, int count, Read read) {
    float sum = 0;
    if (at >= 4 && at + 4 < count) {
        for (int k = 0; k < 9; k++) { sum += read(at + k - 4) * binomialTwice[k]; }
    } else {
        for (int j = 0; j < 5; j++) {
            int middle = clamp(at + j - 2, 0, count - 1);
            for (int k = 0; k < 5; k++) {
                sum += read(clamp(middle + k - 2, 0, count - 1)) * binomial[j] * binomial[k];
            }
        }
    }
    return sum / 256;
}

kernel void layerSmoothRows(constant LayerParameters& p [[buffer(0)]],
                            device const float* heights [[buffer(6)]],
                            device float* smooth [[buffer(9)]],
                            uint2 at [[thread_position_in_grid]])
{
    device const float* row = heights + at.y * p.width;
    smooth[at.y * p.width + at.x] = smoothedTwice(int(at.x), int(p.width), [&](int c) { return row[c]; });
}

// `MapLines.texture`: R and G the height and the kind of ground, B and A the distances (`MapLines.writeDistances`).
kernel void layerLines(constant LayerParameters& p [[buffer(0)]],
                       device const uchar2* distances [[buffer(1)]],
                       device const ushort* countries [[buffer(5)]],
                       device const float* heights [[buffer(6)]],
                       device const uchar* known [[buffer(7)]],
                       device const float* smooth [[buffer(9)]],
                       texture2d<float, access::write> out [[texture(0)]],
                       uint2 at [[thread_position_in_grid]])
{
    uint row = p.outputRow + at.y;
    uint i = (row - p.firstRow) * p.width + at.x, m = row * p.width + at.x;
    int first = int(p.firstRow);
    uint w = p.width;
    float v = smoothedTwice(int(row), int(p.height), [&](int r) { return smooth[uint(r - first) * w + at.x]; });
    uint kind = countries[m] == lake || heights[i] <= 0.5 ? 0 : known[i] != 0 ? 2 : 1;
    uint packed = uint(clamp(floor(v + heightOffset + 0.5), 0.0, 16383.0)) << 2 | kind;
    uchar2 d = distances[m];
    out.write(float4(packed >> 8, packed & 255, d.x, d.y) / 255, uint2(at.x, row));
}
