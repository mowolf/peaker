# Handoff: draw the map's textures on the GPU

**Done (26 December 2026), phases 1–3.** The measurements are at the end, with what differs from the plan. The rest is
the plan as it was written from the code at `ad73cb0`; "how it works today" describes the CPU's way, which is still the
reference for the tests, the fallback, and what the finder uses.

## Goal

The map's sharp terrain appears sooner: at app start, after panning, after zooming. **The map must look the same as
now.** Not a goal: a new look, map tiles, another map engine.

## Rules of this repository

- `CLAUDE.md`: finished work goes to `master` right away (no pull request); check CI there afterwards. A push that
  touches `ios/**` on `master` starts a TestFlight upload, so push whole, working phases.
- Swift 6 language mode, data races are errors. iOS 27. The project file is generated: from the repository
  root, `ios/scripts/fetch-world-peaks.sh` (the worldwide peaks), then `cd ios && xcodegen`.
- Texts on screen are translated (`Localizable.xcstrings`, 9 languages). This work should need none.
- Update `TODO.md` and this file when a phase is done.

**Before touching the user's iPhone:** the peak book is the Markdown files, photos and tracks in the app's Documents
folder. Never delete the app from the phone, never erase its data. Ask the user to back the folder up first (Files › On
My iPhone › Peaker), and to agree before a development build is installed over the TestFlight one. If Xcode wants to
remove the installed app first, stop and ask.

## How it works today

A map layer is one square of terrain: a mesh plus two textures, made on the CPU.

| Level | Side | Mesh (full) | Texture (full) |
|---|---|---|---|
| `detail` | 120 km | 961² | 4096² |
| `regional` | 160–2,000 km | 641² | 3072² |

`regional` also has two rougher steps: `preview` (384²) and `quick` (1024²).

`MapModel.start(_:)` runs a build:

1. `MapTerrain.sources` – peaks from SQLite, elevation tiles (`TileLoader`), land cover (`LandCoverLoader`).
2. `MapTerrain.build` – all pixels, in this order:
   1. `HeightGrid.sample` for the mesh heights and for the texture heights (bilinear in the tiles, NaN without data)
   2. `fillMissing` – NaN from the world relief; gives `known` (true: from downloaded tiles)
   3. `HeightGrid.sampleClasses` – land cover class, nearest cell
   4. `CountryOutlines.mask` – country of each pixel
   5. `alignCoasts` – where not `known`, sea and land follow the outlines
   6. `MapStyle.render(…, countries:, lines: false)` – colour, shading, water, coast line
   7. `MapStyle.grayOut` – land that isn't `known` in grey
   8. `borderDistance`, `waterDistance`, then `MapLines.texture` – line data for the shader
3. `MapModel.makeEntity` / `RealityResources` – mesh, colour texture (through a `CGImage`, with mipmaps), line texture
   (raw bytes, no mipmaps), `CustomMaterial` with `mapSurface` from `MapSurface.metal`.

At app start a cover hides the map until the detailed layer is there (`MapModel.isStarting`, `MapStartCover`), and the
regional layer waits for the detailed one.

### Measured

One detailed layer on a 4-core Linux machine, release build, made-up terrain. Only good for proportions.

| Step | Time |
|---|---|
| `MapLines.texture` | 0.31 s |
| `MapStyle.render` | 0.29 s |
| Texture heights | 0.16 s |
| Country mask | 0.04 s |
| Border distance | 0.04 s |
| Mesh | 0.03 s |
| Mesh heights | 0.01 s |

Not included: unpacking tiles, land cover, rivers, upload. Comments in `TileLoader` give ~20 ms for a 90 m tile and
~100–200 ms for a 30 m tile, two of the latter at a time. **Nobody has measured this on a phone**, so phase 1 comes first.

## Phase 1: measure

`Signposts` has the interval "Map layer", which covers only `build(.full)` and the upload. Add, for `detail` and `regional`
apart:

- "Map sources", split into elevation tiles and land cover
- "Map draw" (`MapTerrain.build`), split into heights, colour, lines
- "Map upload" (`makeEntity`)
- "Map start": from launch until `MapModel.endStart`

Overlapping intervals under one name need their own signpost ID (`makeSignpostID()`).

Measure with Instruments (Points of Interest) on the phone:

- **Release build.** `project.yml` sets `-Onone` for Debug, whose numbers say nothing.
- Cold start, second launch or later (the first after an update reads the peak book without its cache).
- 5 runs each, note the median: app start; "My position" to a place more than 100 km away; panning past the layer's edge.
- Also peak memory, and visible stutter while panning.

Put the numbers in the table at the end. **Decide with them:** if drawing and upload together are less than about a third
of "Map start", the GPU can't help much. Then stop, tell the user, and suggest "If it is still slow" below instead.

## Phase 2: heights and colour on the GPU

