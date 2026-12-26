# Peaker — Roadmap & TODO

Peaker is an iOS app that shows the names of the mountains you are looking at. It uses
GPS, the compass/gyro (or a manual touch mode) and offline elevation data to draw the
visible ridge lines and label the peaks.

Each item has an ID (e.g. `D-3`) so it can be turned into a GitHub issue later.
Decisions and measurements: [`docs/decisions.md`](docs/decisions.md). Data formats:
[`docs/tile-format.md`](docs/tile-format.md), [`docs/pack-format.md`](docs/pack-format.md). Pipeline: [`pipeline/`](pipeline/README.md).
Tour log (weather, GPX stats, huts, difficulty, items `L-…`; automatic weather lookup: future): [`docs/tour-log-plan.md`](docs/tour-log-plan.md).
History import from GPX folders, Apple Health, Strava, Garmin and komoot (items `H-…`): [`docs/history-import-plan.md`](docs/history-import-plan.md).
Milestones are listed roughly in order, but the **data pipeline (D, P, K)** and the
**iOS app (A, T, R, M)** can be worked on in parallel once milestone 0 is done.

---

## Milestone 0 — Foundations & key decisions

These choices affect everything after them, so settle them first.

- [x] **F-1** Choose the elevation source(s) (see the source table below). Proposal: **Copernicus GLO-90**
      as the base layer everywhere, **Copernicus GLO-30** as an optional high-detail layer.
- [x] **F-2** Choose the tiling scheme. Proposal: **1°×1° lat/lon tiles** (same as Copernicus/SRTM), named
      `N46E007`. A country pack is then a *list of tiles*, and tiles shared by neighbouring
      countries are stored only once on the device.
- [x] **F-3** Choose the tile encoding. Benchmark size and decode speed on ~20 mountain tiles:
  - 16-bit grayscale PNG (metres + offset), decoded with ImageIO
  - Terrarium RGB PNG: `h = (R·256 + G + B/256) − 32768`
  - Raw int16 + LZFSE/zstd (Apple `Compression` framework)
  - Lossless WebP / LERC
- [x] **F-4** Set the maximum view distance (proposal: 250 km) and the **border buffer** for country packs.
      Ridges are often visible across borders (e.g. the Alps from southern Germany), so a pack should
      include tiles within X km of the border, or the app should suggest neighbouring packs.
- [x] **F-5** Define a **stable peak ID** (needed by the v0.2 peak book). OSM node IDs can change when a node is
      deleted and recreated. Proposal: `wd:Q1374` if a Wikidata ID exists, else `osm:n123456`. Keep an
      alias table across dataset versions, and use coordinates as a fallback when matching.
- [x] **F-6** Review licenses and write `ATTRIBUTION.md` (Copernicus, OSM ODbL share-alike for the peak DB,
      GeoNames CC BY, Natural Earth public domain).
- [ ] **F-7** Choose hosting for data packs. Proposal: Cloudflare R2 (no egress fees) behind a custom domain,
      with versioned paths `/v1/...`.
- [ ] **F-8** *(partly: the app needs iOS 27, Swift 6, SwiftUI; the name check is open)* Set the minimum iOS
      version (proposal: iOS 17, Swift 6, SwiftUI) and check that the name
      "Peaker" is free on the App Store and as a trademark.

### Candidate data sources

| Data | Source | Coverage / resolution | License | Notes |
|---|---|---|---|---|
| Elevation | Copernicus DEM GLO-30 / GLO-90 (AWS Open Data, COG) | Global, 30 m / 90 m | Free incl. commercial, attribution | DSM (includes trees/buildings); a few tiles withheld → fill from GLO-90 / SRTM |
| Elevation | NASADEM / SRTM | 60°N–56°S, 30 m | Public domain | No coverage in the far north (Scandinavia, Alaska…) |
| Elevation | AWS Terrain Tiles (Terrarium PNG) | Global, web-mercator z0–15 | Mixed sources, attribution list | Already PNG-encoded, but mercator tiles are awkward for this use |
| Elevation | Viewfinder Panoramas (de Ferranti) | Mountains, void-filled | **Check commercial terms** | Very good quality in the Alps/Himalaya |
| Elevation | ArcticDEM / REMA | Polar regions | Free, attribution | Only needed for high latitudes |
| Peaks | OpenStreetMap `natural=peak\|volcano` (+ `name:*`, `ele`, `wikidata`, `prominence`) | Global | ODbL | Main source. Geofabrik country extracts + `osmium tags-filter` |
| Peaks | Wikidata | Global | CC0 | Multilingual names, prominence, Wikipedia links |
| Peaks | GeoNames (feature codes `MT`, `PK`, `VLC`…) | Global | CC BY 4.0 | Fills gaps where OSM has few peaks |
| Borders | Natural Earth 1:10m admin-0 / geoBoundaries | Global | PD / CC BY | Country polygons for selecting tiles |

---

## Milestone 1 — Elevation data pipeline (`pipeline/`)

Python, GDAL/rasterio, runs locally and in CI or as a batch job.

