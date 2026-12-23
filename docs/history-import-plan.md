# History import: tours from other services — plan

Status: **H-1…H-6 done** (first version, 2026-12-01). Not yet tested on a device with real exports — see the open
items. IDs (`H-…`) follow the scheme in [`TODO.md`](../TODO.md); tick the boxes as work lands.

## Goal

Bring a whole history of hikes, ski tours and climbs into the peak book in one go. Every tour becomes an entry with
its track, ascent, distance and times, the peaks it passes, and a tag for its kind. Entries are ordinary Markdown
files, the same as hand-written ones, so the import adds no new storage.

## How each source works (research, 2026-12)

| Source | How the data gets out | What Peaker does |
|---|---|---|
| **Folder of GPX** (any app) | Export GPX files to a folder in Files | File picker (several files, a folder, or a ZIP): reads GPX, KML, TCX and FIT, gzipped or not |
| **Apple Health** | HealthKit: `HKWorkout` + `HKWorkoutRoute` (CLLocations with altitude and time) | Asks for read access to workouts and routes, then reads every workout that has a route. Apple Watch and iPhone workouts, and other apps' workouts where they saved the route |
| **Strava** | strava.com › Settings › My Account › *Download or Delete Your Account* › *Request your archive*. You get a ZIP by email: `activities.csv` plus `activities/<n>.gpx/.fit/.tcx(.gz)`. The file number isn't the activity ID; the CSV's `Filename` column links them | Pick the ZIP as it is (or the unzipped folder). Names and types come from `activities.csv` |
| **Strava API** | OAuth app with a client secret, so it needs a server; rate-limited to 100 requests per 15 min and 1,000 per day, at least one request per activity (streams) | **Not done:** needs a backend and takes days for a long history. The archive is complete and offline |
| **komoot** | No public API, and komoot's help says bulk GPX download isn't supported. Single tours: GPX download on komoot.com. Third-party bulk tools use komoot's private API with your password and break when it changes | **No direct import.** Guide: download single tours as GPX, or connect komoot to Apple Health. Whether komoot writes the *route* to Health is to be checked (H-8) |
| **Garmin Connect** | garmin.com › Account › Data Management › *Export Your Data*: a ZIP with ZIPs inside, with the FIT files | ZIPs inside ZIPs are read (up to 3 deep) |

## Pipeline

1. **Read** (`HistoryFiles`, `HealthHistory`; app): one activity at a time, so thousands of tours never sit in
   memory together. Files are read through `NSFileCoordinator`, so files in iCloud Drive that aren't on the device
   yet are downloaded (their hidden `.<name>.icloud` placeholders are listed under the real name). Files without a
   track (indoor activities) are counted apart from files that couldn't be read. Each track's file goes to a temporary folder right away: GPX and KML as they came, FIT/TCX/Health
   tracks written as GPX (`GPXWriter`), so the peak book only holds formats any app opens.
