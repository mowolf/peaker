import PeakerKit
import SwiftUI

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
    func finishReview() {
        guard let record else { return }
        let newest = candidates.compactMap(\.start).max()
        record.update { log in
            log.record(keys: candidates.flatMap(\.keys), newest: newest, source: source.rawValue)
            // Not past workouts that failed: the next import reads them again.
            if source == .health, scanCompleted, failed == 0, let healthAnchor { log.healthAnchor = healthAnchor }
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
                    await self.finishScan(ScanCounts())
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
        finishReview()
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
            while !rest.isEmpty, !Task.isCancelled {
                let chunk = rest.prefix(attachesPhotos && source == .photos ? 3 : 20)  // photos take a while
                rest = rest.dropFirst(chunk.count)
                var photos: [String: [String]] = [:]
                if attachesPhotos {
                    for c in chunk where c.photos != nil && !isKnown(c) {
                        photos[c.id] = await storePhotos(of: c, in: book, language: language, keepsLocation: keepsLocation)
                    }
                }
                book.batch {
                    for c in chunk {
                        // Again here: two picked tours may be the same one (and the book may have changed).
                        guard !isKnown(c) else { continue }
                        do {
                            try save(c, photos: photos[c.id] ?? [], in: book, language: language)
                            known.append(HistoryImport.Known(date: c.day, peakIDs: Set(c.peaks.map(\.id)),
                                                             distance: c.stats.distance, sources: Set(c.keys)))
                            imported += 1
                        } catch {
                            notSaved += 1
                            for path in photos[c.id] ?? [] { book.deletePhotoIfUnused(path) }
                        }
                    }
                }
                processed += chunk.count
                await Task.yield()
            }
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

// MARK: - Views

struct HistoryImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var importer: HistoryImporter
    @State private var pickingFiles = false

    /// - Parameter importer: one that already read something (the automatic check's new tours); nil starts afresh.
    init(importer: HistoryImporter? = nil) {
        _importer = State(initialValue: importer ?? HistoryImporter())
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(importer.isAutomatic ? "New Tours" : importer.isOpenedFile ? "Import Tour" : "Import History")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if importer.phase == .importing {
                            // Closing now would leave the entries written so far without saying how many.
                            Button("Stop", systemImage: "stop.fill") { importer.stop() }
                        } else {
                            Button(importer.phase == .done ? "Done" : importer.isAutomatic ? "Later" : "Cancel",
                                   systemImage: "xmark") {
                                importer.cancel()
                                dismiss()
                            }
                        }
                    }
                }
                .fileImporter(isPresented: $pickingFiles, allowedContentTypes: HistoryFiles.types,
                              allowsMultipleSelection: true) { result in
                    if case .success(let urls) = result, !urls.isEmpty { importer.scanFiles(urls, app: model) }
                }
                .alert("Couldn't read the history",
                       isPresented: Binding(get: { importer.error != nil }, set: { if !$0 { importer.dismissError() } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(importer.error ?? "")
                }
        }
        .interactiveDismissDisabled(importer.phase != .start && importer.phase != .done)
        // Reading thousands of workouts takes minutes; the screen stays on meanwhile (a locked iPhone pauses Apple
        // Health).
        .onChange(of: importer.phase, initial: true) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .scanning || phase == .importing
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder
    private var content: some View {
        switch importer.phase {
        case .start:
            HistorySourceList(importer: importer, pickFiles: { pickingFiles = true },
                              readHealth: { importer.scanHealth(app: model) },
                              readPhotos: { importer.scanPhotos(app: model) })
        case .scanning:
            HistoryScanProgress(importer: importer)
        case .review:
            HistoryReview(importer: importer)
        case .importing:
            VStack(spacing: 16) {
                ProgressView(value: Double(importer.processed), total: Double(max(1, importer.importTotal)))
                Text("Writing \(importer.processed) of \(importer.importTotal) tours…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(32)
        case .done:
            ContentUnavailableView {
                Label("^[\(importer.imported) tour](inflect: true) imported", systemImage: "checkmark.circle")
            } description: {
                if importer.notSaved > 0 {
                    Text("\(importer.notSaved) couldn't be saved.")
                } else if importer.source == .photos {
                    Text("They're in your peak book.")
                } else {
                    Text("They're in your peak book, with their tracks.")
                }
                if importer.photosNotSaved > 0 { Text("\(importer.photosNotSaved) photos couldn't be loaded.") }
            } actions: {
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .tint(.green)
            }
        }
    }
}

/// Where the history comes from, with how to get each service's data out.
private struct HistorySourceList: View {
    @Environment(AppModel.self) private var model
    @Bindable var importer: HistoryImporter
    let pickFiles: () -> Void
    let readHealth: () -> Void
    let readPhotos: () -> Void

    var body: some View {
        @Bindable var settings = model.settings
        let log = model.imports.log
        List {
            Section {
                Button(action: pickFiles) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Files, Folder or ZIP")
                            Text("GPX, FIT, TCX or KML; a Strava or Garmin export as it comes")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "folder") }
                }
                if HealthHistory.isAvailable {
                    Button(action: readHealth) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Apple Health")
                                Text("Workouts with a route, from your Apple Watch, iPhone or other apps")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "heart.text.square") }
                    }
                }
                Button(action: readPhotos) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Photo library")
                            Text("Summits you took photos on, from the photos' place, date and height. Nothing leaves your iPhone.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "photo.on.rectangle.angled") }
                }
            } footer: {
                Text("Every tour becomes a peak book entry with its track, ascent, distance and times, and the peaks it passes (in the countries you downloaded). Hikes and ski tours without a summit come in too. You review the list first; tours already in your peak book are left out.")
            }

            if !log.isEmpty {
                Section {
                    Toggle("Only new tours", isOn: $importer.skipsSeen)
                } footer: {
                    if let last = log.lastImport {
                        Text("Last import: \(last.formatted(date: .abbreviated, time: .shortened)). Tours you reviewed before (imported or not) are skipped, so reading is quick. Turn off to read everything again.")
                    }
                }
            }

            if HealthHistory.isAvailable {
                Section {
                    Toggle("Check Apple Health for new tours", isOn: $settings.autoImportHealth)
                        .onChange(of: settings.autoImportHealth) { _, on in
                            if on { Task { await model.imports.enableAutomatic(app: model) } }
                        }
                } footer: {
                    Text("When you open Peaker, it looks for new workouts with a route and shows what it would import, so you choose.")
                }
            }

            Section("From other apps") {
                HelpRow(title: "Strava", systemImage: "arrow.down.doc",
                        text: "On strava.com: Settings › My Account › Download or Delete Your Account › Request Your Archive. Save the ZIP from the email to Files and pick it here, as it is.")
                HelpRow(title: "komoot", systemImage: "map",
                        text: "komoot has no export of all tours. Connect komoot to Apple Health (Profile › Settings) and its recorded tours come in with Apple Health, or download single tours as GPX on komoot.com.")
                HelpRow(title: "Garmin Connect", systemImage: "applewatch",
                        text: "On garmin.com: Account › Data Management › Export Your Data. Pick the ZIP here; the activity files inside are found.")
                HelpRow(title: "Other apps", systemImage: "square.and.arrow.up",
                        text: "Export GPX files (most apps can, one tour at a time) into a folder in Files and pick the folder.")
            }
        }
    }
}

