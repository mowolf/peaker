# Peaker land cover tile format (`.pkl`, version 1)

What the ground is — forest, grass, rock and scree, glaciers, water, … — so the map can paint it instead of
colouring by height alone. Built by `pipeline/peaker_pipeline/landcover.py` from
[ESA WorldCover 2021 v200](https://esa-worldcover.org) (10 m, Sentinel-1/2, CC BY 4.0). Decoded by
`LandCoverCodec` (PeakerKit). Why and how big: `docs/decisions.md` (L-1).

One file per 1°×1° tile, named like the elevation tiles (`N46E007.pkl` covers lat 46–47°N, lon 7–8°E), at
two levels:

| level | path | cell | rows | which tiles | size (mid-latitudes) |
|---|---|---|---|---|---|
| `90` | `v1/landcover/90/<name>.pkl` | ~93 m (10 × 10 source pixels) | 1200 | every 90 m tile of a pack | ~0.2 MB |
| `30` | `v1/landcover/30/<name>.pkl` | ~37 m (4 × 4) | 3000 | tiles with 30 m elevation (mountains) | ~0.9 MB |

Each level has an `index.json` (name → `{name, bytes, sha256}`), like the tile indexes.

## Grid

- **Cell-registered** (unlike the point-registered elevation tiles): cell `(r, c)` covers
  `lat + 1 - (r + 1) / rows … lat + 1 - r / rows` and `lon + c / cols … lon + (c + 1) / cols`.
  Row 0 is in the north, column 0 in the west. Look up a coordinate with
  `r = floor((lat + 1 - φ) · rows)`, `c = floor((λ - lon) · cols)`, clamped.
- Columns shrink with latitude by the Copernicus factors (1, 1.5, 2, 3, 5, 10 for |lat| < 50, 60, 70, 80, 85,
  90°), so cells stay roughly square: `cols = 12000 / round(k · factor)` with `k` = 10 or 4 source pixels.
- A cell holds the **most common** class of its 10 m pixels, ignoring no-data (ties: the lower class).

## Classes

| value | class | WorldCover |
|---:|---|---:|
| 0 | no data | 0 |
| 1 | tree cover | 10 |
| 2 | shrubland | 20 |
| 3 | grassland | 30 |
| 4 | cropland | 40 |
| 5 | built-up | 50 |
| 6 | bare / sparse vegetation (rock, scree, sand) | 60 |
| 7 | snow and ice | 70 |
| 8 | permanent water | 80 |
| 9 | herbaceous wetland | 90 |
| 10 | mangroves | 95 |
| 11 | moss and lichen | 100 |

## File layout (little-endian)

| offset | type | field |
|---:|---|---|
| 0 | 4 bytes | magic `PKL1` |
| 4 | int16 | south latitude (deg) |
| 6 | int16 | west longitude (deg) |
| 8 | uint16 | rows |
| 10 | uint16 | cols |
| 12 | uint8 | codec: 1 = raw DEFLATE (RFC 1951, `COMPRESSION_ZLIB` on iOS) |
| 13 | uint8 | class scheme: 1 = the table above |
| 14 | uint16 | reserved (0) |
| 16 | uint32 | payload length (bytes) |
| 20 | … | payload: `rows · cols` class bytes, row-major |

LZMA and Brotli were ~8–10 % smaller, not worth a second codec.

## Attribution

`© ESA WorldCover project 2021 / Contains modified Copernicus Sentinel data (2021) processed by ESA WorldCover
consortium` (CC BY 4.0), listed in `catalog.json`'s `attribution`.
