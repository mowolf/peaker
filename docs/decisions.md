# Decisions (Milestone 0)

Each entry: the decision, why, and what would make us revisit it. IDs match `TODO.md`.

## F-1 Elevation source: Copernicus DEM GLO-90 by default, GLO-30 optional

- **Global coverage**, including above 60°N where SRTM/NASADEM has nothing (Norway, Alaska, Iceland).
- **Free for commercial use** with attribution, and mirrored on AWS Open Data as 1°×1°
  COGs (`s3://copernicus-dem-90m`, `-30m`). No account is needed and egress from the bucket is free.
- GLO-90 has 26,475 tiles. GLO-30 has 26,450: 25 tiles are withheld, so fall back to GLO-90 there.
- **Known weakness:** it is a radar *surface* model, and sharp summits come out too low. Measured:
  Matterhorn 4,478 m → 4,330 m (GLO-30) / 4,317 m (GLO-90); Dufourspitze 4,634 m → 4,542 / 4,534 m.
  Effect on the app: the skyline near steep peaks sits slightly low. Mitigations:
  1. Label positions use the official `ele` from the peak DB, not the DEM.
  2. Optional, later: "burn in" known summit heights into the tile around each peak at build time (T-4 follow-up).
- GLO-90 is the default because 30 m is about 9× the size (Switzerland about 200 MB instead of about 25 MB) and
  90 m is enough for ridges more than ~2 km away. 30 m is offered as an optional "high detail" download.
- Revisit if Viewfinder Panoramas' licence allows redistribution (better summits in the Alps and Himalaya), or
  for national lidar DEMs (swissALTI3D etc.) in V3.

## F-2 Tiling: 1°×1° tiles, packs are lists of tiles

- Same grid as the source, so no resampling or reprojection is needed. Pixel centres sit on the tile edges
  (point-registered), and each Peaker tile repeats its neighbours' edge row/column (1201×1201 at 90 m).
- A country pack is the set of tiles within the buffer (F-4) of the country, so tiles shared between
  countries are downloaded once. Format: `docs/pack-format.md`.

## F-3 Tile encoding: `.pkt` = planar predictor + byte planes + raw DEFLATE, 1 m steps

Benchmark (`peaker-pipeline bench-encoding`), 8 GLO-90 tiles from Alps, Himalaya, Andes, Sierra Nevada,
North German plain, Côte d'Azur and Norway; sizes are totals:

| codec | total MB | vs PNG16 | iOS decoder |
|---|---:|---:|---|
| raw int16 | 20.64 | 234% | — |
| 16-bit grayscale PNG, 1 m | 8.84 | 100% | ImageIO |
| 16-bit PNG, 0.25 m | 11.78 | 133% | ImageIO |
| Terrarium RGB PNG | 9.44 | 107% | ImageIO |
| **predictor + DEFLATE, 1 m** | **7.62** | **86%** | Compression `COMPRESSION_ZLIB` |
| predictor + DEFLATE, 0.25 m | 9.57 | 108% | Compression |
| predictor + LZMA, 1 m | 7.13 | 81% | Compression `COMPRESSION_LZMA` |
| predictor + Brotli, 1 m | 7.09 | 80% | Compression `COMPRESSION_BROTLI` |

Per tile: about 1.2–1.3 MB for high mountains, 0.3–0.6 MB for flat land and coast.

Why DEFLATE rather than Brotli/LZMA: they save only another 7%, while zlib is native everywhere
(iOS, Android `Inflater`, browsers), which keeps an Android or web viewer cheap later.
The container has a codec byte, so switching to Brotli later needs no format change.
Why 1 m: the DEM's own vertical error is several metres. 0.25 m costs a third more for nothing.
PNG remains available (`png16` codec) for debugging, since PNGs open in any image viewer.

GLO-30 (4 tiles: Alps, Himalaya, flat, coast), totals: PNG16 25.4 MB, **predictor + DEFLATE 24.1 MB (95%)**,
LZMA 21.9 MB (86%), Brotli 21.1 MB (83%). At 30 m the predictor gains less over PNG (and loses on flat
land), and Brotli's advantage grows to 13%. If 30 m packs become popular, switch 30 m tiles to codec 4
(Brotli). That needs no format change, only Android/web support for Brotli.
Mountain tiles at 30 m are 8–9 MB each.