- [x] **D-1** Set up `pipeline/` (uv/poetry, rasterio, numpy, shapely, pyproj, osmium) with a Dockerfile so GDAL versions match everywhere.
- [x] **D-2** Download/mirror the Copernicus GLO-90 (and GLO-30) tiles from `s3://copernicus-dem-90m` / `-30m`.
- [x] **D-3** Normalise tiles: one CRS (EPSG:4326), integer metres, sea/no-data → 0, fill voids (interpolate or use another source).
- [x] **D-4** Encode tiles in the format chosen in F-3 and write a per-tile JSON sidecar (bounds, resolution, min/max height, SHA-256, size).
- [ ] **D-5** Optional: build multi-resolution levels (e.g. 30 m / 90 m / 270 m) so far-away terrain loads cheaply.
- [x] **D-6** *(QA report in `reports/<CC>.json` + automatic fixes, see decisions.md; visual hillshade check still open)* Validate: spot-check known summits (tile height vs official height), check tile seams, plot hillshades.
- [x] **D-7** Size report: MB per country at each resolution, to decide whether GLO-30 is affordable for large countries (RU, CA, US, CN…).

## Milestone 2 — Peak data pipeline

- [x] **P-1** *(code + tests done; not yet run on a real Geofabrik extract, which was unreachable from the dev container)* Extract `natural=peak`, `natural=volcano` (optionally `mountain_pass`, `saddle`) from the OSM planet or Geofabrik extracts.
- [x] **P-2** Join with Wikidata (multilingual names, prominence, Wikipedia URL, image).
- [x] **P-3** Merge GeoNames peaks that are missing from OSM (deduplicate by distance + name similarity).
- [x] **P-4** Fill in missing `ele` from the DEM. Flag large mismatches between tagged and DEM height.
- [ ] **P-5** *(partly: isolation + `importance` score done; prominence only where OSM/Wikidata tag it)* Compute
      **prominence** from the DEM, used to decide which labels to show when there are too many.
- [x] **P-6** Assign stable IDs (F-5) and keep the alias table between dataset versions.
- [x] **P-7** Write a per-country SQLite DB: `peaks(id, name, names_json, lat, lon, ele, prominence, wikidata, osm_id)`
      + R-tree spatial index + FTS5 for name search.

## Milestone 3 — Country packs & hosting

- [x] **K-1** For each country: tiles = tiles intersecting (country polygon + buffer from F-4).
- [x] **K-2** Write `catalog.json`: dataset version, and per country the ISO 3166-1 code, localised name,
      bbox, tile list, peak DB URL, total size and checksums.
- [x] **K-3** *(published to mowolf/height-data: Europe (50 countries, 1,199 tiles 90 m + 379 tiles 30 m, ~2.4 GB) + Nepal)* Upload to hosting (F-7) with immutable versioned paths and correct cache headers.
- [ ] **K-4** CI job (GitHub Actions) to rebuild the peak DBs on a schedule (OSM changes often; the DEM rarely does).
- [ ] **K-6** *(Russia/large countries still open; Europe done without RU)* Regions for large countries (US ≈ 1.5 GB, RU, CA, CN, BR, AU at 90 m): split by admin-1
      (Natural Earth states/provinces) or named mountain regions. The format already supports this.
- [x] **K-7** *(done in the app at tile load: SummitBurnIn + labels snapped to the drawn summit)* Summit burn-in: raise the DEM around each peak to its official height (the DEM cuts sharp summits
      100–150 m too low, e.g. Matterhorn).
- [x] **K-5** ~~Bundled demo pack~~ *(removed in November 2026: it was for testing; the app ships without data and
      countries are downloaded)*.

## Milestone 4 — iOS app skeleton

- [x] **A-1** Xcode project + SPM packages:
  - `GeoKit` — coordinates, geodesy, earth curvature/refraction math
  - `TerrainKit` — tile loading and caching, height sampling, horizon computation
  - `PeakStore` — SQLite access (e.g. GRDB), spatial queries
  - `PeakerApp` — SwiftUI UI
