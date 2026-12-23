# Plan: photos and huts (I-3 to I-5, H-9, L-15)

Status: built (23 Dec 2026), not yet tried on a phone. Differences from the plan are marked *(built: …)*.

## 1. Photo storage: I-3 and I-5

**I-3 Keep the location (setting).** Today `PhotoEncoder.encode` always drops GPS data.
- Settings › Peak book: *Keep photo locations*, off by default. Footer: shared entry files then show where a photo
  was taken.
- `encode(_:keepsLocation:)` copies only the GPS dictionary; IPTC/XMP stay out. `PeakBook.savePhoto` passes it on.
- Only affects photos added from then on: stored photos have already lost their location. Photos taken with the
  in-app camera have none.
- Test: encode a photo with GPS both ways and read the result's properties.

**I-5 Find unused photos.** Files in `Photos/` that no entry links to (an entry edited in the Files app, an editor
left without saving).
- `EntryPhotos.unused(files:bodies:)` in PeakerKit, tested: percent-encoded names, links in several entries.
- Settings › Peak book: *Unused photos* with number and size; opens a grid to look at, select and delete.
- Safety: never deletes by itself; skips files newer than a day (an open editor's photos aren't linked yet); offers
  nothing while an entry file couldn't be read. Must be revisited with iCloud (B-14): an entry not downloaded yet
  would make its photos look unused.

## 2. Gallery per peak: I-4

The thumbnail cache is done (`ThumbnailFiles`, in Caches, not in iCloud). Left is the gallery:
- `PeakDetailView`: a row of thumbnails from all entries of the peak, newest first *(built: only with photos in more
  than one entry; a single entry shows its own right below)*; *Show all* opens a grid by date.
- Tapping opens the existing `PhotoViewer`, with the entry's date and a way to the entry.
- An entry with several peaks shows its photos on each of them: a photo isn't tied to one peak.

## 3. Huts on imported tours: H-9

- `HistoryCandidate.make` also runs `HutsAlongTrack.find`; the review row shows the huts, `save` writes them to
  `tour.huts`. A wishlist entry that becomes the climb gets the ones it doesn't have.
- Speed: `find` runs one query for the track's bounding circle and compares every hut with every point. For imports:
  query the bounding box, drop huts outside it, and put the points in a coarse grid first. *(built: `Track.firstPasses`, the grid the
  peaks already used; ~1.6 ms per 4,000-point tour in a debug build, without the database query)*
- Passing isn't visiting: a bulk import has no toggle per hut (the single track review has). Proposal: add huts and
  bivouacs within 100 m, no restaurants.
- Tours imported earlier stay as they are.

## 4. Huts on the map and in the finder: L-15

**a. Hut page.** Name, kind, height, operator, beds, website link, *Show on map*, and the entries with this hut (by
ID). Also opened from the hut rows of an entry. Huts typed by hand have no data and stay plain text.

**b. Map.** Symbol by kind (`HutInfo.systemImage`), the name when there is room; tap opens the hut page.
- Layers menu: *Huts*, on by default, shown only when zoomed in. Restaurants only at the closest zoom.
- New `HutDatabase.huts(in: GeoBox)`; loaded per map area off the main thread, not per frame.
- Peaks go first: huts take the label space that is left (`SymbolLayout`).

**c. Finder.** Symbol and name for huts in line of sight.
- Layers menu: *Huts*, off by default, up to 15 km.
- Visibility as for peaks (`Horizon.visibility`), but huts lie on slopes: no snapping to the ridge line (peaks are
  snapped to the highest terrain on their ray). *(built: always the terrain's height, so a hut stands
  on the drawn ground; the data's height only where there is no terrain)*
- Also in saved pictures (R-6), which draw the same overlay.

## Not in this plan

RV-12 / H-16 (summits found from the photo library) comes after step 2. It reads photos in the *library*; I-3 to I-5
are about photos already in the *peak book*. It would reuse the photo access and loading of `DayPhotosPicker`,
`savePhoto` (so the I-3 setting applies) and the import review, with `imported_from: [photo:<id>]` against duplicates.

## Decisions

Taken as proposed: H-9 adds huts and bivouacs within 100 m, no restaurants; huts are on by default on the map and off in
the finder; photo locations are off by default.