## F-4 View distance and border buffer

- Max view distance in the app: **250 km** (setting). Ridges further away are rare and need perfect weather.
- Pack buffer: **50 km** around the country. This covers the large majority of cross-border
  views without making packs much larger (Switzerland: 14 tiles → 23). For longer views, the
  app suggests the neighbouring packs (`neighbours` in the manifest).
- Peaks in the buffer come from the neighbouring countries' sources, so a CH pack labels
  Mont Blanc (FR/IT) and the Zugspitze (DE/AT).

## F-5 Stable peak IDs

`wd:Q…` (Wikidata) → `osm:n…` (OSM node) → `gn:…` (GeoNames). Every other known ID goes into
`peak_aliases`. Diary entries store the ID **and** the coordinates; resolution order is ID →
alias → nearest peak within ~200 m. Wikidata QIDs are the most stable (they survive OSM node
re-creation and are shared across languages).

## Peak sources: OSM primary, Wikidata and GeoNames to enrich and fill gaps

- **OSM** (`natural=peak|volcano`) has the best positions and local names. It is read from Geofabrik country
  extracts with pyosmium. Geofabrik and Overpass were unreachable from the dev container, so the first
  test pack was built with `--no-osm`. Run the full pipeline somewhere with access (CI or a laptop).
- **Wikidata** adds names in ~25 languages, prominence, Wikipedia links, and stable IDs. Query shape matters
  (measured Nov 2026):
  - "items in country X" (`wdt:P17`) times out for big countries (France), because the service scans
    every geotagged French item;
  - "items of class X, filtered by lat/lon" times out;
  - the spatial index `wikibase:box` per 1°×1° tile works: 10–16 s per alpine tile, 850–2,800 items. Dense
    urban tiles (Paris) time out, so those are split into quarters (up to 3 levels) and finally skipped.
  So Wikidata is fetched **per tile**, cached per tile and shared between packs. Details (labels etc.) are
  fetched in batches of 300 IDs. A full world run is about 26k tile queries, so run it on a schedule
  with caching, and be polite to the endpoint (User-Agent set, retries with backoff).
- **GeoNames** country dumps fill gaps where OSM is sparse. Their positions are often rounded, so they
  only become new peaks when nothing else is nearby.
- Merge rules: `pipeline/peaker_pipeline/peaks/merge.py` (by ID, then name + 600 m, then 150 m when unnamed).

## Peak elevation and position QA (measured on the CH pack)

The CH pack (CH + 50 km: 23 tiles, 23,986 peaks from Wikidata + GeoNames, no OSM yet) showed how dirty
the sources are. 943 peaks had an official height more than 150 m away from the DEM. Typical causes:
unit typos in Wikidata ("2.257" for 2,257 m, from the Italian thousands separator) and coordinates kilometres
off the summit. `peaks/enrich.py` now repairs them, with the DEM as the referee:

| fix | count | what it does |
|---|---:|---|
| `alt_source` | 404 | another source's height agrees with the DEM, so use it |
| `unit_fixed` | 7 | value × 1000 agrees with the DEM |
| `snapped` | 141 | non-OSM peak moved to the highest DEM point within 1.5 km that matches its height |
| `ele_conflict` | 535 (2.2%) | nothing fits: DEM height used, label importance × 0.2 so the app hides it by default |