- [x] **A-2** *(ios.yml: package tests + simulator build on macos-26, TestFlight upload; no SwiftLint yet.
      Paused: the private repo's Actions minutes are used up — build locally or on a self-hosted runner)* CI: build + unit tests on GitHub Actions macOS runners; SwiftLint/SwiftFormat.
- [x] **A-3** App navigation: Viewer (main), Map/Location, Downloads, Settings/Attribution.
- [x] **A-4** Permissions with clear usage texts: location (when in use), camera, motion.
- [x] **A-5** Settings: units (m/ft), label density, max distance, eye height, language for peak names.

## Milestone 5 — Terrain engine: ridge lines (V1 core)

- [x] **T-1** Tile reader: decode tiles, memory-map/cache them (LRU), bilinear height sampling across tile borders.
- [x] **T-2** Observer height: DEM height at the GPS position + eye height (GPS altitude is too inaccurate).
      Optionally refine with `CMAltimeter` (barometer).
- [x] **T-3** Geometry: account for earth curvature and atmospheric refraction,
      `drop = d² / (2R) · (1 − k)`, with k ≈ 0.13.
- [x] **T-4** **Horizon / ridge algorithm**. Start with a CPU radial sweep:
  - cast rays every ~0.1° of azimuth, sampling more coarsely the further out you go (use the coarser levels from D-5)
  - track the running max elevation angle along each ray. Points above it are visible; the point where a visible
    stretch ends behind closer terrain is a **ridge point**
  - join ridge points of neighbouring azimuths into polylines (by distance continuity) → skyline + inner ridges
  - use SIMD/Accelerate and run it on a background task. Target < 1 s on an iPhone 12 for 250 km.
- [ ] **T-5** Alternative/spike: render the terrain mesh into a panoramic depth buffer with **Metal** and find edges
      in the depth buffer. Compare quality and speed with T-4.
- [x] **T-6** Peak visibility: a peak is visible if its elevation angle ≥ the horizon angle at its azimuth/distance
      (with a tolerance). Compute screen position, distance and bearing for each.
- [x] **T-7** Label layout: no overlaps, ranked by prominence/elevation/distance, leader lines to the summit.
- [x] **T-8** Recompute when the user moves more than ~50–100 m, and cache results.
- [ ] **T-9** Golden tests: compare computed skylines from known viewpoints against reference panoramas
      (e.g. the udeuschle.de panorama generator or your own photos).

## Milestone 6 — AR viewer: camera + sensors (V1)

- [x] **R-1** Camera preview (AVFoundation) with the ridge/label overlay drawn in SwiftUI `Canvas` or Metal.
- [x] **R-2** Device orientation from `CMMotionManager` deviceMotion with the `.xTrueNorthZVertical` reference frame
      → camera azimuth, pitch, roll. Low-pass filter to remove jitter.
- [x] **R-3** Camera field of view from `AVCaptureDevice.activeFormat.videoFieldOfView` (+ zoom factor) → projection.
- [x] **R-4** **Compass calibration**: the user drags the overlay to line it up with the real horizon. Store the offset for
      the session. Show a hint when heading accuracy is poor.
- [x] **R-5** *(portrait + landscape panorama)* Handle portrait/landscape orientation.
- [x] **R-6** Freeze/snapshot: capture a photo with the overlay and save it to Photos. *(shutter button on the
      finder's right edge: the camera's photo, the 3D terrain or the drawn landscape, with the sun, outlines and
      labels on top and the place, height and time below; saved with the viewpoint as the photo's place)*

## Milestone 7 — Manual / touch mode (V1)

- [x] **M-1** Toggle between sensor and manual mode (works without camera, e.g. indoors or for planning).
- [x] **M-2** Drag horizontally to rotate the azimuth (with inertia), drag vertically to change pitch, pinch to zoom (FOV).
- [x] **M-3** Rendered background instead of the camera: sky gradient, ridge lines, optional shaded terrain.
- [x] **M-6** Second style for the drawn view, "3D terrain" (bottom bar, Settings › View › Style): the terrain
      seen from the viewpoint in 3D, coloured like the map (more saturated), lit by the sun with cast shadows
      (`TerrainShadow`) for noon today or any chosen day and time (the sun button on the right edge), with earth curvature,
      aerial haze and a sky (`FinderScene`); the outlines stay the default and are always used over the camera.
      Smooth (Catmull–Rom) heights for its lighting, so 90 m cells show no facets; land cover borders wander
      (`LandCoverTile.organicValue`) instead of showing the cells' squares. The map's layers menu in the bottom
      bar (peak filter; height lines and rivers on the 3D terrain). Device motion is coalesced off the main
      thread so a slow frame never builds a backlog. The sun path and the sun follow the chosen day and time, on
      the viewpoint's clock (its time zone: the phone's for GPS, the place's for a fixed or picked one). Not yet:
      outlines over the 3D terrain (RealityKit's post-process traps on iOS 27; the horizon's ridge lines looked
      messy).
- [x] **M-8f** Ideas from PeakFinder (25 Dec 2026):
      - names turned 45° on one line above the peaks (`SlantedLabels`; Settings › View › Slanted names, or the layers
        menu, to go back to flat ones); only the height next to the name
      - shaded landscape under the outlines (`ReliefPanorama`, drawn by `ReliefPanorama.metal`; layers menu › Shading)
      - loupe (`FinderLoupe`, the scope button): crosshair, direction, distance and height difference of the peak or the
        terrain it points at; 2.5× over the outlines, not enlarged over the camera and the 3D terrain
      - over the camera, the compass is corrected from the skyline in the image (`SkylineMatcher`, `SkylineAligner`);
        dragging by hand has the last word
- [x] **M-8i** Ultra-wide and telephoto lens over the camera (`CameraZoom`): buttons 0.5×, 1×, 2×, the telephoto and twice that (iPhone 17
      Pro: 4× and 8×), pinch up to 1.5 times the last; the horizon in 0.1° steps for it. Check on a phone that the
      lines fit after the lens changes.
- [ ] **M-8g** Skyline matching: tested on made-up photos only. Check outdoors (clouds, snow, trees, evening light)
      and tune `minScore` / `minMargin`. ARKit was left out: its compass is the same one, it has no zoom, and it
      would replace the camera session.
- [ ] **M-8h** More from PeakFinder: a light "paper" look (black lines on white), the moon, enlarging the camera
      image in the loupe.
- [x] **M-4** Compass ribbon with N/E/S/W and degree ticks. Tap a peak for details (name, height, distance, bearing).
- [x] **M-5** *(pick a place on the map, or "View from the summit" in peak details)* Pick any viewpoint on a map
      ("virtual standpoint") instead of GPS.

## Milestone 8 — Offline downloads by country (V1)

- [x] **O-1** Fetch and cache `catalog.json`, and show a country list with sizes and search.
- [x] **O-2** *(reverse geocoding via MapKit, offline fallback: smallest catalog box; neighbours within the view
      distance; also for fixed viewpoints)* Suggest the current country (reverse geocode the GPS position) and
      neighbouring countries for views across borders.
- [x] **O-3** *(background `URLSession`: files keep downloading while the app is suspended or ended by iOS, are
      verified and moved into place by whichever process receives them, and running downloads resume at the next
      launch; progress, cancel, free-space check, size confirmation, Wi-Fi only by default with a one-time
      mobile-data exception, "waiting for Wi-Fi" while paused)* Background `URLSession` downloads: resumable,
      progress per country, Wi-Fi-only option / cellular warning.
- [x] **O-4** Verify SHA-256, then move tiles into Application Support (`isExcludedFromBackup = true`).
- [x] **O-5** *(TileLedger: also protects tiles of running downloads; unused tiles removed at launch)* Shared tile
      store with reference counting, so deleting a country only removes tiles no other installed pack uses.
- [x] **O-6** Storage overview (used space per country) and delete.
- [x] **O-7** Dataset updates: compare versions and download only changed files (mostly the peak DBs). *(the
      catalog is checked at launch and when the app comes back, at most every 6 h; with "Update countries
      automatically" (on by default) newer countries download in the background over Wi-Fi only; otherwise the
      Settings row shows "N updates available"; Offline data says when it last checked)*
- [x] **O-8** Handle a missing pack gracefully: show "download Switzerland to see peaks here" instead of an empty screen.

## Milestone 9 — V1 polish & release

- [ ] **V-1** Onboarding (permissions, first download).
- [x] **V-2** Attribution/licenses screen (required by Copernicus and OSM).
- [ ] **V-3** *(partly: 30 m decode memory −35 %, label data built once per result, no redraws from unchanged
      sensor values; still to measure on a device with Instruments)* Performance: battery use, thermals, memory
      with large packs.
- [x] **V-7** *(the first Xcode build with complete checking had no concurrency warnings)* Switch the app to
      Swift 6 language mode.
- [x] **V-8** Peak search: find a peak visible from here by name (any language, accents ignored); it is highlighted
      in the view, an edge marker and a "Turn 42° right" chip show the way while it is off screen.
- [ ] **V-4** Accessibility (Dynamic Type for labels, VoiceOver for the peak list). *(the finder's and the map's
      peak labels have fixed text sizes)*
- [x] **V-5** *(EN plus cs, de, es, fr, it, ja, ko, pl)* Localisation (at least EN + DE).
- [ ] **V-6** *(icon done)* App icon, screenshots, privacy policy, TestFlight beta, App Store submission.

---

# V0.2 — Peak book: climbed peaks and diary entries

**Design (decided before starting):**
- **The Markdown files are the only source of truth.** Marking a peak as climbed writes an entry file
  (front matter only, empty body); writing a diary is the same file with text. There is no database to keep in sync;
  the app's index is a cache that can be rebuilt from the files at any time.
- **One file per outing, flat folder, linked to peaks by front matter, not by path.** Renaming or moving files in
  the Files app never breaks the link, and a tour over several summits is one entry.
- **Each entry stores a snapshot of its peaks** (ID, name, elevation, coordinates), so the peak book works without
  the country's data on the phone and survives peak data rebuilds.
- **Local first, iCloud second.** Milestones 10–11 store files in the app's Documents folder (visible in Files ›
  On My iPhone › Peaker); milestone 12 mirrors them to iCloud Drive. Each step is usable on its own.
- **No third-party dependencies:** a small front matter reader/writer in PeakerKit (tested on Linux), SwiftUI
  `TextEditor` for editing, `AttributedString(markdown:)` for the preview.
- **Wishlist = entries with `status: planned`.** No date needed; the body holds plans (route, huts, notes). "Mark as
  climbed" turns the same file into the diary entry, so the plans become the start of the story.
- The peak book is a list in v0.2; the map for browsing entries follows in v0.3.

## Milestone 10 — Entry files and climbed peaks

- [x] **B-1** Entry format (PeakerKit `PeakEntry`): YAML front matter + free Markdown body. File name
      `2026-08-14 Matterhorn.md` (date, first peak; a number is added on clashes); wishlist entries
      `Matterhorn.md`, renamed with the date once climbed. Only the keys below are read;
      unknown keys and comments are kept unchanged when the app saves, so hand edits survive:
      ```markdown
      ---
      date: 2026-08-14
      status: summited        # or: attempted, planned (wishlist; date optional)
      peaks:
        - id: wd:Q1374        # stable ID (F-5)
          name: Matterhorn
          elevation: 4478
          lat: 45.9763
          lon: 7.6586
      companions: [Anna]
      ---
      # Matterhorn via the Hörnli ridge
      Text …
      ```
- [x] **B-2** Reader/writer with unit tests: round trip, missing or misspelt fields, extra keys, Windows line endings,
      files without front matter (shown as "unlinked", not dropped).
- [x] **B-3** Peak matching: `id` → `peak_aliases` → nearest peak within 200 m of the snapshot coordinates
      (`PeakDatabase.peak(id:)` and `peak(near:)`); no match keeps the snapshot.
- [x] **B-4** `PeakBook` store (main actor): reads the folder at launch, when the app returns to the foreground and
      when the installed peak data changes; matches entries to peaks off the main thread; writes files atomically.
      `PeakBookCache` keeps the files' text and matched peaks between launches (only a cache: files with another
      modification date are read again, and other peak data makes it void).
