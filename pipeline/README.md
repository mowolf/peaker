# Peaker data pipeline

Builds the offline data the app downloads, packaged by country:

- **elevation tiles**: Copernicus DEM GLO-90 (optionally GLO-30), 1°×1°, `.pkt` format → [docs/tile-format.md](../docs/tile-format.md)
- **peak databases**: OpenStreetMap + Wikidata + GeoNames, merged, one SQLite per pack (with the huts and mountain places to eat from OpenStreetMap) → [docs/pack-format.md](../docs/pack-format.md)
- **land cover tiles**: ESA WorldCover 2021 (forest, rock, snow, water, …) for the map's colours, ~93 m for every
  tile and ~37 m where there are 30 m tiles, `.pkl` format → [docs/landcover-format.md](../docs/landcover-format.md)
- **catalog + manifests** for the app's download manager

Decisions and measurements are in [docs/decisions.md](../docs/decisions.md).

## Setup

```sh
cd pipeline
uv venv && uv pip install -e '.[dev]'     # or: python -m venv .venv && pip install -e '.[dev]'
uv run pytest -q
```

Downloads are cached in `~/.cache/peaker` (override with `PEAKER_CACHE` or `--cache`).

## Commands

```sh
# Which tiles a pack needs, and the estimated size
peaker-pipeline tiles CH AT NP

# Build packs into ./out (tiles are shared, so building AT after CH only adds missing tiles)
peaker-pipeline pack CH AT
peaker-pipeline pack CH --res 90 30            # also build the 30 m high-detail tiles
peaker-pipeline pack CH --no-osm               # Wikidata + GeoNames only (when Geofabrik is unreachable)
peaker-pipeline pack CH --osm-pbf switzerland-latest.osm.pbf
peaker-pipeline pack CH --no-landcover                    # without the land cover tiles (WorldCover)

# A whole continent, tiles only: 90 m everywhere, 30 m where the terrain is mountainous (≥ 1000 m relief or
# summits ≥ 1500 m), clipped to the mainland (no overseas territories); ~70 min for Europe on 4 cores
peaker-pipeline build-tiles --continent Europe --exclude RU --clip=-32,34,45,72 --out out --workers 4
# then the peak packs from the published/built tile index (no tile files needed), e.g. with openstreetmap.fr
# where Geofabrik isn't reachable (CI uses Geofabrik):
peaker-pipeline pack CH --res 90 30 --tile-index out/v1 --osm-mirror osmfr --no-wikidata --clip=-32,34,45,72
# publish into a checkout of mowolf/height-data (push tiles in < 2 GB batches)
peaker-pipeline publish --out out --repo ../../height-data

# The worldwide peak file the app ships (every named peak: position, name, height), from the planet's peaks
# (CI: .github/workflows/build-world-peaks.yml streams the planet through osmium) and GeoNames allCountries
osmium tags-filter -R planet-latest.osm.pbf n/natural=peak,volcano -o peaks.osm.pbf
peaker-pipeline world --osm-pbf peaks.osm.pbf --out out      # → out/v1/world/WorldPeaks.bin.gz

# Compare tile encodings (decision F-3)
peaker-pipeline bench-encoding --res 90
```

Output:

```
out/v1/catalog.json, out/v1/countries/CH.json, out/v1/tiles/90/*.pkt, out/v1/landcover/90/*.pkl, out/v1/peaks/CH.sqlite.deflate
out/reports/CH.json      QA: peaks per source, official-vs-DEM summit heights, timing
out/build/CH.sqlite      uncompressed peak DB, handy for inspecting with sqlite3
```

## Code map

| module | does |
|---|---|
| `tiles.py` | tile names (`N45E007`), bboxes, Copernicus URLs and grid sizes |
| `dem.py` | download/cache Copernicus tiles, add the shared edge row/column, fill voids, bilinear sampling |
| `encode.py` | codecs, the planar predictor, the `.pkt` container |
| `landcover.py` | ESA WorldCover → land cover tiles (mode per cell, `.pkl`), built per 3° source file; published ones are reused with `--tile-index` |
| `countries.py` | Natural Earth countries, country (+ buffer) → tiles |
| `peaks/osm.py` | `natural=peak/volcano` from `.osm.pbf` (Geofabrik) |
| `peaks/wikidata.py` | SPARQL: names in ~25 languages, elevation, prominence, Wikipedia |
| `peaks/geonames.py` | GeoNames country dumps (`PK`, `MT`, `VLC`, optionally `HLL`) |
| `peaks/merge.py` | de-duplication, stable IDs (unique per peak: `assign_unique_ids`), isolation, label importance |
| `peaks/enrich.py` | DEM summit heights + QA report |
| `peaks/db.py` | SQLite writer (R-tree + FTS5) |
| `packs.py` | puts it all together, writes manifests and the catalog |
| `world.py` | the worldwide peak file the app ships (compact `PKW1` format, read by `WorldPeaks.swift`) |

## Licences of the output

- Tiles: Copernicus DEM, free to redistribute with attribution (see `ATTRIBUTION` in `packs.py`).
- Land cover: ESA WorldCover, CC BY 4.0 (attribution in `landcover.py`).
- Peak DBs contain OpenStreetMap data, so they are a derivative database under the **ODbL**:
  attribute, and offer the DBs under ODbL. GeoNames requires CC BY attribution.