A new Metal compute file (e.g. `Services/MapLayer.metal`) and a Swift type that runs it (e.g. `MapLayerRenderer`). It
replaces steps 2.1 (texture heights only), 2.2, 2.3, 2.5, 2.6 and 2.7, for the map's `quick` and `full` layers.

- **In:** elevation tiles (Int16), land cover (UInt8), the country mask from the CPU, the world relief, the style as a
  small buffer (tints, paint per class, water, coast, shading).
- **Between:** a height texture (Float32) and `known`. Keep both on the GPU: phase 3 needs them.
- **Out:** the colour texture, written straight into a `LowLevelTexture`, then its mipmaps in the same command buffer.
  `RealityResources.rawTexture` already shows how a `LowLevelTexture` becomes a `TextureResource`.

What stays on the CPU: the mesh and its 961² / 641² heights (`grid`: labels, visibility and the ground under the camera read
it), the country mask, border and river distances. Until phase 3 is done, `MapLines.texture` still needs the CPU texture
heights: either read them back once, or do phases 2 and 3 on one branch and push them together. Don't push a state that
computes the heights twice and is slower than now.

The CPU code stays: the tests compare with it, and it is the fallback when the GPU step fails. `FinderScene` (smooth
heights, wandering land cover edges, normals, no shading), `GlobePatch`, `WorldImage` and the `preview` step keep using it.

## Phase 3: line data on the GPU

The heights smoothed twice with the 5×5 binomial kernel (separable: rows, then columns), then the packing of
`MapLines.texture`. Border and river distances come from the CPU as they are now, as an input texture or buffer.

`MapSurface.metal` reads this texture texel by texel, so the bytes must arrive exactly: `.rgba8Unorm`, no colour conversion,
no mipmaps.

## Traps

- **NaN:** Metal's fast math may treat `isnan` as always false. Turn fast math off for these kernels, or carry `known` as
  its own flag and never test for NaN. The smoothing skips NaN samples and weighs the rest.
- **Precision:** the CPU uses `Double` for coordinates, the GPU has only `Float`. Don't pass latitudes and longitudes:
  compute each tile's origin and step in pixels on the CPU in `Double`, and pass positions relative to the tile.
- **Tile edges:** neighbouring tiles share their edge row and column, and a layer mixes 30 m and 90 m tiles (different sizes).
  Pick one tile per pixel exactly as `TileTable` does.
- **Heights not known:** the relief is ~70 MB decoded. Upload only the part under the layer.
- **sRGB:** the colour texture is sRGB today (`semantic: .color`). Check that a compute kernel may write the sRGB format
  on the device and on the simulator; otherwise render into it. Wrong here means a map that is too light or too dark.
- **Order:** `render` handles lakes, sea, coast and missing data in a fixed order, and water on a slope is not painted as
  water. Port it line by line; the comments there say why.
- **Rounding:** `render` cuts off to a byte, `MapLines` rounds. The GPU rounds when it writes a unorm texture.
- **Stutter:** the GPU also draws the map meanwhile. Split a layer into strips with their own command buffers, and check
  between them whether the build was cancelled (`Task.isCancelled`), as the CPU steps do.
- **Memory:** no full-size texture more than needed; take scratch textures from a pool or heap and free them after the
  build. Peak memory must not grow noticeably.
- **Background:** iOS refuses GPU work from an app in the background. A failed command buffer must end the build cleanly
  (`finish(_:installed:)` with `false`, so it is tried again), never crash or hang.
- **Pipelines:** compile them once, off the main thread, while the app starts, not at the first layer.
- **Entity swap:** `install` and `show` in `MapModel` empty `texture` and `lines` after the upload. Finished textures should travel
  beside `MapTerrain`, not as byte arrays in it.

## Tests

- **Same picture:** draw the same terrain with the CPU and the GPU and compare. Colour: at most 2 of 255 off per channel,
  apart from at most 0.1 % of the pixels (edges between classes or tiles). Line data: unpack it first; heights at most
  1 m off, kind of ground and stream flag equal, border and water distance at most 1 step off. These limits are a proposal; if one can't
  be met, look at the pictures and tell the user why before loosening it.
- Cases: sea and coast, a lake, a country border, land without data, a hole in the data, 30 m beside 90 m tiles, snow and
  steep water, southern and western hemisphere.
- There is no app unit test target yet, only `PeakerKit` tests (which run on Linux too) and UI tests. Add one for this in
  `project.yml` and in `.github/workflows/ios.yml`. If the kernels don't run on CI's simulator, say so in the test's skip message
  and run it on the phone.
- `swift test --package-path ios/PeakerKit` and the UI tests as before.
- By eye on the phone, before and after, same place and camera: Alps close up, a coast, a country border, the edge of the
  downloaded data, height lines and rivers on and off, exaggeration 1× and 2×.

## Done when

- The picture tests pass and the user sees no difference in the look.
- "Map draw" plus "Map upload" are clearly shorter on the phone (aim: at least 3 times), and "Map start" is shorter.
- No new stutter while panning, no higher peak memory, no crash after switching apps during a build.
- The numbers are in the table below, and `TODO.md` is updated.