- [x] **B-5** Peak detail: "Mark as climbed" (today's date, can be changed), "Add to wishlist", and the list of this
      peak's entries. Climbing a wishlist peak updates its planned entry instead of adding a second file.
- [x] **B-6** Viewer: climbed peaks get a ✓, wishlist peaks a ☆ on their label (cached in `LabelMemory`, no cost per frame).
- [x] **B-7** On a summit (`isOnSummit`, already in the viewer), offer "Mark <peak> as climbed"; once per peak per day.

## Milestone 11 — Peak book and diary

- [x] **B-8** Peak book screen (from Settings or the chip menu): tabs Climbed / Wishlist, climbed entries grouped by
      year, search by peak name.
- [x] **B-9** Editor: date, status and peaks at the top, Markdown body with a small toolbar (heading, bold, list),
      Edit/Preview toggle. Autosaves.
- [x] **B-10** Add or remove peaks of an entry (search the installed peak databases with FTS).
- [x] **B-11** Statistics: peaks climbed, summits, highest peak, this year (`PeakBookStats`).
- [ ] **B-11b** Per country: needs the peak's country in the peak database (a pipeline column); the pack a peak
      came from is ambiguous in the 50 km border buffer.
- [x] **B-12** Delete an entry (with confirmation); the file goes, with its photos and track unless another entry uses
      them; the index follows.

## Milestone 12 — iCloud Drive

The peak book stays in the app's folder and is mirrored to iCloud Drive (`PeakBookSync`, `CloudFiles`; rules and tests:
`CloudSync` in PeakerKit), instead of moving there: it works offline, and switching off can't lose anything.

