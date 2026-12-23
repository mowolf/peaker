# Tour log: weather, track stats, huts, difficulty — implementation plan

Status: **phases 1–3 done** (L-1…L-14; the profile of L-10). Huts on the map and in the finder (L-15) done too. Open: the track on the 3D map (L-10). Decisions from the review (2026-11-29) are worked in: weather is
entered by hand (WeatherKit lookup moved to the future list), total *and* moving time are shown, scale and weather
names are stored in English and translated on screen. Tick the boxes as work lands, and keep this file the source of truth
across sessions. IDs (`L-…`) follow the scheme in [`TODO.md`](../TODO.md).

## Goal

The peak book entries should hold what a tour log usually records. Today this is written by hand in the notes:

```
Wetter: ☀️
Höhenmeter:  ⬆️1400 ⬇️1400
Distanz:
Zeit:
Begleiter: Mo, Paul, Lou          ← done: companions picker
Hütten/Einkehr: -
Schwierigkeit: einfach, B
```

| Field | How it gets filled |
|---|---|
| Weather | Picked by hand: weather symbols from a list + temperature (automatic lookup: future) |
| Ascent / descent / distance / time | From an imported GPX/KML track, or typed in |
| Huts / places to eat | Picked from OpenStreetMap huts in the pack data (like peaks), or typed |
| Difficulty | Picked from the common scales (SAC, via ferrata, UIAA, alpine, ski), or typed |

## Principles (unchanged from the peak book)

- The Markdown file stays the only source of truth: every new field is a front-matter key, readable and editable
  by hand. Unknown keys and comments keep surviving app saves (`PeakEntryFormat`).
- Everything optional; old files stay valid. A missing key means "not recorded", not zero.
- Works offline: nothing here needs a network.
- **Stored in English, shown translated**: weather conditions, difficulty scales and other fixed words are written
  to the file as English keywords and localized on screen. Hand-written words the app doesn't know are kept and
  shown as written.
- Pure logic (format, track parsing, stats, difficulty scales) lives in PeakerKit with unit tests; the app only
  does UI, files and network.

## File format (B-1 extension)

New top-level keys, all optional. Example (IDs and coordinates are placeholders):

```markdown
---
date: 2026-08-14
status: summited
peaks:
  - id: wd:Q…
    name: Großvenediger
    elevation: 3657
    lat: 47.1092
    lon: 12.3458
companions: [Mo, Paul, Lou]
weather: [sunny, thunderstorm]   # conditions in the order they came; shown as ☀️ ⛈
temperature: [2, 14]             # °C: one value (12) or min and max
ascent: 1400          # metres
descent: 1400         # metres
distance: 14.2        # kilometres
time: "6:30"          # total h:mm, start to finish
moving_time: "5:10"   # optional, only from a track
huts:
  - id: osm:n…
    name: Kürsingerhütte
    elevation: 2547
    lat: 47.1270
    lon: 12.3150
  - name: Postalm         # typed by hand: no id/coordinates
activity: [hike, via-ferrata]
difficulty: ["SAC T4", "Via ferrata B", easy]
effort: 6
track: Tracks/2026-08-14 Großvenediger.gpx
---
```

Decisions:
- **Units in the file are fixed** (metres, kilometres, h:mm), whatever the display unit setting is. Display
  converts (`AppSettings.elevation(_:)` already does for metres/feet).
- `weather` is a list of **English condition keywords** (see L-3b), shown as emoji + translated name. A word
  the app doesn't know (hand-written, e.g. "föhn") is kept and shown as text. Several entries for a day that
  changed ("sunny, then thunderstorm").
- `temperature` is in °C in the file (display converts to °F with the imperial setting): one number, or
  `[min, max]`. Lenient reading: `12`, `12 °C`, `2-14`, `2–14 °C`.
- `huts` uses the same shape as `peaks` (`PeakEntry.Peak`-like: id, name, elevation, lat, lon), so matching
  across dataset versions works the same way (id → nearest within 200 m → snapshot).
- `activity` is a flow list of words: hike, via-ferrata, mountaineering, climbing, ski-tour, snowshoe, walk, run, ski,
  ride. Without it the app goes by the scales in `difficulty`, then by the tags older imports gave (`skitour`, …).
- `difficulty` is a flow list of plain strings. Known scales are written with their scale name ("SAC T4",
  "Via ferrata B") so "B" can't be misread; anything else is kept as typed ("easy", "einfach").
- `effort` is how hard it felt, 1 to 9 (1–3 easy, 4–6 medium, 7–9 hard).
- `track` is a path relative to the peak book folder; the file itself is copied into `Tracks/` there, so it
  shows in the Files app next to the entries and is backed up with them.

## Phase 1 — Format and manual entry

