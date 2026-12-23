import Foundation
import Observation
import PeakerKit

// Import a history of tours (docs/history-import-plan.md): pick a source, read every tour with its numbers and the
// peaks it passed, review, and write one peak book entry per tour (with its track).

/// One tour found in a source, measured and matched to the installed peaks; its track waits in a temporary file. From
/// the photo library: the summits photographed on one day, without a track.
struct HistoryCandidate: Identifiable, Sendable {
    var id: String
    var name: String?
    var kind: ActivityKind
    var origin: String?
    var day: DayDate?
    var start: Date?
    var stats: TrackStats
    /// Peaks the track passes, highest first.
    var peaks: [PeakInfo]
    /// Huts and bivouacs right by the track, in its order.
    var huts: [HutInfo]
    var fingerprint: HistoryImport.Fingerprint
    /// Source keys of the activity and of copies dropped for it (`ImportLog.seen`).
    var keys: [String]
    var file: URL?
    var fileExtension: String
    /// The photos that tell of the climb, for one from the photo library.
    var photos: SummitPhotos.Outing?
    /// Already in the peak book (same day and peak, or same day and distance).
    var isKnown = false
    /// The peak book has another entry of that day.
    var hasEntryThatDay = false

    /// Picked unless already in the peak book, without a date (a planned route), or neither a summit nor a tour.
    /// From photos: only what is clear.
    var isPickedByDefault: Bool {
        if let photos { return photos.doubts.isEmpty && !isKnown && !hasEntryThatDay }
        return HistoryImport.isPickedByDefault(kind: kind, hasPeaks: !peaks.isEmpty, hasDate: day != nil, isKnown: isKnown)
    }

    /// Summits and tours; runs, rides and walks without a summit only with "Show all activities".
    var isShownByDefault: Bool { HistoryImport.isShownByDefault(kind: kind, hasPeaks: !peaks.isEmpty) }

    func title(language: String?) -> String {
        if !peaks.isEmpty {
            let names = peaks.prefix(2).map { $0.displayName(language: language) }
            return names.joined(separator: ", ") + (peaks.count > 2 ? " +\(peaks.count - 2)" : "")
        }
        return HistoryImport.meaningfulName(name) ?? name ?? kind.localizedSingularTitle
    }

    /// Measure and match off the main thread; the track goes to `folder`.
    /// - Parameter tiles: one loader for the whole import, so tours in the same area load the map heights once.
    nonisolated static func make(_ activity: Activity, original: OriginalFile?, packs: PackSnapshot, tiles: TileLoader,
                                 folder: URL) async throws -> HistoryCandidate {
        let track = activity.track
        var stats = TrackStats(track)
        if !track.hasElevations, let dem = await TrackImport.elevation(for: track, packs: packs, loader: tiles) {
            let heights: (GeoCoordinate) -> Double? = { dem($0) }
            stats = TrackStats(track, elevation: heights)
        }
        stats.profile = []  // not shown in the list; thousands of tours add up
        var peaks: [PeakInfo] = []
        // Also outside the downloaded countries: the worldwide peaks shipped with the app.
        if let b = track.bounds {
            let box = GeoBox(south: b.south - 0.002, north: b.north + 0.002, west: b.west - 0.003, east: b.east + 0.003)
            peaks = track.peaksPassed(PeakDatabase.peaks(in: packs.peakDatabases, boxes: [box], includeWorld: true))
        }
        // Closer than for a single track (where each hut can be switched off), and no restaurants: passing one says
        // little about stopping there.
        let huts = HutsAlongTrack.find(track, in: packs.peakDatabases, radius: 100, kinds: [.hut, .bivouac])
        let ext = original?.fileExtension ?? "gpx"
        // The ID is the temporary file's name: sources' own names may repeat (two picked folders with the same
        // layout, the same file picked twice).
        let id = UUID().uuidString
        let file = folder.appendingPathComponent(id + "." + ext)
        try (original?.data ?? GPXWriter.gpx(track, name: activity.name)).write(to: file)
        return HistoryCandidate(id: id, name: activity.name, kind: activity.kind, origin: activity.origin,
                                day: TrackStats.day(of: track), start: activity.start, stats: stats, peaks: peaks,
                                huts: huts, fingerprint: HistoryImport.Fingerprint(track), keys: [activity.source],
                                file: file, fileExtension: ext)
    }
}

