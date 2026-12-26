import Foundation
import Observation
import PeakerKit
import UIKit

struct InstalledPack: Codable, Hashable, Identifiable {
    var code: String
    var name: String
    var builtAt: String
    var tiles: [String]
    /// File name of the peak DB in the packs' peaks directory.
    var peaksFile: String
    var bytes: Int
    var peakCount: Int
    /// High-detail (30 m) tiles of the pack, if it has them. `tiles` are the 90 m ones.
    var tiles30: [String]?
    /// Land cover tiles (~93 m, and ~37 m where the pack has 30 m tiles); nil for packs built before land cover.
    var landCover: [String]?
    var landCover30: [String]?
    var id: String { code }

    /// Tile names per store key ("90", "30", and the land cover levels "lc90", "lc30").
    var tilesByResolution: [String: Set<String>] {
        var out: [String: Set<String>] = ["90": Set(tiles)]
        if let tiles30, !tiles30.isEmpty { out["30"] = Set(tiles30) }
        if let landCover, !landCover.isEmpty { out["lc90"] = Set(landCover) }
        if let landCover30, !landCover30.isEmpty { out["lc30"] = Set(landCover30) }
        return out
    }
}

/// Everything the background horizon computation needs, captured on the main actor.
struct PackSnapshot: Sendable {
    var tileFiles: [TileID: URL]
    /// High-detail 30 m tiles; used for the terrain near the viewer.
    var tileFiles30: [TileID: URL]
    /// Land cover (~93 m; ~37 m in the mountains) for the map's colours.
    var landCoverFiles: [TileID: URL] = [:]
    var landCoverFiles30: [TileID: URL] = [:]
    var peakDatabases: [URL]
    var landTiles: LandTiles?
}

struct DownloadState: Equatable {
    var bytesDone: Int = 0
    var bytesTotal: Int = 0
    var error: String?
    /// False: Wi-Fi only (the download waits while there is none).
    var allowsMobileData = true
    var fraction: Double { bytesTotal > 0 ? Double(bytesDone) / Double(bytesTotal) : 0 }
}

/// Offline packs: downloaded countries, the catalog, and downloads.
///
/// Downloaded tiles live in one shared store (`tiles/<resolution>/<name>.pkt`, land cover in
/// `tiles/lc<level>/<name>.pkl`), used by every pack that lists them. `TileLedger` decides what may be deleted: a tile stays while an installed pack or a running
/// download needs it. Files nobody uses (e.g. from a cancelled download) are removed at launch.
@MainActor
@Observable
final class PackStore {
    /// Data server root (contains `v1/`), from Info.plist `PeakerDataURL`.
    let baseURL: URL?
    private(set) var installed: [InstalledPack] = []
    private(set) var catalog: Catalog?
    private(set) var catalogError: String?
    private(set) var isLoadingCatalog = false
    /// When the catalog was last fetched (its saved copy's date at launch).
    private(set) var lastCatalogCheck: Date?
    /// Countries being updated by `installUpdates` (not started by the user).
    private(set) var automaticUpdates: Set<String> = []
    private(set) var downloads: [String: DownloadState] = [:]
    /// Bumped whenever installed data changes, so the viewer knows to recompute.
    private(set) var version = 0

    /// Tiles each running download needs (by pack code), so removing another pack can't delete them.
    @ObservationIgnored private var reserved: [String: [String: Set<String>]] = [:]
    /// SHA-256 of every stored tile file, per resolution: tells an outdated tile from a current one.
    @ObservationIgnored private var tileChecksums: [String: [String: String]] = [:]
    /// Running downloads by pack code, so they can be cancelled.
    @ObservationIgnored private var downloadTasks: [String: Task<Void, Never>] = [:]
    /// Downloads not finished yet (pack code → mobile data allowed), saved so they continue after iOS ended
    /// the app in the background.
    @ObservationIgnored private var pending: [String: Bool] = [:]
    /// Free space to leave on the device after a download (bytes).
    private static let spaceReserve = 300 * 1024 * 1024