- [x] **L-1** PeakerKit: `PeakEntry` gets `weather: String?`, `ascent: Double?`, `descent: Double?`,
      *(done as `PeakEntry.Tour`; times are whole minutes)*
      `distance: Double?` (km), `time: Duration?`, `movingTime: Duration?`, `weather: [String]`,
      `temperature: ClosedRange<Double>?` (a single value is min == max), `huts: [Place]`,
      `difficulty: [String]`, `track: String?`. Reader/writer in `PeakEntryFormat` (add to `knownKeys`, keep
      unknown keys/comments). Parse leniently: `1400`, `1400 m`, `1'400`, `1.400`; `6:30`, `6h30`, `6.5 h`.
      Tests: round trip, old files unchanged on save, hand-written variants, field-only edits keep the rest of
      the front matter byte-identical.
- [x] **L-2** *(`TourSection`; shown for climbed/attempted entries; huts can be typed by name until phase 3;
      times via hours/minutes wheels)* Entry editor: a "Tour" section between Peaks and Companions:
      ascent ⬆️ / descent ⬇️ (number fields with unit), distance, total time and moving time (hours + minutes
      wheels; moving time optional), weather + temperature (see L-3b), difficulty (chips + "Add", see L-3),
      huts (list + "Add", phase 3), "Import track" button (phase 2). Empty fields show as placeholders, not zeros.
- [x] **L-3** Difficulty picker (PeakerKit `DifficultyScale` with the grades; UI: scale → grade, or free text,
      plus "recently used" like companions):
      - Hiking: SAC T1–T6
      - Via ferrata: A, A/B, B, B/C, C, C/D, D, D/E, E, F (Schall); optional K1–K6 (Hüsler)
      - Climbing: UIAA I–XII (with +/−), French 3–9c
      - Alpine (overall): F, PD, AD, D, TD, ED (with +/−)
      - Ski touring: SAC L, WS, ZS, S, SS, AS, EX
      - Snowshoe: WT1–WT6
      - Mountain bike: S0–S5
      - Free text (e.g. "easy", "exposed ridge")