extension HistoryCandidate {
    /// The summits photographed on one day. The kind of tour isn't known.
    nonisolated init(_ outing: SummitPhotos.Outing) {
        id = UUID().uuidString
        kind = .other
        day = outing.day
        start = outing.start
        stats = TrackStats(Track(segments: []))
        peaks = outing.peaks
        huts = []
        fingerprint = HistoryImport.Fingerprint(start: nil, length: 0, points: 0)  // like no other tour
        keys = outing.keys
        fileExtension = ""
        photos = outing
    }
}

@MainActor
@Observable
final class HistoryImporter {
    enum Phase { case start, scanning, review, importing, done }
    enum Source: String { case files, health, photos }

    private(set) var phase = Phase.start
    /// Newest first.
    private(set) var candidates: [HistoryCandidate] = []
    var selected: Set<String> = []
    private(set) var source = Source.files
    /// Files or workouts that couldn't be read, by why (`ScanCounts.failures`).
    private(set) var failures: [String: Int] = [:]
    var failed: Int { failures.values.reduce(0, +) }
    /// Picked tours that couldn't be written to the peak book.
    private(set) var notSaved = 0
    /// Photos of imported climbs that couldn't be loaded or stored.
    private(set) var photosNotSaved = 0
    /// Places left out as homes, and all photos looked at (`PhotoHistory.Result`).
    private(set) var homes = 0
    private(set) var photosRead = 0
    /// The user shared only some photos with Peaker.
    private(set) var seesSomePhotos = false
    /// Files without a track (indoor activities).
    private(set) var empty = 0
    /// Read in an earlier import and skipped.
    private(set) var skipped = 0
    private(set) var processed = 0
    private(set) var imported = 0
    private(set) var importTotal = 0
    private(set) var error: String?
    /// Skip what earlier imports read (`ImportLog`); off reads everything again.
    var skipsSeen = true
    /// Started by the automatic check for new Apple Health workouts, not by the user.
    let isAutomatic: Bool
    /// Called when reading ends (found tours to review, or nothing, or an error).
    @ObservationIgnored var onScanFinished: (@MainActor (HistoryImporter) -> Void)?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var known: [HistoryImport.Known] = []
    @ObservationIgnored private weak var record: TourImports?
    /// Apple Health's anchor after a complete read, stored once the user has reviewed what was found.
    @ObservationIgnored private var healthAnchor: Data?
    @ObservationIgnored private var scanCompleted = false
    /// Each importer its own folder: the automatic check may run next to an import the user started.
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("HistoryImport-\(UUID().uuidString)", isDirectory: true)

    /// A file opened in Peaker from another app (H-11), not picked in the import sheet.
    let isOpenedFile: Bool

    init(isAutomatic: Bool = false, isOpenedFile: Bool = false) {
        self.isAutomatic = isAutomatic
        self.isOpenedFile = isOpenedFile
    }

    func scanFiles(_ urls: [URL], app: AppModel) {
        source = .files
        let seen = skipsSeen ? app.imports.log.seen : []
        scan(app: app) { found in
            await HistoryFiles.scan(urls, skip: { seen.contains($0) }, found: found)
        }
    }

    func scanHealth(app: AppModel) {
        source = .health
        let seen = skipsSeen ? app.imports.log.seen : []
        let anchor = skipsSeen ? app.imports.log.healthAnchor : nil
        scan(app: app) { [self] found in
            let (counts, newAnchor) = try await HealthHistory.scan(after: anchor, skip: { seen.contains($0) }, found: found)
            await self.setHealthAnchor(newAnchor)
            return counts
        }
    }

    func scanPhotos(app: AppModel) {
        source = .photos
        let seen = skipsSeen ? app.imports.log.seen : []
        let packs = app.packs.snapshot()
        start(app: app) { [self] in
            let limited = try await PhotoHistory.authorize()
            let result = try await PhotoHistory.scan(packs: packs, skip: { seen.contains($0) })
            await self.add(result, limited: limited)
            return ScanCounts(skipped: result.skipped)
        }
    }