2. **Measure and match** (`HistoryCandidate.make`): `TrackStats` (heights from the map where the file has none,
   through one `TileLoader` for the whole import so tiles load once), peaks within 75 m of the track from the
   installed peak databases (`Track.peaksPassed`, with a grid of the track's points so long tracks stay fast).
3. **Not twice** (`HistoryImport`, PeakerKit):
   - the same tour from two sources (Strava archive *and* Health): starts within 5 min, about the same length →
     keep the copy with more points (`Fingerprint.isSameTour`);
   - already in the peak book: same day and a shared peak, or (no peaks) same day and about the same distance
     (`isKnown`). Checked again while writing, so two picked copies don't both land.
4. **Review** (`HistoryImportView`): grouped by year, "Only tours with a summit" on by default. Picked by default:
   dated tours that pass a peak, aren't known yet, and aren't rides or lift skiing. Select all / none.
5. **Write**, oldest first, in batches of 20 (`PeakBook.batch`: the list is published once per batch): one entry per tour, `status: summited`, the peaks, the tour values, `track:` (copied to
   `Tracks/`), a tag for the kind (`skitour`, `snowshoe`, `climbing`, `trailrun`, `bike`, `ski`), and the activity's
   name as the `# heading` unless it's Strava's automatic one ("Morning Hike"). A wishlist entry for one of the
   peaks becomes the climb instead (like *Mark as climbed*). Then the book reloads to match peaks properly.

## Formats (PeakerKit, unit-tested on CI)

- **GPX/KML** (existing `TrackParser`) plus GPX `trk/type`; **TCX** `Trackpoint` (points without a position are
  skipped) and `Activity Sport`.
- **FIT** (`FITParser`): definition and data messages, both byte orders, compressed time stamps, developer fields
  skipped by size, chained files. Reads `record` (position in semicircles, `enhanced_altitude` or `altitude`, time)
  and `session` sport/sub-sport.
- **ZIP** (`ZipArchive`): central directory, stored and deflated entries, ZIP64; memory-mapped, one entry at a
  time. **gzip** (`Gzip`). DEFLATE through Apple's `NSData.decompressed(using: .zlib)`, which is raw DEFLATE, so
  only on Apple platforms (the tests for it are `#if canImport(Darwin)`).
- **CSV** (RFC 4180 with quoted line breaks, as Strava's descriptions have them). Column names follow the
  account's language; without the English ones, the file column is found by its `activities/…` values.

## Items

- [x] **H-1** Track formats: TCX, FIT, gzip; activity type from GPX/TCX/FIT (`Track.type`, `ActivityKind`).
- [x] **H-2** ZIP reading (ZIP64, nested ZIPs), Strava `activities.csv`.
- [x] **H-3** Duplicate rules (`HistoryImport`) with tests.
- [x] **H-4** Apple Health source (HealthKit entitlement, `NSHealthShareUsageDescription`; CI signs the unsigned
      archive ad hoc with the entitlements so the export keeps them).
- [x] **H-5** Review and import sheet: peak book › … › *Import History*.
- [x] **H-6** The single-track import in the editor reads FIT and TCX too (stored as GPX).
- [ ] **H-7** Try it with real exports: a Strava archive, a Garmin export, a few hundred Health workouts. Measure the
      time per tour, and check the ascent values against the services'.
- [ ] **H-8** komoot → Apple Health: does komoot save routes there? If not, the guide should say "GPX per tour" only.
- [x] **H-9** Huts along the imported tracks: huts and bivouacs within 100 m of the track, no places to eat (a single
      track's review still offers all within 150 m, each to switch off).
- [x] **H-10** Re-import without duplicates when an entry was edited (the date or peaks changed): the import's
      source keys are stored as `imported_from: [health:<UUID>, …]` in the entry's front matter, and a tour with one
      of those keys counts as already in the peak book, whatever was edited since.
- [x] **H-11** "Open in Peaker" for GPX/FIT shared from other apps (also L-8). *(Peaker is a viewer for GPX,
      KML, TCX and FIT (`CFBundleDocumentTypes`); an opened file is reviewed in the import sheet ("Import Tour"):
      always shown, picked unless already in the peak book, imported with its track)*
- [ ] **H-12** Planned routes (GPX without times) as wishlist entries instead of being left unpicked.
- [x] **H-13** Tours without a summit: hikes, mountaineering, climbing, ski and snowshoe tours are shown and picked
      even when they pass no peak (the peak book is a tour book too); runs, rides and walks only with *Show all
      activities*. Such entries have no peaks and a hiking icon in the book.
- [x] **H-14** Import record (`ImportLog`, Application Support `import-log.json`): the source key of every activity
      in a finished review (imported or left out: `health:<uuid>`, `Strava/activities/123.gpx.gz`, the path in a
      picked folder, `file:<name>#<size>`), and Apple Health's `HKQueryAnchor`. The next import skips those keys
      before reading the file or the route, and Health only returns workouts added since the anchor (stored only
      after a complete read, not after *Stop and Review*). *Only new tours* (on by default) turns it off.
- [x] **H-15** Automatic check (*Check Apple Health for new tours*, off by default): when the app opens (at most
      every 10 minutes) new workouts are read; if one would be picked, a *New Tours* sheet shows the review, where
      the user picks, imports, skips them (*Don't Import These*) or leaves them for *Later*.
- [x] **H-16** Photo library as a source: summits found from the photos' places, dates and heights (TODO.md, RV-12).