- [x] **L-3b** *(`WeatherPickerView`; temperature with steppers)* Weather picker (PeakerKit `WeatherCondition`: keyword ↔ emoji, English name; localized in the
      app's string catalog):
      sunny ☀️, mostly-sunny 🌤, partly-cloudy ⛅, cloudy ☁️, fog 🌫, showers 🌦, rain 🌧, thunderstorm ⛈,
      snow 🌨, wind 💨, hot 🥵, cold 🥶.
      UI: a menu/grid of the symbols (tap to add, tap again to remove; order kept), plus temperature: a toggle
      "Range" between one value and min–max, number fields in the display unit (°C/°F from the unit setting).
      Shown in the entry and the list row as `☀️⛈ 2–14 °C`.
- [x] **L-4** Peak book list row: one line with the stats when present:
      `☀️ 14 °C · ⬆️1400 ⬇️1400 · 14.2 km · 6:30 (moving 5:10) · T4` — total and moving time both shown when known.
      Search (`PeakBookView` haystack) also covers huts, difficulty and weather.
- [x] **L-5** *(this year's ascent and distance tiles in the stats card)* Stats (`PeakBookStats`): total ascent and distance per year, next to the peaks per year.

## Phase 2 — GPX / KML track import

- [x] **L-6** *(`Track.swift`; KMZ still open)* PeakerKit `TrackParser` (`XMLParser`, which Foundation has on all platforms):
      - GPX 1.0/1.1: `trk/trkseg/trkpt` (lat, lon, `ele`, `time`); several tracks/segments kept apart (a gap
        between segments is a pause, not a straight line); `rte/rtept` as a fallback (no times).
      - KML: `LineString/coordinates` ("lon,lat[,alt]" tuples, no times) and `gx:Track` (`when` + `gx:coord`).
      - KMZ (zipped KML): later, needs an unzip; most apps export GPX anyway.
      - Robust to: missing elevations or times on some points, unsorted/duplicate times, huge files
        (stream, don't build a DOM; 100k points must stay fast).
- [x] **L-7** *(`TrackStats`: 5 m jitter filter, 50 km/h jump filter, 10 m resampling, 50 m moving average, 5 m hysteresis; tests in `TrackTests.swift`; the real-GPX comparison with another tool is still to do)* PeakerKit `TrackStats` — the important part, test-driven:
      - **Distance**: sum of great-circle segment lengths (haversine), 2D (hiking apps report 2D). Drop GPS
        jumps (implied speed > 50 km/h on foot) and jitter while standing (points within ~3 m of the last kept
        point).
      - **Ascent/descent**, computed so that intermediate ups and downs count but noise doesn't:
        1. Elevation per point: the GPS/barometric `ele` if present, else the DEM height from our tiles
           (`TileLoader`, 30 m where downloaded). Option to always use the DEM (GPS elevation of phones without a
           barometer is noisy; many tools — Komoot, Strava "corrected" — use a DEM too).
        2. Resample by distance (every 10–20 m) so dense and sparse logging give the same result.
        3. Smooth lightly (moving median/average over ~50–100 m).
        4. **Hysteresis**: accumulate a climb only once the elevation has moved more than a threshold
           (≈ 5 m with barometric/DEM data, ≈ 10 m with GPS-only) from the last turning point; then the whole
           change since that turning point counts. A real 40 m dip between two summits adds 40 m down and 40 m
           up; 2 m wobbles add nothing.
        Tests: synthetic profiles (single climb, up-down-up with a real intermediate dip, sawtooth noise ±3 m on
        a flat line → ~0, noise on a climb → the climb), a real GPX fixture compared with known values from
        another tool (± 5 %), dense vs. thinned copy of the same track give the same result.
      - **Time**: total = last − first timestamp. Moving time = sum of segments with speed above ~1 km/h and
        no gap longer than a few minutes. Both are written (`time`, `moving_time`) and both shown. No times →
        both stay empty (user types them).
      - Also from the track: highest point (and whether it matches a peak of the entry), start point (for a
        future weather lookup), bounding box.
- [x] **L-8** *(`TrackImportView.swift`: review sheet with recorded vs. map heights, fill empty or replace, date from the track; "Open in Peaker": H-11 in docs/history-import-plan.md)* Import UI: "Import track" (`.fileImporter` with GPX/KML UTTypes; declare `com.topografix.gpx`
      and KML as imported types in `project.yml`). Copies the file to `Tracks/<entry name>.gpx`, sets `track:`,
      fills ascent/descent/distance/time/moving time — overwriting only empty fields, or after asking. Shows a summary sheet
      first ("⬆️1412 ⬇️1398 · 14.3 km · 6:31 — use these?"). Also: open a GPX from Files/AirDrop/another app
      ("Open in Peaker" → new entry or attach to an existing one), later.
- [x] **L-9** *(peaks within 75 m, in the review sheet; huts follow with phase 3)* Suggest peaks from the track: peaks within ~50 m (horizontal) of the track's high points, from the
      installed peak DBs → "Add Großvenediger, Kleinvenediger to this entry?". Same for huts the track passes.
- [ ] **L-10** *(profile done: `ElevationProfile` in the entry and the review sheet; the line on the 3D map is open)* Show the track: elevation profile (Swift Charts) in the entry; the track as a line on the 3D map
      when the entry is shown on the map (later; needs a line mesh draped over the terrain).

## Phase 3 — Huts and places to eat (Hütten / Einkehr)

Source: **OpenStreetMap** (ODbL, already used and attributed for peaks).
- Alpine club data (DAV/ÖAV/AVS: alpenvereinaktiv.com, Hüttenportal; SAC hut list) has no open API or licence
  for reuse, so it can't be bundled. OSM covers these huts well, and their `operator` tag (e.g. "Deutscher
  Alpenverein Sektion …", "ÖAV", "SAC", "CAI") lets the app show the club, and `website` links to the hut page.
- Wikidata (CC0) via the `wikidata` tag for extra names/links, as for peaks.

- [x] **L-11** *(`pipeline/peaker_pipeline/peaks/huts.py`; one read of each extract for peaks and huts; tests in `tests/test_huts.py`)* Pipeline: extract huts per country with osmium (same Geofabrik extracts as the peaks):
      - `tourism=alpine_hut` (staffed mountain huts), `tourism=wilderness_hut` (bivouacs, unstaffed huts),
        `amenity=shelter` + `shelter_type=basic_hut`;
      - Einkehr: `amenity=restaurant|cafe|biergarten` that are mountain places: name matches Alm/Alpe/Hütte/
        Jausen(station)/Berggasthaus/Bergrestaurant/Rifugio/Baita/Refuge/Cabane/Chata …, or tagged
        `building=hut`, or above ~1000 m (DEM height); drop the rest (village restaurants);
      - nodes, and ways/areas reduced to a centroid;
      - fields: id (`wd:` or `osm:n/w…`), name + `name:*`, kind (hut/bivouac/shelter/restaurant), lat, lon, ele
        (OSM `ele`, else DEM), operator, website, capacity (`beds`), opening hours.
      Tests with a small OSM fixture, like the peaks.
- [x] **L-12** *(`huts`, `huts_rtree`, `huts_fts`; manifest/report list the counts)* Pack DB: new **optional** table `huts` (+ R-tree + FTS), like `peak_texts` ("older DBs lack it"),
      so no schema version bump; document in `docs/pack-format.md`. Packs get rebuilt by the weekly job.
- [x] **L-13** *(`HutDatabase` in `PeakDatabase.swift`: near a point, search; huts are stored on entries like peaks, matching by ID)* App: `HutDatabase` (search by name, near a point/box), matching for entries like B-3
      (id → alias → nearest within 200 m → snapshot).
- [x] **L-14** *(`HutPickerView`: on the track, near the tour, search, typed; the track review also offers huts on the way)* Hut picker, like `PeakPickerView`: "Near this tour" (around the entry's peaks/track), search over
      all installed huts, "Add “…” without data" for typed names. Rows show kind, elevation, operator (club).
- [x] **L-15** Huts on the map (zoomed in; on by default) and in the finder (in line of sight up to 15 km; off by
      default), and a hut page with operator, sleeping places, website and the entries that stopped there.

## Order and size

1. Phase 1 (L-1…L-5, incl. the weather picker L-3b): small/medium, unblocks everything else — start here.
2. Phase 2 (L-6…L-9): medium; L-7 needs the most care (tests first).
3. Phase 3 (L-11…L-14): medium, spans pipeline + pack rebuild + app.
4. Later: L-10, L-15, and the automatic weather lookup below.



## Decisions

- Translation: names go through `String(localized:)` (`TourSection.swift`); the app has no string catalog yet, so
  they show in English until the app gets its German localization.

- Weather: entered by hand (symbols + temperature); the automatic lookup (WeatherKit, maybe Open-Meteo) is a
  future item.
- Time: total and moving time are both stored and shown.
- Fixed words (difficulty scales, weather conditions) are stored in English and translated on screen
  ("Via ferrata B" in the file, "Klettersteig B" on a German phone).

## Open questions

- Should a track import also create the entry (date, peaks) when started from the peak book's "+"?

## Future — automatic weather lookup (not planned now)

Decided 2026-11-29: not now; weather is entered by hand (L-3b). Kept for later, when the lookup would fill the
same `weather`/`temperature` keys as a suggestion.

**Finding (the question "is there a free and easy way?"): yes.**

| Option | Cost | Historical data | Notes |
|---|---|---|---|
| **Apple WeatherKit** (recommended) | Included in the Apple Developer Program (500,000 calls/month) | Daily and hourly history back to about Aug 2021 (sources say 2021 or 2022); one request covers at most a contiguous 10-day window | Native Swift API, no key or server; needs the WeatherKit capability on the App ID + entitlement; must show the Apple Weather attribution (logo + legal link) where data is shown. Forum reports of occasional 404s/gaps for some places and dates → handle "not available". |
| Open-Meteo Historical API (`/v1/archive`, ERA5 / ERA5-Land / IFS) | Free, no key — **for non-commercial use only** (commercial needs a paid plan) | Back to 1940 (ERA5), ~9–25 km grid; the archive lags a few days (recent days come from its forecast API's `past_days`) | Simple JSON over HTTPS; CC BY 4.0 attribution. Fine as a fallback for tours before 2021 if the app stays free/non-commercial. |

- [ ] *(future)* **L-16** Enable WeatherKit: Developer portal → Identifiers → `com.moritzwolf.peaker` → App Services →
      WeatherKit; add the `com.apple.developer.weatherkit` entitlement in `project.yml`; check CI signing still works.
- [ ] *(future)* **L-17** `WeatherLookup` (app): place = track start (or the first peak's coordinates, else the current
      position); date = entry date; hours = the track's start–end if it has times, else 08:00–16:00 local.
      `WeatherService.shared.weather(for:including: .hourly(startDate:endDate:), .daily(startDate:endDate:))`.
      Summary in PeakerKit (testable): dominant conditions → `WeatherCondition` keywords, min–max
      temperature.
      Note: weather is for the valley-scale grid cell, not the summit; mountain temperatures will be lower —
      say so in the UI, or adjust temperature by the lapse rate (−0.65 °C/100 m) to the peak's height.
- [ ] *(future)* **L-18** UI: "Look up weather" button in the Tour section (only for past dates; for a planned entry later:
      a forecast). Fills `weather` (condition keywords) and `temperature`, editable; shows the Apple Weather attribution. Never
      overwrites typed text without asking. Optional: look it up automatically when a track is imported.
- [ ] *(future)* **L-19** Optional fallback: Open-Meteo archive for dates before WeatherKit's history (decide on the
      non-commercial question first).

## Sources

- WeatherKit historical data: [Apple forums 707897](https://developer.apple.com/forums/thread/707897),
  [721786 (10-day window)](https://developer.apple.com/forums/thread/721786),
  [746413 (404s)](https://developer.apple.com/forums/thread/746413),
  [`dailySummary` docs](https://developer.apple.com/documentation/weatherkit/weatherservice/dailysummary(for:fordaysin:including:))
- Open-Meteo: [Historical Weather API](https://open-meteo.com/en/docs/historical-weather-api),
  [Terms](https://open-meteo.com/en/terms), [Pricing](https://open-meteo.com/en/pricing)