    private func add(_ result: PhotoHistory.Result, limited: Bool) {
        homes = result.homes
        photosRead = result.photos
        seesSomePhotos = limited
        for outing in result.outings { add(HistoryCandidate(outing)) }
    }

    private func setHealthAnchor(_ anchor: Data?) { healthAnchor = anchor }

    /// Remember every tour of this review (imported or left out) and, after a complete read of Apple Health, where
    /// it ended: the next import reads only what is new.
    /// - Parameter unsaved: IDs of picked tours that didn't get into the peak book: the next import offers them again.
    func finishReview(unsaved: Set<String> = []) {
        guard let record else { return }
        let reviewed = candidates.filter { !unsaved.contains($0.id) }
        record.update { log in
            log.record(keys: reviewed.flatMap(\.keys), newest: reviewed.compactMap(\.start).max(), source: source.rawValue)
            // Not past workouts that failed: the next import reads them again.
            if source == .health, scanCompleted, failed == 0, unsaved.isEmpty, let healthAnchor {
                log.healthAnchor = healthAnchor
            }
        }
        self.record = nil  // once
    }

    /// Stop reading and review what was found so far (or stop importing).
    func stop() {
        task?.cancel()
    }

    func cancel() {
        task?.cancel()
        try? FileManager.default.removeItem(at: folder)
    }

    func dismissError() { error = nil }

    /// Read tracks from `source`: each is measured and matched as it comes.
    private func scan(app: AppModel, source: @escaping @Sendable (@escaping FoundActivity) async throws -> ScanCounts) {
        let packs = app.packs.snapshot(), folder = folder, tiles = TileLoader()
        start(app: app) { [self] in
            try await source { activity, original in
                do {
                    let candidate = try await HistoryCandidate.make(activity, original: original, packs: packs,
                                                                    tiles: tiles, folder: folder)
                    await self.add(candidate)
                } catch {
                    await self.countFailure(error)
                }
            }
        }
    }

    /// Start afresh and `read` off the main thread; it adds what it finds.
    private func start(app: AppModel, read: @escaping @Sendable () async throws -> ScanCounts) {
        task?.cancel()
        candidates = []
        selected = []
        failures = [:]
        empty = 0
        skipped = 0
        homes = 0
        photosRead = 0
        error = nil
        healthAnchor = nil
        scanCompleted = false
        record = app.imports
        known = app.peakBook.entries.map { stored in
            HistoryImport.Known(date: stored.entry.date, peakIDs: Set(stored.peakIDs), distance: stored.entry.tour.distance,
                                sources: Set(stored.entry.importedFrom))
        }
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        phase = .scanning
        task = Task.detached(priority: .userInitiated) { [self] in
            do {
                let counts = try await read()
                await self.finishScan(counts)
            } catch {
                // "Stop and Review" can surface as an error (a cancelled Health query): show what was found.
                if Task.isCancelled {
                    await self.scanStopped()
                } else {
                    await self.fail(error.localizedDescription)
                }
            }
        }
    }

    private func add(_ candidate: HistoryCandidate) {
        var c = candidate
        c.isKnown = HistoryImport.isKnown(day: c.day, peakIDs: Set(c.peaks.map(\.id)), distance: c.stats.distance,
                                          sources: Set(c.keys), in: known)
        c.hasEntryThatDay = c.day != nil && known.contains { $0.date == c.day }
        // The same tour from two sources: keep the copy with more points.
        if let i = candidates.firstIndex(where: { $0.fingerprint.isSameTour(as: c.fingerprint) }) {
            guard c.fingerprint.points > candidates[i].fingerprint.points else {
                candidates[i].keys += c.keys
                if let file = c.file { try? FileManager.default.removeItem(at: file) }
                return
            }
            let old = candidates[i]
            selected.remove(old.id)
            if let file = old.file { try? FileManager.default.removeItem(at: file) }
            c.keys += old.keys
            candidates[i] = c
        } else {
            let at = candidates.firstIndex { ($0.start ?? .distantPast) < (c.start ?? .distantPast) } ?? candidates.endIndex
            candidates.insert(c, at: at)
        }
        // An opened file was chosen on purpose: picked unless it is in the peak book already.
        if c.isPickedByDefault || (isOpenedFile && !c.isKnown && c.day != nil) { selected.insert(c.id) }
    }