If phase 2 makes no clear difference on the phone, stop and report instead of going on to phase 3.

## If it is still slow

In this order, each only after asking the user:

1. **Save the start area:** the finished detailed layer around the last climb on disk, loaded at launch. Must be made void
   by new country data, another style or exaggeration, and an app update. Uncompressed ~130 MB of textures.
2. **Faster unpacking:** if phase 1 shows it on top: more 30 m tiles at a time (~55 MB each while decoding), or an uncompressed copy of
   the few tiles around the start.
3. **Map tiles:** small squares instead of one large one, so panning only builds the new edge. The largest step: seams,
   labels, holes between layers and the finder all depend on today's layers. The kernels from phases 2 and 3 can draw
   the tiles too.

## Measurements

iPhone 17 Pro, iOS 27.2.1, release build, before: `01341f5` with the signposts; packs of Austria, Switzerland and Germany.
Medians: 5 cold starts at the Zugspitze, 6 jumps over 100 km (Säntis, Großglockner, Jungfrau), 3 pans of 14 s at 12 km a
second. Phases 2 and 3 went in together, so there is one column for both.

| | Before | After |
|---|---|---|
| Map start | 2.59 s | 1.52 s |
| Detail: elevation tiles | 0.43 s | 0.45 s |
| Detail: land cover (meanwhile) | 0.16 s | 0.22 s |
| Detail: draw | 1.27 s | 0.18 s |
| Detail: upload | 0.26 s | 0.20 s |
| Regional: draw + upload | 0.91 s | 0.49 s |
| Jump over 100 km until sharp | 2.48 s | 1.11 s |
| After a pan until all is sharp | 1.17 s | 0.33 s |
| Peak memory: start / jumps / pan | 1,510 / 2,004 / 2,040 MB | 1,449 / 2,048 / 1,977 MB |
| Memory at rest after the start | 1,105 MB | 1,188 MB |
| Pan: time lost to late frames, worst frame | 1.35 s, 159 ms | 1.26 s, 152 ms |

Draw and upload were 59 % of "Map start" before.

### Overlaps (26 Dec 2026)

Two things run side by side since: what a layer needs besides its tiles (countries, distances to borders and rivers:
`MapLayerRenderer.ground`) is worked out while the tiles are unpacked, and the mesh is made while the GPU draws. Same phone
and medians, both builds measured one after the other:

| | Phases 1–3 | With overlaps |
|---|---|---|
| Map start | 1.53 s | 1.40 s |
| Detail: elevation tiles | 0.44 s | 0.51 s |
| Detail: draw (with the mesh since) | 0.18 s | 0.13 s |
| Detail: upload | 0.20 s | 0.05 s |
| Regional: draw + upload | 0.32 s | 0.21 s |
| Jump over 100 km until sharp | 1.29 s | 1.06 s |
| Peak memory: start / jumps | 1,355 / 1,971 MB | 1,440 / 2,069 MB |
| Peak memory: jump after jump while switching apps (6 and 7 runs) | 1,989 MB | 2,344 MB |

A pan settles as fast as before (0.33 s). The start gains less than the 0.2–0.3 s expected: unpacking the
tiles gets slower with company, and the distances (0.39 s then) take nearly as long as the tiles. The price is memory, most of
all when builds are superseded quickly. What is left is
~0.7 s before the first tile is asked for, and the tiles.

### What differs from the plan

- **Colours are Display P3 in the texture.** Loading a `CGImage`, RealityKit converts sRGB to P3; a texture it gets from us it
  takes as it is. Without the same conversion in the kernel the map was visibly more saturated. So the test compares with
  RealityKit's own texture too, not only with the CPU's bytes.
- **Loaded pictures lose quality on a device, ours don't.** What RealityKit loads differs from the CPU's bytes by up to ~15 of
  255 on single pixels (none on average, and none on the simulator), as with lossy compression; the GPU's picture is at most 1
  off. It takes more memory at rest: ~80 MB with both layers.
- **No coordinates on the GPU.** A pixel's latitude depends on its row alone, its longitude on its column alone: the CPU works
  out in `Double` what each row and column reads (`LayerSampling`), and picks the tiles.
- **No NaN on the GPU:** the world relief is drawn first, the tiles over it, `known` is a flag of its own. Without relief or
  outlines the CPU draws.
- **Strips of 512 rows** with 4 more above and below, so no full-size scratch textures. The two smoothings are one pass.
- **An own `MTLTexture`**, wrapped with `LowLevelDeviceResource`: no copy.
- **In the background** iOS refuses the work (tested on the phone): the build ends and is done again when the app is back.
  A layer left at a coarse step is now rebuilt too; before, it stayed coarse until the map moved away.
- **Tests:** `PeakerTests/MapLayerRendererTests` (in the app, on the simulator). No value is more than 2 of 255 off, the line
  data is identical, also on the iPhone. They run with the UI tests, so `ios.yml` needed no change.