    /// Store keys: elevation resolutions and land cover levels (see `PackDownloader.fileName`).
    private static let resolutions = ["90", "30", "lc90", "lc30"]
    private let root: URL
    private func tilesDir(_ resolution: String) -> URL {
        root.appendingPathComponent("tiles/\(resolution)", isDirectory: true)
    }
    private var peaksDir: URL { root.appendingPathComponent("peaks", isDirectory: true) }
    private var installedFile: URL { root.appendingPathComponent("installed.json") }
    private var catalogFile: URL { root.appendingPathComponent("catalog.json") }
    private var checksumsFile: URL { root.appendingPathComponent("tile-checksums.json") }
    private var pendingFile: URL { root.appendingPathComponent("pending-downloads.json") }

    init() {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "PeakerDataURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        baseURL = raw.isEmpty || raw.hasPrefix("$(") ? nil : URL(string: raw)

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = support.appendingPathComponent("Packs", isDirectory: true)
        for resolution in Self.resolutions {
            try? FileManager.default.createDirectory(at: tilesDir(resolution), withIntermediateDirectories: true)
        }
        try? FileManager.default.createDirectory(at: peaksDir, withIntermediateDirectories: true)
        // Re-downloadable data: keep it out of iCloud backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var rootURL = root
        try? rootURL.setResourceValues(values)

        // An unreadable list must not look like "nothing installed": the cleanup below would then delete every
        // downloaded tile. Without a readable list, keep all files.
        var installedListReadable = true
        if FileManager.default.fileExists(atPath: installedFile.path) {
            if let data = try? Data(contentsOf: installedFile),
               let list = try? JSONDecoder().decode([InstalledPack].self, from: data) {
                installed = list
            } else {
                installedListReadable = false
            }
        }
        if let data = try? Data(contentsOf: catalogFile) {
            catalog = try? Catalog.decode(data)
            lastCatalogCheck = (try? catalogFile.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
        }
        if let data = try? Data(contentsOf: checksumsFile),
           let sums = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            tileChecksums = sums
        }
        if let data = try? Data(contentsOf: pendingFile),
           let list = try? JSONDecoder().decode([String: Bool].self, from: data) {
            pending = list
        }
        // An interrupted download's tiles aren't reserved yet: clean up after it finished (`finishInstall`).
        // Not during the start, which needs the main thread; and not while a download started meanwhile.
        if installedListReadable && pending.isEmpty {
            Task {
                try? await Task.sleep(for: .seconds(10))
                if pending.isEmpty { removeUnusedTiles() }
            }
        }
        resumePendingInstalls()
    }

    /// Continue downloads that were running when the app was last ended (transfers handed to the system may
    /// even have finished meanwhile; those files are found on disk and not fetched again).
    private func resumePendingInstalls() {
        BackgroundDownloader.reconnect()
        for (code, allowsMobileData) in pending {
            if let entry = catalog?.countries.first(where: { $0.code == code }),
               !isDownloaded(code) || hasUpdate(code) {
                startInstall(entry, allowsMobileData: allowsMobileData, resumes: true)
            } else {
                pending[code] = nil
            }
        }
        savePending()
    }

    // MARK: - Lookup

    /// The last snapshot and the `version` it was made for: the map asks for one many times a second while it
    /// moves, and parsing every installed tile name each time would cost more than the rest of a map update.
    @ObservationIgnored private var cachedSnapshot: (version: Int, snapshot: PackSnapshot)?

    func snapshot() -> PackSnapshot {
        if let cachedSnapshot, cachedSnapshot.version == version { return cachedSnapshot.snapshot }
        let snapshot = makeSnapshot()
        cachedSnapshot = (version, snapshot)
        return snapshot
    }

    private func makeSnapshot() -> PackSnapshot {
        var files: [TileID: URL] = [:]
        var files30: [TileID: URL] = [:]
        var cover: [TileID: URL] = [:]
        var cover30: [TileID: URL] = [:]
        var dbs: [URL] = []
        func add(_ names: [String]?, _ resolution: String, to out: inout [TileID: URL]) {
            for name in names ?? [] {
                if let id = TileID(name: name) {
                    out[id] = tilesDir(resolution).appendingPathComponent(PackDownloader.fileName(name, resolution))
                }
            }
        }
        for pack in installed {
            add(pack.tiles, "90", to: &files)
            add(pack.tiles30, "30", to: &files30)
            add(pack.landCover, "lc90", to: &cover)
            add(pack.landCover30, "lc30", to: &cover30)
            dbs.append(peaksDir.appendingPathComponent(pack.peaksFile))
        }
        return PackSnapshot(tileFiles: files, tileFiles30: files30, landCoverFiles: cover, landCoverFiles30: cover30,
                            peakDatabases: dbs, landTiles: catalog?.landTiles())
    }

    func isDownloaded(_ code: String) -> Bool { installed.contains { $0.code == code } }

    /// Land cover tile names of the installed packs, remade when `version` changes.
    @ObservationIgnored private var landCoverNames: (version: Int, names: Set<String>)?

    /// An installed pack has land cover for the tile containing `c`.
    func hasLandCover(at c: GeoCoordinate) -> Bool {
        if landCoverNames?.version != version {
            landCoverNames = (version, Set(installed.flatMap { $0.landCover ?? [] }))
        }
        return landCoverNames?.names.contains(TileID.containing(latitude: c.latitude, longitude: c.longitude).name) == true
    }

    /// The catalog has a newer build of this installed country (new peaks, huts; tiles rarely change).
    /// Updating downloads only what changed (`startInstall` skips tiles already in place).
    func hasUpdate(_ code: String) -> Bool {
        guard let pack = installed.first(where: { $0.code == code }),
              let entry = catalog?.countries.first(where: { $0.code == code }) else { return false }
        return entry.builtAt > pack.builtAt  // ISO 8601 UTC: text order is time order
    }

    var updatesAvailable: [Catalog.CountryEntry] {
        (catalog?.countries ?? []).filter { hasUpdate($0.code) }
    }

    var downloadedBytes: Int { installed.reduce(0) { $0 + $1.bytes } }

    /// Countries to suggest for a viewpoint that aren't downloaded yet: the one it's in, and up to four
    /// others within the view distance (see `CountrySuggestions`).
    func suggestions(at c: GeoCoordinate, countryCode: String?, viewDistance: Double) -> CountrySuggestions.Result {
        var result = CountrySuggestions.suggest(at: c, countryCode: countryCode, in: catalog?.countries ?? [],
                                                viewDistance: viewDistance, maxNearby: .max)
        if let here = result.here, isDownloaded(here.code) { result.here = nil }
        result.nearby = Array(result.nearby.filter { !isDownloaded($0.code) }.prefix(4))
        return result
    }

    // MARK: - Catalog

    func refreshCatalog() async {
        guard let baseURL else {
            catalogError = PackError.noServer.localizedDescription
            return
        }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        do {
            let data = try await PackDownloader.fetch(baseURL.appendingPathComponent("v1/catalog.json"))
            let fresh = try Catalog.decode(data)
            let oldLand: [String: String]? = catalog?.landTiles
            catalog = fresh
            catalogError = nil
            lastCatalogCheck = Date()
            try? data.write(to: catalogFile, options: .atomic)
            // Only the land tiles affect the terrain (sea vs. missing data): recompute only if they changed,
            // not on every launch.
            if oldLand != fresh.landTiles { version += 1 }
        } catch {
            catalogError = error.localizedDescription
        }
    }

    /// Fetch the catalog again when the last check is older than `maxAge` (or failed).
    func refreshCatalogIfStale(maxAge: TimeInterval = 6 * 3600) async {
        guard !isLoadingCatalog else { return }
        if let lastCatalogCheck, catalogError == nil, Date().timeIntervalSince(lastCatalogCheck) < maxAge { return }
        await refreshCatalog()
    }

    /// Start updating every installed country the catalog has newer data for (O-7), over Wi-Fi only: a download
    /// that would need mobile data waits for Wi-Fi. Only what changed is downloaded (`startInstall`).
    func installUpdates() {
        for entry in updatesAvailable where downloads[entry.code] == nil && downloadTasks[entry.code] == nil {
            automaticUpdates.insert(entry.code)
            startInstall(entry, allowsMobileData: false)
        }
    }

    // MARK: - Tile bookkeeping

    /// Which downloaded pack owns which tiles, plus the tiles running downloads need.
    private var ledger: TileLedger {
        var ledger = TileLedger()
        for pack in installed {
            ledger.installed[pack.code] = pack.tilesByResolution
        }
        ledger.reserved = reserved
        return ledger
    }

    private func deleteTiles(_ tiles: [String: Set<String>]) {
        for (resolution, names) in tiles {
            for name in names {
                try? FileManager.default.removeItem(
                    at: tilesDir(resolution).appendingPathComponent(PackDownloader.fileName(name, resolution)))
                tileChecksums[resolution]?[name] = nil
            }
        }
    }

    /// Delete tile files no installed pack or running download uses (left by an interrupted download, or by
    /// a pack whose new version dropped tiles).
    private func removeUnusedTiles() {
        var onDisk: [String: Set<String>] = [:]
        for resolution in Self.resolutions {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: tilesDir(resolution).path)) ?? []
            let ext = PackDownloader.fileExtension(resolution)
            let names = Set(files.filter { $0.hasSuffix(ext) }.map { String($0.dropLast(ext.count)) })
            onDisk[resolution] = names
            // Forget checksums of files that are gone.
            tileChecksums[resolution] = tileChecksums[resolution]?.filter { names.contains($0.key) }
        }
        deleteTiles(ledger.orphans(onDisk: onDisk))
        saveChecksums()
    }

    // MARK: - Install / remove

    /// Start downloading a country (no-op while it is already downloading).
    /// - Parameter allowsMobileData: false = Wi-Fi only; the download stops with a message on mobile data.
    /// - Parameter resumes: goes on with a download the last run of the app left: without a suitable connection it waits
    ///   (failing would throw away the tiles it has).
    func startInstall(_ entry: Catalog.CountryEntry, allowsMobileData: Bool, resumes: Bool = false) {
        guard downloadTasks[entry.code] == nil else { return }
        pending[entry.code] = allowsMobileData
        savePending()
        downloadTasks[entry.code] = Task { await install(entry, allowsMobileData: allowsMobileData, resumes: resumes) }
    }

    /// Stop a running download. Tiles fetched so far are kept for the next try (see `install`).
    func cancelInstall(_ code: String) {
        downloadTasks[code]?.cancel()
        // Also transfers an earlier run of the app started.
        BackgroundDownloader.anyNetwork.cancel(group: code)
        BackgroundDownloader.wifiOnly.cancel(group: code)
    }

    // `install` is split into small functions on purpose: one long async function containing the
    // task group made the Swift 6.2 compiler hang (SIL ClosureLifetimeFixup pass).
    private func install(_ entry: Catalog.CountryEntry, allowsMobileData: Bool, resumes: Bool) async {
        defer {
            automaticUpdates.remove(entry.code)
            downloadTasks[entry.code] = nil
            pending[entry.code] = nil
            savePending()
        }
        guard let baseURL else { return }
        guard downloads[entry.code] == nil || downloads[entry.code]?.error != nil else { return }
        downloads[entry.code] = DownloadState(allowsMobileData: allowsMobileData)
        // The files download in a background session, which goes on while the app is suspended. This extra time
        // covers the steps before (manifest, checking stored tiles) when the user switches apps right away.
        let background = BackgroundTime(name: "Download \(entry.name)") {}
        defer { background.end() }
        do {
            let pack = try await downloadPack(entry, v1: baseURL.appendingPathComponent("v1"),
                                              allowsMobileData: allowsMobileData, resumes: resumes)
            try Task.checkCancellation()
            finishInstall(pack)
        } catch {
            // Tiles fetched so far stay on disk (with their checksums), so trying again right away resumes.
            // Unused, they are removed at the next launch or after the next completed install.
            reserved[entry.code] = nil
            saveChecksums()
            BackgroundDownloader.shared(allowsMobileData: allowsMobileData).cancel(group: entry.code)
            if Self.isCancellation(error) {
                downloads[entry.code] = nil
            } else if automaticUpdates.contains(entry.code) {
                // An automatic update that failed (e.g. Wi-Fi gone) shows no error: the next check tries again,
                // and the installed version keeps working.
                downloads[entry.code] = nil
            } else if PackDownloader.isRefusedForMobileData(error) {
                downloads[entry.code]?.error = PackError.needsWiFi.localizedDescription
            } else {
                downloads[entry.code]?.error = error.localizedDescription
            }
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Fail early with a clear message instead of running out of space halfway through.
    private func checkFreeSpace(needed: Int) throws {
        let key = URLResourceKey.volumeAvailableCapacityForImportantUsageKey
        guard let free = (try? root.resourceValues(forKeys: [key]))?.volumeAvailableCapacityForImportantUsage else {
            return  // unknown: try anyway
        }
        if Int64(needed + Self.spaceReserve) > free {
            throw PackError.notEnoughSpace(needed: Int64(needed), available: free)
        }
    }

    private func downloadPack(_ entry: Catalog.CountryEntry, v1: URL, allowsMobileData: Bool,
                              resumes: Bool) async throws -> InstalledPack {
        // The small manifest goes through a normal session: on mobile data with Wi-Fi only, it fails right away
        // (background sessions would wait for Wi-Fi instead).
        let session = PackDownloader.session(allowsMobileData: allowsMobileData, waits: resumes)
        let manifestData = try await PackDownloader.fetch(v1.appendingPathComponent(entry.manifest), session: session)
        let manifest = try PackManifest.decode(manifestData)
        let tiles = manifest.tiles["90"] ?? []
        let tiles30 = manifest.tiles["30"] ?? []
        let cover = manifest.landcover?["90"] ?? []
        let cover30 = manifest.landcover?["30"] ?? []
        // Reserve every tile of the pack, including ones already on disk: removing another pack meanwhile
        // must not delete them.
        reserved[entry.code] = ["90": Set(tiles.map(\.name)), "30": Set(tiles30.map(\.name)),
                                "lc90": Set(cover.map(\.name)), "lc30": Set(cover30.map(\.name))]

        let needed90 = await outdatedTiles(tiles, resolution: "90")
        let needed30 = await outdatedTiles(tiles30, resolution: "30")
        let neededCover = await outdatedTiles(cover, resolution: "lc90")
        let neededCover30 = await outdatedTiles(cover30, resolution: "lc30")
        var total = manifest.peaks.bytes
        for t in needed90 + needed30 + neededCover + neededCover30 { total += t.bytes }
        downloads[entry.code]?.bytesTotal = total
        // The peak database is unpacked after the download: count its full size too.
        try checkFreeSpace(needed: total + manifest.peaks.uncompressedBytes)

        // Everything at once, so the system can download it all while the app is suspended; 90 m tiles (enough
        // to show the view) before the high-detail 30 m ones.
        let downloader = BackgroundDownloader.shared(allowsMobileData: allowsMobileData)
        async let peaks = downloadPeaks(manifest.peaks, code: manifest.code, pack: entry.code, v1: v1,
                                        downloader: downloader)
        async let low: Void = downloadTiles(needed90, resolution: "90", pack: entry.code, v1: v1,
                                            downloader: downloader, priority: 0.7)
        async let high: Void = downloadTiles(needed30, resolution: "30", pack: entry.code, v1: v1,
                                             downloader: downloader, priority: 0.3)
        // Land cover only colours the map: after the 90 m tiles, its detailed level last.
        async let coverLow: Void = downloadTiles(neededCover, resolution: "lc90", pack: entry.code, v1: v1,
                                                 downloader: downloader, priority: 0.5)
        async let coverHigh: Void = downloadTiles(neededCover30, resolution: "lc30", pack: entry.code, v1: v1,
                                                  downloader: downloader, priority: 0.2)
        let sqliteBytes = try await peaks
        try await low
        try await high
        try await coverLow
        try await coverHigh

        var bytes = sqliteBytes
        for t in tiles + tiles30 + cover + cover30 { bytes += t.bytes }
        return InstalledPack(code: manifest.code, name: manifest.name, builtAt: manifest.builtAt,
                             tiles: tiles.map(\.name), peaksFile: "\(manifest.code).sqlite",
                             bytes: bytes, peakCount: manifest.peaks.count,
                             tiles30: tiles30.isEmpty ? nil : tiles30.map(\.name),
                             landCover: cover.isEmpty ? nil : cover.map(\.name),
                             landCover30: cover30.isEmpty ? nil : cover30.map(\.name))
    }

    private func downloadTiles(_ list: [PackManifest.TileFile], resolution: String, pack code: String, v1: URL,
                               downloader: BackgroundDownloader, priority: Float) async throws {
        guard !list.isEmpty else { return }
        try await PackDownloader.downloadTiles(list, resolution: resolution, from: v1, to: tilesDir(resolution),
                                               downloader: downloader, pack: code, priority: priority) { [weak self] tile in
            await self?.tileStored(tile, resolution: resolution, pack: code)
        }
    }

    private func downloadPeaks(_ file: PackManifest.PeaksFile, code: String, pack: String, v1: URL,
                               downloader: BackgroundDownloader) async throws -> Int {
        let bytes = try await PackDownloader.downloadPeakDatabase(
            file, from: v1, to: peaksDir.appendingPathComponent("\(code).sqlite"), downloader: downloader, pack: pack)
        addProgress(pack, bytes: file.bytes)
        return bytes
    }

    /// Tiles not on disk in the manifest's version. Hashing unknown files runs off the main actor.
    private func outdatedTiles(_ tiles: [PackManifest.TileFile], resolution: String) async -> [PackManifest.TileFile] {
        guard !tiles.isEmpty else { return [] }
        let dir = tilesDir(resolution)
        let known = tileChecksums[resolution] ?? [:]
        let result = await Task.detached(priority: .userInitiated) {
            PackDownloader.outdatedTiles(tiles, in: dir, resolution: resolution, known: known)
        }.value
        for (name, sha) in result.hashed { tileChecksums[resolution, default: [:]][name] = sha }
        return result.outdated
    }

    private func tileStored(_ tile: PackManifest.TileFile, resolution: String, pack code: String) {
        tileChecksums[resolution, default: [:]][tile.name] = tile.sha256
        addProgress(code, bytes: tile.bytes)
    }

    private func addProgress(_ code: String, bytes: Int) {
        downloads[code]?.bytesDone += bytes
    }

    private func finishInstall(_ pack: InstalledPack) {
        installed.removeAll { $0.code == pack.code }
        installed.append(pack)
        reserved[pack.code] = nil
        saveInstalled()
        downloads[pack.code] = nil
        removeUnusedTiles()  // e.g. tiles an older version of this pack had
        version += 1
    }

    func remove(_ code: String) {
        cancelInstall(code)  // an update under way would bring the country back
        guard let pack = installed.first(where: { $0.code == code }) else { return }
        deleteTiles(ledger.removable(after: code))
        installed.removeAll { $0.code == code }
        try? FileManager.default.removeItem(at: peaksDir.appendingPathComponent(pack.peaksFile))
        saveInstalled()
        saveChecksums()
        version += 1
    }

    func clearError(_ code: String) { downloads[code] = nil }

    private func saveInstalled() {
        if let data = try? JSONEncoder().encode(installed) {
            try? data.write(to: installedFile, options: .atomic)
        }
    }

    private func savePending() {
        if let data = try? JSONEncoder().encode(pending) {
            try? data.write(to: pendingFile, options: .atomic)
        }
    }

    private func saveChecksums() {
        if let data = try? JSONEncoder().encode(tileChecksums) {
            try? data.write(to: checksumsFile, options: .atomic)
        }
    }
}

/// Extra time to finish work after the app goes to the background (`beginBackgroundTask`).
@MainActor
final class BackgroundTime {
    private var id: UIBackgroundTaskIdentifier = .invalid

    /// - Parameter expired: called when iOS ends the extra time; the assertion is released right after.
    init(name: String, expired: @escaping @MainActor @Sendable () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                expired()
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
