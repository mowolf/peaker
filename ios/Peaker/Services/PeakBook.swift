import Foundation
import Observation
import PeakerKit
import UniformTypeIdentifiers

/// An entry file in the peak book folder.
struct StoredEntry: Identifiable, Sendable, Equatable {
    var fileName: String
    var entry: PeakEntry
    var modified: Date
    /// The installed peak each of `entry.peaks` refers to (same order; nil: not found, the snapshot is shown).
    var resolvedIDs: [String?]
    /// The file's text, for `PeakBookCache`; nil once changed in the app: read from the file at the next start.
    var text: String?

    var id: String { fileName }

    /// IDs to mark in the viewer: the resolved ID, else the ID written in the file.
    var peakIDs: [String] {
        zip(entry.peaks, resolvedIDs).compactMap { peak, resolved in resolved ?? peak.id }
    }
}

/// How a peak shows in the viewer.
enum PeakMark: Sendable { case climbed, wishlist }

/// The peak book: Markdown files in the app's Documents folder (Files › On My iPhone › Peaker).
///
/// With iCloud sync on, `PeakBookSync` keeps a copy of the folder in iCloud Drive in line with it; everything else
/// only knows this folder. The files are the only source of truth. This keeps them in memory, matched to the installed peaks, and
/// re-reads the folder at launch, when the app comes back to the foreground (files may have been edited in
/// the Files app) and when the installed peak data changes. Only new and changed files (by modification date) are
/// read and matched again, unless the peak data changed. Between launches `PeakBookCache` keeps what was read.
@MainActor
@Observable
final class PeakBook {
    /// Newest first; wishlist entries (no date) after the dated ones, by name.
    private(set) var entries: [StoredEntry] = []
    /// Peak ID → mark, for the viewer labels. Climbed wins over wishlist.
    private(set) var marks: [String: PeakMark] = [:]
    /// Changes whenever `marks` does (cheap to compare, for caches keyed on the marks).
    private(set) var marksVersion = 0
    private(set) var isLoaded = false
    /// Entry files in the folder that couldn't be read (damaged, or not downloaded from iCloud yet), by name. They
    /// are listed, their names stay taken, and no photo is deleted meanwhile: they may link to it.
    private(set) var unreadable: [String] = []

    let folder: URL
    /// The installed peak databases. An updated country keeps its file name, so the packs' version belongs to it.
    private struct Databases: Equatable {
        var urls: [URL] = []
        var version = 0
    }
    @ObservationIgnored private var databases = Databases()
    /// The databases `entries` were matched against; a reload with others matches every entry again.
    @ObservationIgnored private var matchedWith: Databases?
    /// Entries saved with edited peaks: matched properly at the next reload (their file didn't change since).
    @ObservationIgnored private var unmatched: Set<String> = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var runningReloads = 0
    @ObservationIgnored private var triedCache = false
    /// The list while `batch` runs: changes collect here and are published once at the end.
    @ObservationIgnored private var working: [StoredEntry]?