The remaining official heights are a median of +12 m above the DEM (p90 |diff| 69 m). That is the DEM's
summit cut-off, not an error. Some sharp peaks are much lower in the DEM (Dent d'Hérens 4,173 m vs 3,978 m),
hence K-7 (summit burn-in). GeoNames positions rounded to the arc minute are left
out of it: up to a kilometre beside the top, they made pyramids on the slopes (Gaisberg near Kirchberg, `SummitBurnIn.summits`). Wikidata also includes hills (`Q54050`, 3,830 in CH) even without `--hills`;
they get a lower importance (× 0.7).

## L-1 Land cover for the map: ESA WorldCover, two levels like the elevation tiles

The map coloured the ground by height only, so rock at 3,000 m looked like snow and forest like meadow. Land
cover now comes from **ESA WorldCover 2021** (global, 10 m, CC BY 4.0, AWS Open Data; alternatives: CORINE is
Europe-only at 100 m, Copernicus Global Land Cover is 100 m). Format: `docs/landcover-format.md`.

Measured per 1° tile (mode of the 10 m pixels, raw DEFLATE; Alps, Himalaya, Germany, Norway):

| cell | rows | per tile | LZMA / Brotli |
|---|---|---|---|
| ~37 m | 3000 | 0.86–1.0 MB | −8 % / −10 % |
| ~56 m | 2000 | 0.42–0.53 MB | |
| ~93 m | 1200 | 0.17–0.22 MB | |

One ~37 m layer everywhere would add about as much as the 90 m elevation tiles (+130 % for flat packs like GB),
so land cover follows the elevation tiles: **~93 m for every tile, ~37 m only where the pack has 30 m tiles**.
The map's detailed layer (~20 m per texture pixel) uses ~37 m in the mountains; the regional layer (≥ 31 m per
pixel, mostly far more) the ~93 m cells. Measured for **CH: 4.4 MB (93 m) + 19.0 MB (37 m) = 23.4 MB, +12 %** on
the 198 MB pack. Europe as published (2,136 tiles, ~700 at 30 m): roughly 1 GB more in the data repo. Building:
~4 s (93 m) and ~10 s (37 m) per tile and core, plus ~100 MB of WorldCover download per 3° cell.

Used by the 3D map, the globe (93 m cells merged to ~10 km pixels) and the peak portraits (where there is land
cover; else their colours are still guessed from height and slope). WorldCover sometimes takes deep shadow on
north faces and glaciers for water; real lakes are flat, so "water" on sloping ground is ignored.

## F-6 Licences (summary; full text goes into the app's Licenses screen)

| data | licence | obligation |
|---|---|---|
| Copernicus DEM | Copernicus licence | attribution string (in `catalog.json`) |
| OpenStreetMap | ODbL 1.0 | attribution; the peak DBs are a derivative database → offer them under ODbL |
| Wikidata | CC0 | none (credit anyway) |
| GeoNames | CC BY 4.0 | attribution |
| Natural Earth | public domain | none |
| ESA WorldCover | CC BY 4.0 | attribution (in `catalog.json`) |

## F-7 Hosting

Static files: `catalog.json`, manifests, tiles, peak DBs. Proposal: **Cloudflare R2** behind a custom domain
(no egress fees). Even 10k downloads of a 25 MB pack would cost a lot of egress on S3/CloudFront.
Tiles are immutable (long cache). Catalog and manifests use short caching.
Not yet set up. This needs an account decision from the project owner.

## Large countries

90 m estimates (`peaker-pipeline tiles`): CH ≈ 23 MB, AT ≈ 35 MB, NP ≈ 41 MB, NO ≈ 250 MB, US ≈ 1.5 GB.
The US, Canada, Russia, China, Brazil, Australia etc. must be offered as **regions** (states/provinces,
or mountain regions like "Rockies") rather than one pack. The format already supports this, since a pack is
just a list of tiles. The pipeline needs a region source (e.g. Natural Earth admin-1) → new TODO item K-6.

## W-1 Rivers and streams on the map

Source: OpenStreetMap `waterway=river|canal|stream` (satellite water masks like JRC Global Surface Water only
show wide rivers and cost far more space). Stored in the pack's peak DB (table `waterways`, docs/pack-format.md),
so no new download path: the weekly peak rebuild refreshes them. Measured on Switzerland: 125k ways, 737k points
after simplification (8 m), 2.6 MB in the DB (rivers alone 0.17 MB); extraction 27 s, ~2 GB peak memory (the
libosmium ID set, bounded by the OSM ID range). The app draws them on the GPU like the borders: the line
texture's alpha channel holds the distance to the nearest line (7 bits, 8 pixels) and whether it is a stream.
Streams only on layers with ≤ 60 m texture pixels and fade out from 30 m per screen pixel; rivers fade out
from 750 m. Distance field for a 4096² detail layer over all of Switzerland: 0.6 s (x86, release).
Toggle: "Rivers" in the map menu (on by default).