- [x] **B-13** iCloud container, public in iCloud Drive › Peaker; entitlements in `project.yml`. Off by default
      (Settings › Sync with iCloud).
- [x] **B-14** Changes from other devices via `NSMetadataQuery`, access to iCloud Drive through `NSFileCoordinator`,
      downloads on demand. Three-way comparison with the state of the last sync, by content.
- [x] **B-15** Conflicts: the newer version keeps the name, the older one is kept as "… (conflict <date>).md", with a
      badge. Also for `NSFileVersion` conflicts and when a file changes while it is open in the editor.
- [x] **B-16** First sync merges both sides after a local backup (Backups folder). Many deletions at once, or another
      Apple Account, pause the sync; files deleted elsewhere are kept for 30 days.
- [ ] **B-17** Check on two devices: first sync, edit on each, the same entry on both while offline, delete, off and on.
- [x] **B-18** Apple Health tours sync like the others (decided): Peaker reads only workouts and their GPS routes, no
      body values. App Store guideline 5.1.3 forbids personal health information in iCloud; if review objects,
      leave out the entries with `imported_from: [health:…]`.
- [ ] **B-19** Free the space of the iCloud copies on the device (`evictUbiquitousItem` for photos and tracks once
      uploaded); so far iOS does it when storage runs low.

# V0.3 — Map and photos

## Milestone 13 — Peak map (3D)

Our own map from the elevation tiles: a 3D terrain model (RealityKit, no camera image) styled with height
tints, hill shading and contour lines; no roads or towns. Flat map = the same scene seen from straight above.

- [x] **M-1** Style texture (`MapStyle`: Dusk default, Alpine), height exaggeration 1–2× (Settings › Map).
- [x] **M-2** Terrain mesh and camera (`TerrainMesh`, `MapCamera`, `MapFrame`); 40 km areas, rebuilt around the view
      when it leaves the middle (`MapModel`).
- [x] **M-3** Map screen: drag, pinch, twist; 2D/3D, north up, my position.
- [x] **M-4** Peak labels thinned by importance, hidden behind ridges (line of sight), ✓ / ★, tap → peak details.
- [x] **M-5** Peak search that flies to the peak (highlighted).
- [x] **M-6** Peak book on the map: filter "Peak book only", "Map" in peak details and as a swipe action in the
      peak book.