    private func countFailure(_ error: Error) {
        let reason = String(localized: "The track couldn't be stored for review: \(error.localizedDescription)")
        failures[reason, default: 0] += 1
    }

    private func finishScan(_ counts: ScanCounts) {
        guard phase == .scanning else { return }  // cancelled and closed meanwhile
        failures.merge(counts.failures, uniquingKeysWith: +)
        empty += counts.empty
        skipped += counts.skipped
        // "Stop and Review" leaves the rest unread: Apple Health's anchor would skip it next time.
        scanCompleted = !(task?.isCancelled ?? false)
        phase = .review
        // Nothing new: remember where Apple Health's read ended all the same.
        if candidates.isEmpty, scanCompleted { finishReview() }
        onScanFinished?(self)
    }

    /// Stopped by the user. Climbs are found in the photos only once all are read: back to the sources then.
    private func scanStopped() {
        if source == .photos, phase == .scanning { phase = .start } else { finishScan(ScanCounts()) }
    }

    private func fail(_ message: String) {
        guard phase == .scanning else { return }
        error = message
        phase = candidates.isEmpty ? .start : .review
        onScanFinished?(self)
    }

    // MARK: Writing entries

    /// - Parameters:
    ///   - attachesPhotos: climbs from the photo library get some of their photos.
    ///   - keepsLocation: those keep where they were taken.
    func importSelected(into book: PeakBook, language: String?, attachesPhotos: Bool, keepsLocation: Bool) {
        let chosen = candidates.filter { selected.contains($0.id) }
            .sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        importTotal = chosen.count
        processed = 0
        imported = 0
        phase = .importing
        notSaved = 0
        photosNotSaved = 0
        task = Task { [self] in
            // In batches: the peak book is redrawn once per batch, and the progress shows in between.
            var rest = chosen[...]
            var unsaved = Set(chosen.map(\.id))
            while !rest.isEmpty, !Task.isCancelled {
                let chunk = rest.prefix(attachesPhotos && source == .photos ? 3 : 20)  // photos take a while
                rest = rest.dropFirst(chunk.count)
                var photos: [String: [String]] = [:]
                if attachesPhotos {
                    for c in chunk where c.photos != nil && !isKnown(c) {
                        photos[c.id] = await storePhotos(of: c, in: book, language: language, keepsLocation: keepsLocation)
                    }
                    if Task.isCancelled {  // stopped while they were loading: no entry with only some of them
                        book.deletePhotosIfUnused(photos.values.flatMap(\.self))
                        break
                    }
                }
                book.batch {
                    for c in chunk {
                        // Again here: two picked tours may be the same one (and the book may have changed).
                        guard !isKnown(c) else {
                            unsaved.remove(c.id)
                            continue
                        }
                        do {
                            try save(c, photos: photos[c.id] ?? [], in: book, language: language)
                            known.append(HistoryImport.Known(date: c.day, peakIDs: Set(c.peaks.map(\.id)),
                                                             distance: c.stats.distance, sources: Set(c.keys)))
                            imported += 1
                            unsaved.remove(c.id)
                        } catch {
                            notSaved += 1
                            book.deletePhotosIfUnused(photos[c.id] ?? [])
                        }
                    }
                }
                processed += chunk.count
                await Task.yield()
            }
            finishReview(unsaved: unsaved)
            await book.reload()  // match the new entries' peaks properly
            try? FileManager.default.removeItem(at: folder)
            phase = .done
        }
    }

    private func isKnown(_ c: HistoryCandidate) -> Bool {
        HistoryImport.isKnown(day: c.day, peakIDs: Set(c.peaks.map(\.id)), distance: c.stats.distance,
                              sources: Set(c.keys), in: known)
    }