    init(folder: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]) {
        self.folder = folder
    }

    // MARK: - Loading

    /// Peak databases to match entries against (call when the installed packs change).
    /// - Parameter version: `PackStore.version`.
    func setDatabases(_ urls: [URL], version: Int) async {
        let new = Databases(urls: urls, version: version)
        guard new != databases || !isLoaded else { return }
        databases = new
        await reload()
    }

    /// Re-read the entry files and match them to peaks (off the main thread): files whose modification date is
    /// unchanged keep their entry and its matched peaks, as long as the peak databases are the same.
    func reload() async {
        // The first one must get through: again if a change (not a newer reload) got in between.
        for _ in 0..<5 {
            if await reloadOnce() || isLoaded || runningReloads > 0 { return }
        }
    }

    /// Reload until no change of the peak book got in between (which drops a reload): for files that a sync brought.
    func reloadAfterSync() async {
        for _ in 0..<5 {
            if await reloadOnce() { return }
        }
    }

    /// False: dropped, because of a newer reload or a change meanwhile.
    private func reloadOnce() async -> Bool {
        generation += 1
        runningReloads += 1
        defer { runningReloads -= 1 }
        let current = generation
        let folder = folder, databases = databases
        // The first time: what the last run of the app read shows at once, and is then checked like after any reload.
        if !triedCache, !isLoaded {
            triedCache = true
            let cached = await Task.detached(priority: .userInitiated) { Self.loadCache(databases: databases.urls) }.value
            guard current == generation else { return false }
            if let cached {
                matchedWith = databases
                apply(cached)
            }
        }
        let known: [String: StoredEntry] = matchedWith == databases
            ? Dictionary(entries.filter { !unmatched.contains($0.fileName) }.map { ($0.fileName, $0) },
                         uniquingKeysWith: { first, _ in first })
            : [:]
        let loaded = await Task.detached(priority: isLoaded ? .utility : .userInitiated) {
            Self.load(folder, known: known, databases: databases.urls)
        }.value
        guard current == generation else { return false }  // a newer reload or a write happened meanwhile
        matchedWith = databases
        unmatched = []
        apply(loaded.entries)
        if unreadable != loaded.unreadable { unreadable = loaded.unreadable }
        isLoaded = true
        if loaded.differs {
            Task.detached(priority: .utility) { Self.saveCache(loaded.entries, key: loaded.key) }
        }
        return true
    }

    /// The folder's entries: `known` ones whose file is unchanged as they are, the others read and matched. Files
    /// that can't be read are returned by name.
    /// `differs`: not just the `known` ones; `key`: the peak data they are matched with (`cacheKey`).
    nonisolated private static func load(_ folder: URL, known: [String: StoredEntry], databases: [URL])
        -> (entries: [StoredEntry], unreadable: [String], differs: Bool, key: String) {
        let fm = FileManager.default
        let key = cacheKey(databases)  // before matching: data that changes meanwhile makes the cache useless, not wrong
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                options: [.skipsHiddenFiles])) ?? []
        var kept: [StoredEntry] = []
        var read: [(name: String, text: String, modified: Date)] = []
        for url in urls where url.pathExtension.lowercased() == "md" {
            let name = url.lastPathComponent
            let modified = modificationDate(url) ?? .distantPast
            if let old = known[name], old.modified == modified {
                kept.append(old)
                continue
            }
            guard let data = try? Data(contentsOf: url) else { continue }
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            read.append((name, text, modified))
        }
        let entries = kept + resolve(read, databases: databases)
        let names = (try? entryFileNames(in: folder)) ?? Set(urls.map(\.lastPathComponent)).filter { $0.lowercased().hasSuffix(".md") }
        let unreadable = names.subtracting(entries.map(\.fileName)).sorted()
        return (entries, unreadable, !read.isEmpty || kept.count != known.count, key)
    }

    /// Names of all entry files in the folder, readable or not.
    nonisolated private static func entryFileNames(in folder: URL) throws -> Set<String> {
        PeakEntry.entryFileNames(in: try FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    /// Names a new or renamed entry can't have: every entry file in the folder (also ones that couldn't be read or
    /// came in since the last reload: writing would replace them) and the entries in memory.
    private func takenNames() throws -> Set<String> {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try Self.entryFileNames(in: folder).union(latestEntries.map(\.fileName))
    }

    nonisolated private static func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Match every entry's peaks to the installed databases: all IDs in one query per database, then the
    /// position fallback for the rest. On all cores: every entry asks each database for the peaks around its own.
    nonisolated private static func resolve(_ files: [(name: String, text: String, modified: Date)],
                                            databases: [URL]) -> [StoredEntry] {
        guard !files.isEmpty else { return [] }
        let read = concurrentMap(files) {
            StoredEntry(fileName: $0.name, entry: PeakEntry(markdown: $0.text), modified: $0.modified, resolvedIDs: [],
                        text: $0.text)
        }
        let ids = Set(read.flatMap { $0.entry.peaks.compactMap(\.id) })
        // The worldwide peaks resolve entries outside the downloaded countries; a pack's copy wins.
        let byID = PeakDatabase.peaks(ids: ids, in: databases, includeWorld: true)
        let world = PeakDatabase.world
        return concurrentMap(read) { stored in
            var stored = stored
            stored.resolvedIDs = resolve(stored.entry, byID: byID, databases: databases, world: world)
            return stored
        }
    }

    /// `transform` of every item, in order, on all cores.
    nonisolated private static func concurrentMap<T: Sendable, U: Sendable>(_ items: [T],
                                                                            _ transform: @Sendable (T) -> U) -> [U] {
        var out = [U?](repeating: nil, count: items.count)
        out.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer  // each iteration writes only its own element
            DispatchQueue.concurrentPerform(iterations: items.count) { buffer[$0] = transform(items[$0]) }
        }
        return out.compactMap { $0 }
    }

    /// The installed peak each of the entry's peaks refers to.
    nonisolated private static func resolve(_ entry: PeakEntry, byID: [String: PeakInfo], databases: [URL],
                                            world: WorldPeaks?) -> [String?] {
        entry.peaks.map { peak -> String? in
            guard let found = peak.resolve(byID: { byID[$0] }, near: { center, radius in
                let inPacks = PeakDatabase.peaks(near: center, radius: radius, in: databases)
                return inPacks.isEmpty ? world?.peaks(near: center, radius: radius) ?? [] : inPacks
            })
            else { return nil }
            // The copy the map and the viewer show: another pack may have the same summit under another ID
            // (see `PeakInfo.deduplicated`), and the marks must be on that one.
            let nearby = PeakDatabase.peaks(near: found.coordinate, radius: PeakInfo.duplicateRadius, in: databases)
            // Found in the world file while a pack has the same summit under another ID: the pack's copy.
            let copy = nearby.contains { $0.id == found.id } ? found
                : nearby.first { PeakInfo.deduplicated([$0, found]).count == 1 } ?? found
            return PeakInfo.deduplicated([copy] + nearby).first?.id ?? copy.id
        }
    }

    // MARK: - Cache

    private nonisolated static let cacheFile = URL.cachesDirectory.appendingPathComponent("PeakBook.cache")

    /// What the matches depend on: the app (how it matches, and its worldwide peaks) and each database file.
    nonisolated private static func cacheKey(_ databases: [URL]) -> String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let files = databases.map { url in
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            return "\(url.lastPathComponent) \(size) \(modified)"
        }
        return ([build] + files).joined(separator: "|")
    }

    nonisolated private static func loadCache(databases: [URL]) -> [StoredEntry]? {
        guard let data = try? Data(contentsOf: cacheFile),
              let cache = PeakBookCache(data: data, key: cacheKey(databases)) else { return nil }
        return concurrentMap(cache.files) {
            StoredEntry(fileName: $0.name, entry: PeakEntry(markdown: $0.text), modified: $0.modified,
                        resolvedIDs: $0.resolvedIDs, text: $0.text)
        }
    }

    nonisolated private static func saveCache(_ entries: [StoredEntry], key: String) {
        let files = entries.compactMap { stored in
            stored.text.map {
                PeakBookCache.File(name: stored.fileName, modified: stored.modified, text: $0, resolvedIDs: stored.resolvedIDs)
            }
        }
        guard let data = try? PeakBookCache(key: key, files: files).encoded() else { return }
        try? data.write(to: cacheFile, options: .atomic)
    }

    private func apply(_ loaded: [StoredEntry]) {
        let sorted = loaded.sorted(by: Self.order)
        if sorted != entries { entries = sorted }
        var marks: [String: PeakMark] = [:]
        for stored in entries {
            for id in stored.peakIDs {
                switch stored.entry.status {
                case .summited: marks[id] = .climbed
                case .planned where marks[id] == nil: marks[id] = .wishlist
                default: break
                }
            }
        }
        if marks != self.marks {
            self.marks = marks
            marksVersion += 1
        }
    }

    private static func order(_ a: StoredEntry, _ b: StoredEntry) -> Bool {
        switch (a.entry.date, b.entry.date) {
        case let (x?, y?) where x != y: return x > y
        case (.some, nil): return true
        case (nil, .some): return false
        default: return a.fileName.localizedStandardCompare(b.fileName) == .orderedAscending
        }
    }

    // MARK: - Queries

    /// Files renamed since the app started, old name to new: pages that are open refer to an entry by its file.
    @ObservationIgnored private var renames: [String: String] = [:]

    /// The entry in a file, also after the file was renamed with the entry.
    func entry(named fileName: String) -> StoredEntry? {
        if let stored = entries.first(where: { $0.fileName == fileName }) { return stored }
        var name = fileName
        while let next = renames[name] { name = next }
        return name == fileName ? nil : entries.first { $0.fileName == name }
    }

    /// Entries that mention this peak, newest first.
    func entries(forPeak id: String) -> [StoredEntry] {
        entries.filter { $0.peakIDs.contains(id) }
    }

    func mark(of peakID: String) -> PeakMark? { marks[peakID] }

    /// `entries` with the changes of a running `batch` (which `entries` shows only once it ends).
    var latestEntries: [StoredEntry] { working ?? entries }

    /// Everyone named as a companion, most frequent first (see `Companions.known`).
    var knownCompanions: [String] { Companions.known(in: entries.map(\.entry.companions)) }

    /// Tags used before, most frequent first (same rules as companions).
    var knownTags: [String] { EntryTags.known(in: entries.map(\.entry.tags)) }


    // MARK: - Changes

    /// Record a climb, on `day` or without a date (the user picks it later). A wishlist entry for the peak becomes
    /// the climb (its notes start the story, the file gets the date in its name once there is one); a climb of the
    /// same peak on the same day (or a second one without a date) is not duplicated.
    @discardableResult
    func markClimbed(_ peak: PeakInfo, on day: DayDate?, language: String?) throws -> StoredEntry {
        let mine = entries(forPeak: peak.id)
        if let existing = mine.first(where: { $0.entry.status == .summited && $0.entry.date == day }) {
            return existing
        }
        if let planned = mine.first(where: { $0.entry.status == .planned }) {
            var entry = planned.entry
            entry.status = .summited
            entry.date = day
            return try save(planned, as: entry)
        }
        let entry = PeakEntry(date: day, status: .summited, peaks: [PeakEntry.Peak(peak, language: language)])
        return try create(entry, resolvedIDs: [peak.id])
    }

    /// Put a peak on the wishlist (once).
    @discardableResult
    func addToWishlist(_ peak: PeakInfo, language: String?) throws -> StoredEntry {
        if let planned = entries(forPeak: peak.id).first(where: { $0.entry.status == .planned }) { return planned }
        let entry = PeakEntry(date: nil, status: .planned, peaks: [PeakEntry.Peak(peak, language: language)])
        return try create(entry, resolvedIDs: [peak.id])
    }

    /// Write a new entry file.
    @discardableResult
    func create(_ entry: PeakEntry, resolvedIDs: [String?]) throws -> StoredEntry {
        let name = PeakEntry.uniqueFileName(entry.suggestedFileName, existing: try takenNames())
        try write(entry, to: name)
        renames[name] = nil
        let stored = StoredEntry(fileName: name, entry: entry, modified: fileDate(name), resolvedIDs: resolvedIDs)
        changed { $0.append(stored) }
        return stored
    }

    /// Save changes to an entry. A file that still has the name the app gave it is renamed when that name
    /// changes (e.g. a wishlist entry gets its date); names chosen by the user are kept. The editor saves with
    /// `rename: false` while open (the entry keeps its identity) and renames when it closes.
    /// - Parameter namedAfter: the entry as it was when the file got its name (the editor passes the entry as
    ///   opened, since its earlier saves already changed `stored.entry`).
    @discardableResult
    func save(_ stored: StoredEntry, as entry: PeakEntry, rename: Bool = true,
              namedAfter: PeakEntry? = nil) throws -> StoredEntry {
        try keepChangedVersion(of: stored)
        var name = stored.fileName
        if rename, (namedAfter ?? stored.entry).hasAutomaticName(stored.fileName), !entry.hasAutomaticName(stored.fileName) {
            let others = try takenNames().subtracting([stored.fileName])
            name = PeakEntry.uniqueFileName(entry.suggestedFileName, existing: others)
        }
        try write(entry, to: name)
        if name != stored.fileName {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(stored.fileName))
            renames[stored.fileName] = name
        }
        renames[name] = nil  // this name is in use: also keeps the chain from running in circles
        // Peaks edited: the IDs as written (peaks picked from the database carry their current ID); matched
        // properly again on the next reload.
        let peaksEdited = entry.peaks != stored.entry.peaks
        let resolved = peaksEdited ? entry.peaks.map(\.id) : stored.resolvedIDs
        if peaksEdited || unmatched.contains(stored.fileName) {
            unmatched.remove(stored.fileName)
            unmatched.insert(name)
        }
        let updated = StoredEntry(fileName: name, entry: entry, modified: fileDate(name), resolvedIDs: resolved)
        changed { list in
            list.removeAll { $0.fileName == stored.fileName }
            list.append(updated)
        }
        // Track removed or replaced: its file goes too, unless another entry has it (as for photos).
        if let old = stored.entry.tour.track, old != entry.tour.track { deleteTrackIfUnused(old) }
        return updated
    }

    /// The entry's file was changed since `stored` was read (by a sync or in the Files app, while the entry was open in
    /// the editor): saving would replace that version, so it becomes a copy, like any conflict (B-15).
    private func keepChangedVersion(of stored: StoredEntry) throws {
        let url = folder.appendingPathComponent(stored.fileName)
        guard let modified = Self.modificationDate(url), modified != stored.modified,
              let data = try? Data(contentsOf: url) else { return }
        let entry = PeakEntry(markdown: String(decoding: data, as: UTF8.self))
        guard entry != stored.entry else { return }
        let name = PeakEntry.uniqueFileName(CloudSync.conflictName(for: stored.fileName, modified: modified),
                                            existing: try takenNames())
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        unmatched.insert(name)
        let copy = StoredEntry(fileName: name, entry: entry, modified: fileDate(name), resolvedIDs: entry.peaks.map(\.id))
        changed { $0.append(copy) }
    }

    /// Whether this is the older version of an entry that was changed on two devices, with the newer one still there.
    func isConflictCopy(_ stored: StoredEntry) -> Bool {
        guard let original = CloudSync.original(of: stored.fileName) else { return false }
        return entries.contains { $0.fileName == original }
    }

    /// Delete an entry file, with its photos and track (those no other entry links to).
    func delete(_ stored: StoredEntry) throws {
        let url = folder.appendingPathComponent(stored.fileName)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        let photos = EntryPhotos.paths(in: stored.entry.body)
        unmatched.remove(stored.fileName)
        changed { $0.removeAll { $0.fileName == stored.fileName } }
        deletePhotosIfUnused(photos)
        if let track = stored.entry.tour.track { deleteTrackIfUnused(track) }
    }

    // MARK: - Tracks

    /// Folder for GPX/KML tracks, next to the entries (shown in the Files app, backed up with them).
    static let tracksFolder = PeakEntry.tracksFolder

    /// Delete a track file of the Tracks folder that no entry uses. Kept, like photos, while an entry file isn't loaded.
    private func deleteTrackIfUnused(_ path: String) {
        guard hasLoadedEveryEntry, PeakEntry.isUnusedTrack(path, in: latestEntries.map(\.entry)) else { return }
        try? FileManager.default.removeItem(at: trackURL(path))
    }

    /// Store a copy of a track file as "Tracks/<stem>.<ext>" (numbered if taken); returns the path relative to the
    /// peak book folder, as the entry's `track:` key holds it.
    func saveTrack(_ data: Data, stem: String, fileExtension: String) throws -> String {
        let dir = folder.appendingPathComponent(Self.tracksFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = fileExtension.isEmpty ? "gpx" : fileExtension.lowercased()
        var name = "\(stem).\(ext)"
        var n = 2
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) {
            name = "\(stem) \(n).\(ext)"
            n += 1
        }
        try data.write(to: dir.appendingPathComponent(name), options: .atomic)
        return "\(Self.tracksFolder)/\(name)"
    }

    /// File of an entry's `track:` path (relative to the peak book folder; absolute paths are taken as they are).
    func trackURL(_ path: String) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
    }

    // MARK: - Photos

    /// Store a photo as "Photos/<stem>.heic" (numbered if taken): scaled down to `PhotoEncoder.maxPixels`, with its
    /// location only if asked. Returns the path relative to the peak book folder, as the entry's Markdown links it.
    nonisolated func savePhoto(_ data: Data, stem: String, keepsLocation: Bool) throws -> String {
        let encoded = try PhotoEncoder.encode(data, keepsLocation: keepsLocation)
        let dir = folder.appendingPathComponent(EntryPhotos.folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        let name = EntryPhotos.uniqueFileName(stem: stem, fileExtension: encoded.fileExtension, existing: existing)
        // The name is free (checked above); .withoutOverwriting can't be combined with .atomic (it raises).
        try encoded.data.write(to: dir.appendingPathComponent(name), options: .atomic)
        return "\(EntryPhotos.folder)/\(name)"
    }

    /// File of a photo linked from an entry (relative to the peak book folder; absolute paths as they are), or the URL
    /// `EntryMedia` knows a photo in the photo library by.
    nonisolated func photoURL(_ path: String) -> URL {
        if let url = EntryPhotos.LibraryPhoto(path: path)?.url { return url }
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
    }

    /// Delete photo files of the Photos folder that no entry links to. All are kept while the folder has an entry
    /// file that isn't loaded (unreadable, or new since the last reload): it may link to them.
    func deletePhotosIfUnused(_ paths: [String]) {
        guard !paths.isEmpty, hasLoadedEveryEntry else { return }
        let linked = Set(latestEntries.flatMap { EntryPhotos.paths(in: $0.entry.body) })
        for path in paths where path.hasPrefix(EntryPhotos.folder + "/") && !path.contains("..") && !linked.contains(path) {
            try? FileManager.default.removeItem(at: photoURL(path))
        }
    }

    /// Every entry file in the folder is loaded: none unreadable, none new since the last reload.
    private var hasLoadedEveryEntry: Bool {
        guard isLoaded, unreadable.isEmpty, let files = try? Self.entryFileNames(in: folder) else { return false }
        return files.isSubset(of: latestEntries.map(\.fileName))
    }

    /// A photo in the Photos folder that no entry mentions.
    struct UnusedPhoto: Identifiable, Sendable, Hashable {
        /// Relative to the peak book folder ("Photos/a.heic").
        var path: String
        var bytes: Int
        var date: Date
        var id: String { path }
    }

    /// Photos no entry mentions (I-5), newest first: left behind when an entry was edited or deleted in the Files app.
    /// Without those of the last day: an editor still open may be about to link them. Nil while an entry file can't
    /// be read (or iCloud hasn't downloaded it): it may use any of them.
    func unusedPhotos() async -> [UnusedPhoto]? {
        await reload()
        guard hasLoadedEveryEntry else { return nil }
        let folder = folder
        return await Task.detached(priority: .userInitiated) { Self.unusedPhotos(in: folder) }.value
    }

    nonisolated private static func unusedPhotos(in folder: URL) -> [UnusedPhoto]? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentTypeKey, .fileSizeKey, .contentModificationDateKey,
                                         .creationDateKey, .addedToDirectoryDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder.appendingPathComponent(EntryPhotos.folder, isDirectory: true),
            includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        let yesterday = Date(timeIntervalSinceNow: -24 * 3600)
        var photos: [String: UnusedPhoto] = [:]
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.contentType?.conforms(to: .image) == true else { continue }
            let dates = [values.contentModificationDate, values.creationDate, values.addedToDirectoryDate].compactMap(\.self)
            guard let newest = dates.max(), newest < yesterday else { continue }
            let name = url.lastPathComponent
            photos[name] = UnusedPhoto(path: "\(EntryPhotos.folder)/\(name)", bytes: values.fileSize ?? 0,
                                       date: values.contentModificationDate ?? newest)
        }
        guard !photos.isEmpty else { return [] }
        // The files as they are, not the entries read from them: a photo may be mentioned anywhere in them.
        guard let names = try? entryFileNames(in: folder) else { return nil }
        var texts: [String] = []
        for name in names {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
            texts.append(String(decoding: data, as: UTF8.self))
        }
        return EntryPhotos.unused(files: Array(photos.keys), texts: texts)
            .compactMap { photos[$0] }
            .sorted { $0.date > $1.date }
    }

    /// Delete photos the user picked from `unusedPhotos()`, checked once more. Returns those still unused.
    func deleteUnusedPhotos(_ paths: Set<String>) async -> [UnusedPhoto]? {
        guard let unused = await unusedPhotos() else { return nil }
        deletePhotosIfUnused(unused.map(\.path).filter(paths.contains))
        return unused.filter { FileManager.default.fileExists(atPath: photoURL($0.path).path) }
    }

    /// Modification date of an entry file just written, as the next reload reads it (so it isn't read again).
    private func fileDate(_ name: String) -> Date {
        Self.modificationDate(folder.appendingPathComponent(name)) ?? Date()
    }

    private func write(_ entry: PeakEntry, to name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(entry.markdown().utf8).write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    /// Make many changes, published together at the end: an import of hundreds of entries would otherwise re-sort
    /// and redraw the peak book for every one. Inside, read `latestEntries`, not `entries`.
    func batch<T>(_ body: () throws -> T) rethrows -> T {
        let outermost = working == nil
        if outermost { working = entries }
        defer {
            if outermost, let list = working {
                working = nil
                generation += 1
                apply(list)
            }
        }
        return try body()
    }

    /// Apply an in-memory change; a reload still running would overwrite it with older data, so it is dropped.
    private func changed(_ change: (inout [StoredEntry]) -> Void) {
        generation += 1
        if working != nil {
            change(&working!)
            return
        }
        var list = entries
        change(&list)
        apply(list)
    }
}