- [x] **M-7** Zoom out to whole countries: an overview layer (160–2,400 km, from ~1 km overview tiles cached per
      downloaded tile) under the detailed 60 km layer (shown closer than 110 km), which cuts a hole into it; country outlines (Natural Earth,
      shipped with the app) with land of countries without data in black, sea and borders.
- [x] **M-7b** Globe: zooming out past the flat map's 400 km shows the whole Earth (downloaded countries in colour,
      others black, borders); zooming in below 350 km returns to the flat map there.
- [x] **M-7d** Water clearly apart from land (teal sea in Dusk, coastline, Natural Earth lakes); a regional layer
      (up to 240 km from the 90 m tiles) between detail and overview; peak book markers on the map and the globe.
- [x] **M-7e** Two layers only (the ~700 m overview looked rough): detail + regional (80–2,000 km: the 90 m tiles
      up to 320 km, ~270 m / ~540 m versions beyond); the flat map zooms out to 800 km, then the globe.
- [ ] **M-7c** Measure on a device: build times, memory, frame rate.
- [ ] **M-8** *(partly: two-finger tilt done)* Map polish: two-finger tilt, smooth camera moves, a base/skirt
      under the area's edges, fog.

## Milestone 14 — Photos in entries

- [x] **I-1** *(photo library and camera in the entry editor's Photos section; the AR snapshot is still open, R-6)*
      Add photos with `PhotosPicker` or the camera, including the AR snapshot (R-6).
- [x] **I-2** *(`Photos/` folder, HEIC at most 2560 px — no size setting yet; links at the end of the notes, see
      `EntryPhotos`)* Store them next to the entries in `images/` (HEIC, max size setting) and insert a relative Markdown link.
- [x] **I-3** Privacy: remove EXIF location by default, with a setting to keep it. *(Settings › Peak book photos ›
      Keep photo locations; for photos added from then on)*
- [x] **I-4** Local thumbnail cache (not in iCloud) and a gallery per peak. *(`ThumbnailFiles`; the peak page shows
      all photos of its entries once more than one has some, `PeakGalleryView`)*
- [x] **I-5** Delete photos with their entry; find unused photos. *(deleted with the entry and when removed in the
      editor, unless another entry links them; Settings › Unused photos lists files no entry mentions, to pick and
      delete)*

## Peak book entries: reading and tags (done, 29–30 Nov 2026)

- [x] Entries open as a page to read (`EntryView`): status and date, the peaks, tags and the 3D picture; one card
      with the track profile, the numbers, weather and companions, difficulty and huts; photos; notes.
- [x] The editor (`EntryEditorView`) has the same layout with every value editable in place (bubbles, number
      tiles, pickers as sheets); Edit opens it from the entry page, new entries open in it directly.
- [x] Tags (`tags: [skitour, sunset]` in the front matter, `EntryTags`): shown under the title, picked from the
      tags used before or typed; the peak book filters by tag (chips at the top, and the filter menu).

## App review (21 Dec 2026)

A pass over all features for bugs, smells and performance. Fixed right away:

- [x] **RV-1** Faraway viewpoints used the phone's clock: from Germany, "noon" at Kala Patthar was 16:45 there,
      and a place picked in America was lit at night. The sun path's hours, its day, the 3D terrain's light
      (noon by default, the Light sheet's date and time) now use the viewpoint's time zone: the phone's for GPS,
      the demo places' own, else Apple's geocoder, offline whole hours from the longitude
      (`Sun.approximateTimeZone`). Changing places keeps the light's time of day on the new clock.
- [x] **RV-2** Memory: the map and the finder each had their own cache of decoded tiles (up to ~400 MB each with
      30 m tiles), the peak portraits their own land cover (up to 100 MB). Now one `TileLoader` and one
      `LandCoverLoader` for all, and a memory warning empties the tile, land cover and overview caches (and the
      finder's 3D terrain while it isn't shown).
- [x] **RV-3** Untranslated texts: the Apple Health import options and messages, hours/minutes in the tour
      editor, the VoiceOver label "View from the summit" (8 languages).
- [x] **RV-4** In the outline style the sun only moved when the view moved; it now moves on every half minute,
      and its path turns over at midnight.

Still open:

- [x] **RV-5** Performance: the peak book read every entry file and looked up every peak in the databases each
      time the app came back to the foreground. Now only new and changed files (by modification date) are read and
      matched; all of them again only when the installed peak data changes. Entries saved with edited peaks are
      matched again at the next reload.
- [ ] **RV-6** *(prepared: `Signposts` marks the horizon, map layer, finder terrain and finder shadow builds as
      intervals in Instruments' Points of Interest, and logs the memory left after the big builds in the console,
      category `memory`)* Measure on a device (with M-7c and V-3): memory with the map and the 3D finder after
      RV-2, frame rate in follow mode with the 3D terrain, the time the cast shadows take.
- [x] **RV-7** Large files split: `MapScreen.swift` (~1,000 → ~620 lines) into `MapControls` (top and bottom
      controls, layers menu), `MapPlacePicking` and `MapSceneView` (with the tilt gesture); the RealityKit uploads
      (meshes, images, raw textures with mip chains) from `MapModel` into `RealityResources`, shared with the
      finder's terrain; `MarkdownPreview` and `PeakPickerView` out of `EntryEditorView.swift` (~830 → ~690).
- [x] **RV-8** The finder's and the map's peak labels share `PeakLabels.swift`: the label text with its peak book
      symbol and its measured width (`PeakLabelText`), the rows of the last frame (`LabelRows`) and the peak filter
      (`MapPeakFilter.shows`). Their data caches stay apart (visible peaks per result vs. peaks of the map's
      layers).
- [x] **RV-9** UI tests beyond the peak book (`FinderMapUITests`): the finder's style switch, its Light sheet,
      hiding and showing the interface in the finder and on the map, picking a place on the map (and cancelling),
      the offline data list from Settings. The simulator has no offline data, so the Light sheet and place picking
      start from launch arguments (`-UITestFinderLight`, `-UITestPickPlace`); the 3D terrain itself isn't built.
- [x] **RV-10** The 3D terrain's light (day and time) has its own sun button on the finder's right edge, next to
      the map button (the bottom bar has no room left on a phone in portrait), instead of the layers menu.
- [x] **RV-11** Layers menu › *Hide interface*, in the finder and on the map: every control (and the map's book
      sheet) goes, the view and its layer settings stay; a small eye button in the top corner brings them back.
- [x] **RV-13** Peak filter *No peaks* (after *All peaks* and *Peak book only*), in the finder and on the map:
      no peak labels or peak book markers; a peak found with the search still shows.
- [x] **RV-14** Apple Health import: many workouts "couldn't be read" (a user report: 366 next to 218 found).
      Likely the iPhone locking during the long read (Apple Health shares nothing while locked: every remaining
      workout failed). Bug: the anchor was stored all the same, so failed workouts were never read again. Now the
      screen stays on while reading, a locked iPhone is waited out, other errors get one more try, the anchor is
      kept back while anything failed, and the summary lists why (top 5 reasons with counts).
- [x] **RV-12** Past peaks from the photo library: *Import History › Photo library* reads the photos' places, dates and
      heights (`PhotoHistory`, `SummitPhotos`), finds those within 100 m of a peak and within 80 m of its height, and
      offers one entry per day for review, with up to 5 of its photos (can be switched off). Listed but not picked: a
      single photo, no height, a restaurant on the top (a lift or a road?), photos on 8 or more days, another entry of
      that day. Left out: peaks photographed on 8 or more days, 3 of them at night (a home), and Peaker's own saved
      pictures. Tried with a real library (177 climbs): copying the photos from iCloud took so long that the import
      seemed to hang, so entries now link to them (`photos:cloud/<id>`, `LibraryPhotos`); they load when looked at.
- [x] **RV-15** Second review (photos, huts, photo scan). Fixed: a tour that couldn't be saved, or was left when an import
      was stopped, was marked as read and never offered again; stopping a photo scan said that no photo was taken on a
      summit; a hut stayed marked on the map after "Show on map" for a track; 3D terrain counted as proven before its
      20 seconds were over; deleting many unused photos read every entry once per photo. `HistoryImporter` and
      `HutsAlongTrack` have their own files.
- [x] **RV-16** Setting "Load iCloud photos into Peaker": keeps copies of the library photos that entries link to
      (`OfflinePhotos`, in Application Support, not among the peak book's files); off removes them, except where the
      photo is gone from the library. Photos added by hand are linked too where Peaker may see them in the library.
      *(To check on a phone: loading hundreds of photos, switching off again.)*
- [x] **RV-17** Tracks on the finder's 3D terrain again, now as an option in its layers menu (the map's setting); they
      fade into the haze. Height exaggeration stays on the map only: the labels need the true heights.
- [x] **RV-18** Filter button on the peak book and the import review: tour date, place (country, mountain region, peak),
      and in the peak book the last edit (`TourFilter`, `TourFilterView`, `TourPlaces`).
- [x] **RV-19** Sorting of the same lists: tour date, place (country, region, peak); in the peak book also last edit,
      status and tags, in the review the kind of activity (`TourSorting`, `TourGroups`).
- [x] **RV-20** Activity and difficulty are one setting (`activity:` in the entry file, `TourActivity.swift`): activities
      to tick with their grades below. Imports store it instead of a tag; older entries get it from their grades or
      import tags. The lists filter and sort by it.
- [x] **RV-21** Perceived effort, 1 to 9 in three groups (easy, medium, hard), set with a slider in the editor
      (`effort:` in the entry file, `EffortSlider`).
- [x] **RV-24** Photos of an entry can be rearranged: the editor shows them as a grid, drag one to another place
      (`PhotoArranger`, `EntryPhotos.moving`). The order is that of the links in the entry file.
- [x] **RV-23** Pictures of entries: the first photo (setting, on by default), else the peak in 3D, else a grey
      mountain where there is no elevation data (`PeakPicture`).
- [x] **RV-22** Peaks along a track: measured to the line, not only to its points; up to 150 m away when the track gets
      within 40 m of the summit's height (`Track.peaksPassed`). The map's summit dots lie on the drawn terrain instead
      of floating at the official height.
- [x] **RV-25** *My position* on the map (a user report: did nothing, or went to the peak seen "from the summit"):
      always the GPS position, also for the blue dot and the distances on the map; without one it says that it is
      still looking (and goes there once found), that access is off, or that none was found. The finder's map button
      leaves a picked place or summit, so the banner for that is gone.
- [x] **RV-26** App start: a cover in the launch screen's colour until the terrain is sharp, instead of the coarse globe
      and terrain steps. Faster: the map starts at the remembered last climb without waiting for the peak book; the
      detailed layer is built before the surroundings and the finder's view; the peak book is read once, on all
      cores. (Still to measure on a device.)
- [x] **RV-27** The map's textures are drawn on the GPU (`MapLayerRenderer`, `MapLayer.metal`), looking the same: the map is
      sharp after 1.4 s instead of 2.6 s at the start, 1.1 s instead of 2.5 s after a jump (iPhone 17 Pro; numbers and
      what could still be done: `docs/gpu-map-plan.md`).

---

## Device measurements: fixes and what is left (22 Dec 2026)

Done (commits on `master`):

- [x] **DM-1** Peak book: an entry file that can't be read no longer loses data or photos (`22e7eda`).
- [x] **DM-2** Finder: no redraws while the phone is still; saves power when hot or in Low Power Mode (`3471af1`).
- [x] **DM-3** Memory: freed after 15 s in the background (1,347 → 712–790 MB) and before the map builds
      (peak 1,826 MB, before up to 2,150 MB) (`f1f58e3`).
- [x] **DM-4** Finder no longer starts with the outlines when the app ended in the background (`3d63082`).

Open:

- [ ] **DM-5** Full test run after these fixes: all PeakerKit tests (only the changed parts were rerun) and the UI
      tests; then CI on `master` once pushed.
- [ ] **DM-6** The memory log only writes when a build is done, so it misses the peaks: also log "MB left" during
      the builds.
- [ ] **DM-7** DM-2 on a phone that is really in Low Power Mode or hot (so far only with the setting forced).
- [ ] **DM-8** Map after more than 15 s in the background with the finder open: check on a phone that it builds
      again quickly (so far in the simulator, without downloaded data). The 1,826 MB peak was measured before the
      map's layers were freed too: measure switching between map and finder once more.
- [ ] **DM-9** Judge terrain, labels and shadows against real mountain photos, and at the Zugspitze (not from
      Munich). Checked so far: Gornergrat, one direction.
- [ ] **DM-10** Compare the peak book on the test phone with the backup made before the fix builds.
- [ ] **DM-11** Clean up after the measurements: the Driver-Runner app and six test pictures on the phone, the local
      branch `throwaway/icloud-test` with its worktree, and the measurement folder.
- [x] **DM-12** iCloud (B-13 to B-16): the container and the App ID's capability exist and a test build could write,
      read and delete a file; used since the iCloud sync.
- [x] **DM-13** From a viewpoint right below a summit (Kleinkaiser, ~50 m away) the 3D terrain drew the summit many
      degrees too low, so the sun path and its times didn't match it. *(`FocusedGrid`: mesh points every 2.5 m at the
      viewer, fewer further out; the outlines sample more closely nearby too. To check on the phone.)*

---

## Milestone 15 — iPad and Mac

- [x] **D-1** iPad: the peak book beside the map (`BookPanel`), the finder's light as a card, all rotations, "iPad" in the
      texts, UI tests on an iPad with screenshots.
- [ ] **D-2** Look at it on a real iPad: finder with compass and camera, resized windows (window buttons over the finder's
      top bar?), the pickers' sheets.
- [x] **D-3** Mouse, trackpad and keyboard: the wheel zooms, two fingers move, ⌥ or the right button turns and tilts
      (`PointerGestures`), shortcuts in the menu bar (`PeakerCommands`).
- [ ] **D-4** The iPad app on a Mac (Apple silicon); Mac Catalyst only if that isn't good enough.
- [ ] Before a release: sync tested on two devices (B-17). Once in the App Store, iPad support can't be dropped again.

## Later ideas (V3+)

- [x] Sun path overlay with real sunrise/sunset over the terrain *(done in V1)*; moon still open
- Additional POIs: huts, passes, lakes, towns
- Apple Watch / widget showing the current direction
- Share a panorama as an image/link
- [x] 30 m packs near the viewer *(done: Copernicus GLO-30)*; even higher-resolution packs (lidar DEMs like swissALTI3D, Austrian/German state DEMs) for selected countries
- Android version (the data pipeline and pack format stay the same)
- Map extras: hiking routes or GPX tracks of entries, huts and passes

## Open questions

- Should GLO-30 be the default for small mountainous countries and GLO-90 for large ones?
- Should packs be by country only, or also offer custom regions (e.g. "Alps") made from the same tiles?
- How to handle disputed borders and how countries are named in the catalogue?
- Free app vs. paid / in-app purchase for downloads? This affects hosting cost planning.