    /// Copy some of the climb's photos to the peak book; their paths, for the entry to link. One that can't be loaded
    /// (gone, or in iCloud without a connection) is counted and left out.
    private func storePhotos(of c: HistoryCandidate, in book: PeakBook, language: String?,
                             keepsLocation: Bool) async -> [String] {
        let peaks = c.peaks.map { PeakEntry.Peak($0, language: language) }
        let stem = String(PeakEntry(date: c.day, status: .summited, peaks: peaks).suggestedFileName.dropLast(3))
        var paths: [String] = []
        for shot in c.photos?.picks(limit: PhotoHistory.photosPerEntry) ?? [] {
            if Task.isCancelled { break }
            let path = await Task.detached(priority: .userInitiated) { () -> String? in
                guard let data = await PhotoHistory.imageData(id: shot.id) else { return nil }
                return try? book.savePhoto(data, stem: stem, keepsLocation: keepsLocation)
            }.value
            if let path { paths.append(path) } else { photosNotSaved += 1 }
        }
        return paths
    }

    /// - Parameter photos: paths of photos stored for it.
    private func save(_ c: HistoryCandidate, photos: [String], in book: PeakBook, language: String?) throws {
        let s = c.stats
        var tour = PeakEntry.Tour()
        tour.ascent = s.ascent
        tour.descent = s.descent
        tour.distance = s.distance > 0 ? (s.distance * 100).rounded() / 100 : nil
        tour.time = s.totalTime
        tour.movingTime = s.movingTime
        tour.huts = c.huts.map { PeakEntry.Peak($0, language: language) }
        let peaks = c.peaks.map { PeakEntry.Peak($0, language: language) }
        let ids = Set(c.peaks.map(\.id))
        let tags = c.kind.tag.map { [$0] } ?? []
        let heading = HistoryImport.meaningfulName(c.name) ?? (peaks.isEmpty ? (c.name ?? c.kind.localizedSingularTitle) : nil)
        let track = try c.file.map { try Data(contentsOf: $0) }

        // A wishlist entry for one of the peaks becomes this climb (as when marking a peak climbed).
        if let planned = book.latestEntries.first(where: { $0.entry.status == .planned && !ids.isDisjoint(with: $0.peakIDs) }) {
            var entry = planned.entry
            entry.status = .summited
            entry.date = c.day
            let had = Set(planned.peakIDs)
            entry.peaks += zip(c.peaks, peaks).filter { !had.contains($0.0.id) }.map(\.1)
            entry.tags += tags.filter { !entry.tags.contains($0) }
            var t = entry.tour
            if t.ascent == nil { t.ascent = tour.ascent }
            if t.descent == nil { t.descent = tour.descent }
            if t.distance == nil { t.distance = tour.distance }
            if t.time == nil { t.time = tour.time }
            if t.movingTime == nil { t.movingTime = tour.movingTime }
            let hutsBefore = t.huts
            t.huts += tour.huts.filter { hut in !hutsBefore.contains { $0.id == hut.id || $0.name == hut.name } }
            if t.track == nil, let track {
                t.track = try book.saveTrack(track, stem: String(entry.suggestedFileName.dropLast(3)),
                                             fileExtension: c.fileExtension)
            }
            entry.tour = t
            entry.importedFrom += c.keys.filter { !entry.importedFrom.contains($0) }
            if entry.title == nil, let heading { entry.body = "# \(heading)\n\n" + entry.body }
            entry.body = EntryPhotos.appending(photos, to: entry.body)
            try book.save(planned, as: entry)
        } else {
            var entry = PeakEntry(date: c.day, status: .summited, peaks: peaks, tags: tags, tour: tour,
                                  body: EntryPhotos.appending(photos, to: heading.map { "# \($0)\n" } ?? ""))
            if let track {
                entry.tour.track = try book.saveTrack(track, stem: String(entry.suggestedFileName.dropLast(3)),
                                                      fileExtension: c.fileExtension)
            }
            entry.importedFrom = c.keys
            try book.create(entry, resolvedIDs: c.peaks.map(\.id))
        }
    }
}