private struct HelpRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let text: LocalizedStringKey

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: systemImage) }
    }
}

private struct HistoryScanProgress: View {
    let importer: HistoryImporter

    var body: some View {
        let withSummit = importer.candidates.count(where: { !$0.peaks.isEmpty })
        VStack(spacing: 16) {
            ProgressView()
            Text("^[\(importer.candidates.count) tour](inflect: true) found, \(withSummit) with a summit")
                .font(.subheadline)
                .monospacedDigit()
            Group {
                if importer.source == .photos {
                    Text("Looking for photos taken on a summit.")
                } else {
                    Text("Reading the tracks and looking for the peaks they pass. A long history takes a few minutes.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            Button("Stop and Review") { importer.stop() }
                .buttonStyle(.glass)
        }
        .padding(32)
    }
}

private struct HistoryReview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Bindable var importer: HistoryImporter
    @State private var showsAll = false

    private var shown: [HistoryCandidate] {
        // An opened file always shows (a run without a summit too).
        showsAll || importer.isOpenedFile ? importer.candidates : importer.candidates.filter(\.isShownByDefault)
    }

    var body: some View {
        @Bindable var settings = model.settings
        let shown = self.shown
        let noDate = String(localized: "No date")
        let byYear = Dictionary(grouping: shown) { $0.day.map { String($0.year) } ?? noDate }
        let years = byYear.keys.sorted { a, b in a == noDate ? false : b == noDate ? true : a > b }
        List {
            Section {
                if importer.source == .photos {
                    Toggle("Add photos to the entries", isOn: $settings.attachesSummitPhotos)
                } else if !importer.isOpenedFile {
                    Toggle("Show all activities", isOn: $showsAll.animation())
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(summary)
                    // Why some couldn't be read, most frequent first.
                    let reasons = importer.failures.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                    ForEach(Array(reasons.prefix(5)), id: \.key) { item in
                        Text(verbatim: "\(item.value) × \(item.key)")
                    }
                }
            }
            ForEach(years, id: \.self) { year in
                Section(year) {
                    ForEach(byYear[year] ?? []) { c in
                        CandidateRow(candidate: c, isSelected: importer.selected.contains(c.id)) {
                            if importer.selected.contains(c.id) { importer.selected.remove(c.id) } else { importer.selected.insert(c.id) }
                        }
                    }
                }
            }
        }
        .overlay {
            if shown.isEmpty {
                ContentUnavailableView("No tours found", systemImage: "point.bottomleft.forward.to.point.topright.scurvepath",
                                       description: Text(emptyMessage))
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Select", systemImage: "checklist") {
                    Button("Select All Shown") { importer.selected.formUnion(shown.filter { !$0.isKnown }.map(\.id)) }
                    Button("Select None") { importer.selected.removeAll() }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            let count = importer.selected.count
            Button {
                if count == 0 {
                    // Nothing wanted: remember these as reviewed, so they aren't offered again.
                    importer.finishReview()
                    importer.cancel()
                    dismiss()
                } else {
                    importer.importSelected(into: model.peakBook, language: model.settings.peakLanguage,
                                            attachesPhotos: model.settings.attachesSummitPhotos,
                                            keepsLocation: model.settings.keepsPhotoLocations)
                }
            } label: {
                Group {
                    if count == 0 {
                        Text("Don't Import These")
                    } else {
                        Text("Import ^[\(count) Tour](inflect: true)")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            // The accent colour is white in dark mode: a prominent button needs its own colour, or its white label
            // disappears on a white button.
            .tint(count == 0 ? .gray : .green)
            .controlSize(.large)
            .disabled(importer.candidates.isEmpty)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    private var emptyMessage: String {
        if !showsAll && !importer.candidates.isEmpty {
            return String(localized: "No hikes or tours, and none of the activities passes a peak of the countries you downloaded.")
        }
        if importer.skipped > 0 {
            return String(localized: "Nothing new since your last import.")
        }
        if importer.source == .photos {
            return importer.seesSomePhotos
                ? String(localized: "Peaker can only see the photos you shared with it, and none was taken on a summit.")
                : String(localized: "None of your photos was taken within 100 m of a peak, or they have no place.")
        }
        if importer.source == .health {
            return String(localized: "Apple Health has no workouts with a route, or Peaker may not read them: Settings › Health › Data Access & Devices › Peaker.")
        }
        return String(localized: "There were no tracks in what you picked.")
    }

    private var summary: String {
        let all = importer.candidates
        if importer.source == .photos { return photoSummary }
        let withSummit = all.count(where: { !$0.peaks.isEmpty })
        var parts = [String(localized: "\(all.count) tours found") + ", " + String(localized: "\(withSummit) with a summit.")]
        let known = all.count(where: { $0.isKnown })
        if known > 0 { parts.append(String(localized: "\(known) are already in your peak book.")) }
        if importer.failed > 0 {
            parts.append(String(localized: "\(importer.failed) couldn't be read."))
            parts.append(String(localized: "The next import tries them again."))
        }
        if importer.empty > 0 { parts.append(String(localized: "\(importer.empty) had no track (indoor activities).")) }
        if importer.skipped > 0 { parts.append(String(localized: "\(importer.skipped) read before were skipped.")) }
        if model.packs.installed.isEmpty { parts.append(String(localized: "Download countries to find the peaks on your tours.")) }
        return parts.joined(separator: " ")
    }

    private var photoSummary: String {
        let all = importer.candidates
        var parts = [String(localized: "Climbs found: \(all.count), in \(importer.photosRead) photos.")]
        let known = all.count(where: { $0.isKnown })
        if known > 0 { parts.append(String(localized: "\(known) are already in your peak book.")) }
        if !all.isEmpty { parts.append(String(localized: "Climbs that aren't clear are listed, but not selected.")) }
        if importer.homes > 0 {
            parts.append(String(localized: "Peaks where you took photos day and night, such as near your home, were left out."))
        }
        if importer.skipped > 0 { parts.append(String(localized: "\(importer.skipped) read before were skipped.")) }
        if importer.seesSomePhotos { parts.append(String(localized: "Peaker can only see the photos you shared with it.")) }
        return parts.joined(separator: " ")
    }
}

private struct CandidateRow: View {
    @Environment(AppModel.self) private var model
    let candidate: HistoryCandidate
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        let settings = model.settings
        let c = candidate
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title(language: settings.peakLanguage))
                        .lineLimit(1)
                    Text(details)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let doubt {
                        Text(doubt).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 4)
                if let photo = c.photos?.picks(limit: 1).first {
                    LibraryPhotoThumbnail(id: photo.id)
                        .frame(width: 44, height: 44)
                        .clipShape(.rect(cornerRadius: 8))
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: c.kind.systemImage)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(c.kind.localizedSingularTitle)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var details: String {
        let settings = model.settings
        let c = candidate
        var parts: [String] = []
        if let noon = c.day?.noon { parts.append(noon.formatted(date: .abbreviated, time: .omitted)) }
        if let up = c.stats.ascent { parts.append("⬆️" + settings.ascent(up)) }
        if c.stats.distance > 0 { parts.append(settings.tourDistance(c.stats.distance)) }
        if let hut = c.huts.first {
            parts.append("🛖 " + hut.displayName(language: settings.peakLanguage) + (c.huts.count > 1 ? " +\(c.huts.count - 1)" : ""))
        }
        if let photos = c.photos { parts.append(String(localized: "\(photos.matches.count) photos")) }
        if c.isKnown { parts.append(String(localized: "in peak book")) } else if let origin = c.origin { parts.append(origin) }
        return parts.joined(separator: " · ")
    }

    /// Why a climb found in the photos isn't picked, the strongest reason first.
    private var doubt: String? {
        guard let photos = candidate.photos, !candidate.isKnown else { return nil }
        if candidate.hasEntryThatDay { return String(localized: "Your peak book has another entry from this day") }
        for doubt in SummitPhotos.Doubt.allCases where photos.doubts.contains(doubt) {
            switch doubt {
            case .often: return String(localized: "You took photos here on many days")
            case .lift: return String(localized: "There may be a lift or a road to the top")
            case .noHeight: return String(localized: "The photos have no height")
            case .onePhoto: return String(localized: "Only one photo")
            }
        }
        return nil
    }
}

extension ActivityKind {
    /// "Hike" in the user's language (the English name goes through the string catalog).
    var localizedSingularTitle: String { String(localized: String.LocalizationValue(singularTitle)) }
}
