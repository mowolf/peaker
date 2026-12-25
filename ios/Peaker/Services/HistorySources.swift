import CoreLocation
import Foundation
import HealthKit
import PeakerKit
import UIKit
import UniformTypeIdentifiers

// Where a tour history comes from (docs/history-import-plan.md): files, folders and ZIP exports (Strava, Garmin,
// any app's GPX), and Apple Health workouts with a route. Each source hands over one activity at a time, so a
// history of thousands of tours never sits in memory at once.

/// The file as it came, kept for the peak book when it is GPX or KML (other formats are stored as GPX).
struct OriginalFile: Sendable {
    var data: Data
    var fileExtension: String
}

typealias FoundActivity = @Sendable (Activity, OriginalFile?) async -> Void
/// True for source keys read in an earlier import (`ImportLog.seen`): not read again.
typealias SkipActivity = @Sendable (String) -> Bool

/// What a source couldn't hand over.
struct ScanCounts: Sendable {
    /// Files or workouts that couldn't be read, by why (shown to the user). Not remembered as read, so the next
    /// import tries them again.
    var failures: [String: Int] = [:]
    /// Read fine but without a track: indoor activities, empty routes.
    var empty = 0
    /// Read in an earlier import, so not read again.
    var skipped = 0

    var failed: Int { failures.values.reduce(0, +) }

    mutating func fail(_ reason: String, count: Int = 1) {
        failures[reason, default: 0] += count
    }

    mutating func count(_ error: Error) {
        if ActivityFile.isEmpty(error) { empty += 1 } else { fail(error.localizedDescription) }
    }

    mutating func add(_ other: ScanCounts) {
        failures.merge(other.failures, uniquingKeysWith: +)
        empty += other.empty
        skipped += other.skipped
    }
}

extension UTType {
    static let tcx = UTType(importedAs: "com.garmin.tcx", conformingTo: .xml)
    static let fit = UTType(importedAs: "com.garmin.fit", conformingTo: .data)
}

enum HistoryFiles {
    /// What the file picker offers.
    static let types: [UTType] = [.folder, .zip, .gzip, .gpx, .kml, .tcx, .fit]

    /// Read every track in `urls`: files, folders (recursively) and ZIPs (also ZIPs inside ZIPs, as Garmin's export
    /// has them). Strava's `activities.csv` (in a ZIP or an unzipped folder) gives names and kinds.
    nonisolated static func scan(_ urls: [URL], skip: SkipActivity, found: FoundActivity) async -> ScanCounts {
        var counts = ScanCounts()
        for url in urls {
            if Task.isCancelled { break }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isFolder {
                counts.add(await scanFolder(url, skip: skip, found: found))
            } else if url.pathExtension.lowercased() == "zip" {
                counts.add(await scanZip(url, skip: skip, found: found))
            } else {
                // A single file: its name and size, wherever it lies.
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                let key = "file:\(url.lastPathComponent)#\(size)"
                if skip(key) { counts.skipped += 1; continue }
                do {
                    try await read(try contents(of: url), fileName: url.lastPathComponent, source: key,
                                   info: nil, origin: nil, found: found)
                } catch {
                    counts.count(error)
                }
            }
        }
        return counts
    }

    private static func scanFolder(_ folder: URL, skip: SkipActivity, found: FoundActivity) async -> ScanCounts {
        let files = filesIn(folder)
        // An unzipped Strava archive: the list next to the activities folder.
        var info: [String: StravaArchive.Info] = [:]
        for csv in files where csv.lastPathComponent == "activities.csv" {
            guard let data = try? contents(of: csv) else { continue }
            let base = csv.deletingLastPathComponent()
            for (path, i) in StravaArchive.activities(csv: String(decoding: data, as: UTF8.self)) {
                info[base.appendingPathComponent(path).standardizedFileURL.path] = i
            }
        }
        let origin = info.isEmpty ? folder.lastPathComponent : "Strava"
        var counts = ScanCounts()
        for url in files {
            if Task.isCancelled { break }
            let name = url.lastPathComponent
            if name.lowercased().hasSuffix(".zip") {
                counts.add(await scanZip(url, skip: skip, found: found))
            } else if ActivityFile.isTrackFile(name) {
                let path = url.standardizedFileURL.path
                // The path inside the picked folder: the same wherever the folder is.
                let root = folder.standardizedFileURL.path
                let relative = path.hasPrefix(root) ? String(path.dropFirst(root.count)) : "/" + name
                // With the size, except in Strava's archive: other folders have the same names ("Tracks/1.gpx").
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                let key = info.isEmpty ? "\(origin)\(relative)#\(size)" : "\(origin)\(relative)"
                if skip(key) { counts.skipped += 1; continue }
                // The user may have unpacked the ".gz" files.
                let meta = info[path] ?? info[path + ".gz"]
                do {
                    try await read(try contents(of: url), fileName: name, source: key, info: meta, origin: origin,
                                   found: found)
                } catch {
                    counts.count(error)
                }
            }
        }
        return counts
    }

    /// Every file in the folder and its subfolders, without hidden ones (synchronous: the enumerator can't be used
    /// in async code). Files in iCloud Drive that aren't on the device yet show as hidden ".<name>.icloud"
    /// placeholders: they are listed under their real name, and `contents(of:)` downloads them.
    private static func filesIn(_ folder: URL) -> [URL] {
        var files: [URL] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)
        while let url = e?.nextObject() as? URL {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: Set(keys))
            if name.hasPrefix(".") {
                if values?.isDirectory == true {
                    e?.skipDescendants()
                } else if name.hasSuffix(".icloud"), name.count > 8 {
                    files.append(url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(7))))
                }
            } else if values?.isRegularFile == true {
                files.append(url)
            }
        }
        return files
    }

    /// The file's bytes, through a file coordinator: a file in iCloud Drive (or another provider) that isn't on the
    /// device yet is downloaded first instead of failing. `mapped` for big archives (read on demand).
    private static func contents(of url: URL, mapped: Bool = false) throws -> Data {
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        var coordination: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordination) { readable in
            result = Result { try Data(contentsOf: readable, options: mapped ? .alwaysMapped : []) }
        }
        if let coordination { throw coordination }
        return try result.get()
    }

    private static var unreadableZip: String { String(localized: "A ZIP archive couldn't be opened.") }

    private static func scanZip(_ url: URL, skip: SkipActivity, found: FoundActivity) async -> ScanCounts {
        guard let data = try? contents(of: url, mapped: true), let zip = try? ZipArchive(data) else {
            var counts = ScanCounts()
            counts.fail(unreadableZip)
            return counts
        }
        return await scanZip(zip, label: url.lastPathComponent, depth: 0, skip: skip, found: found)
    }

    private static func scanZip(_ zip: ZipArchive, label: String, depth: Int, skip: SkipActivity,
                                found: FoundActivity) async -> ScanCounts {
        let entries = zip.entries.filter { !$0.isDirectory && !$0.path.hasPrefix("__MACOSX/") }
        var info: [String: StravaArchive.Info] = [:]
        for entry in entries where entry.fileName == "activities.csv" {
            guard let data = try? zip.contents(of: entry) else { continue }
            let base = String(entry.path.dropLast(entry.fileName.count))
            for (path, i) in StravaArchive.activities(csv: String(decoding: data, as: UTF8.self)) {
                info[base + path] = i
            }
        }
        let origin = info.isEmpty ? label : "Strava"
        var counts = ScanCounts()
        for entry in entries {
            if Task.isCancelled { break }
            let name = entry.fileName
            if name.lowercased().hasSuffix(".zip"), depth < 3 {
                if let data = try? zip.contents(of: entry), let inner = try? ZipArchive(data) {
                    counts.add(await scanZip(inner, label: label, depth: depth + 1, skip: skip, found: found))
                } else {
                    counts.fail(unreadableZip)
                }
            } else if ActivityFile.isTrackFile(name) {
                // Strava's archive: "Strava/activities/123.gpx.gz", the same in every archive of the account.
                // Others may share their name ("Archive.zip") and paths, so with the size.
                let key = info.isEmpty ? "\(origin)/\(entry.path)#\(entry.size)" : "\(origin)/\(entry.path)"
                if skip(key) { counts.skipped += 1; continue }
                do {
                    try await read(try zip.contents(of: entry), fileName: name, source: key,
                                   info: info[entry.path] ?? info[entry.path + ".gz"], origin: origin, found: found)
                } catch {
                    counts.count(error)
                }
            }
        }
        return counts
    }

    private static func read(_ data: Data, fileName: String, source: String, info: StravaArchive.Info?, origin: String?,
                             found: FoundActivity) async throws {
        var raw = data
        if Gzip.isGzip(raw) { raw = try Gzip.decompress(raw) }
        let track = try ActivityFile.parse(raw)
        var plain = fileName
        if plain.lowercased().hasSuffix(".gz") { plain = String(plain.dropLast(3)) }
        let ext = (plain as NSString).pathExtension.lowercased()
        let original = ["gpx", "kml"].contains(ext) ? OriginalFile(data: raw, fileExtension: ext) : nil
        let name = info?.name ?? track.name ?? ActivityFile.title(fromFileName: fileName)
        let activity = Activity(source: source, name: name, kind: ActivityKind(info?.type ?? track.type), track: track,
                                origin: origin)
        await found(activity, original)
    }
}

// MARK: - Apple Health

/// Workouts with a route from Apple Health: recorded with the Apple Watch or iPhone, or written there by other apps
/// (Strava, komoot, Garmin Connect, … where they save the route).
enum HealthHistory {
    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { String(localized: "Apple Health isn't available on this device.") }
    }

    /// Asks for read access to workouts and routes.
    nonisolated static func authorize() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { throw Failure.unavailable }
        try await HKHealthStore().requestAuthorization(toShare: [],
                                                       read: [HKObjectType.workoutType(), HKSeriesType.workoutRoute()])
    }

    /// Asks for read access, then hands over every workout with a route that was added to Health after `anchor`
    /// (all of them without one) and isn't skipped, newest first. Returns the counts and the new anchor (archived),
    /// to store once the user has reviewed what was found.
    nonisolated static func scan(after anchor: Data?, skip: SkipActivity,
                                 found: FoundActivity) async throws -> (ScanCounts, Data?) {
        try await authorize()
        let store = HKHealthStore()
        let previous = anchor.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0) }
        let changes = try await HKAnchoredObjectQueryDescriptor(predicates: [.workout()], anchor: previous)
            .result(for: store)
        let newAnchor = try? NSKeyedArchiver.archivedData(withRootObject: changes.newAnchor, requiringSecureCoding: true)
        let workouts = changes.addedSamples.sorted { $0.startDate > $1.startDate }
        var counts = ScanCounts()
        var hasRoutes = previous != nil, mayFollow = false
        for workout in workouts {
            if Task.isCancelled { break }
            let key = "health:\(workout.uuid.uuidString)"
            if skip(key) { counts.skipped += 1; hasRoutes = true; continue }
            do {
                let track = Track(type: nil, segments: try await route(of: workout, store: store))
                // No route: indoor, or the app that wrote the workout didn't save one. Not counted: most workouts
                // of most people are like this.
                guard !track.isEmpty else {
                    // Just back from a tour: the watch hands over its route later than the workout.
                    let isIndoor = workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool ?? false
                    if !isIndoor, kind(workout.workoutActivityType) != .other,
                       workout.endDate.timeIntervalSinceNow > -12 * 3600 { mayFollow = true }
                    continue
                }
                hasRoutes = true
                let activity = Activity(source: key, name: nil, kind: kind(workout.workoutActivityType), track: track,
                                        origin: workout.sourceRevision.source.name)
                await found(activity, nil)
            } catch {
                if Task.isCancelled { break }
                counts.fail(reason(error))
            }
        }
        // Workouts that failed come again only without the new anchor (they aren't remembered as read).
        // Nor without any route in the first read (access to the routes is off: allowed later, all must be read again).
        let isComplete = counts.failed == 0 && !mayFollow && (hasRoutes || workouts.isEmpty)
        return (counts, isComplete ? newAnchor : nil)
    }

    /// The workout's route as segments (none without a route). Apple Health shares nothing while the iPhone is
    /// locked (it locked during a long read, or the automatic check ran just before): wait until it is unlocked and
    /// read again. Other errors get one more try (a route still being written or synced).
    private static func route(of workout: HKWorkout, store: HKHealthStore) async throws -> [[Track.Point]] {
        var retried = false, waits = 0
        while true {
            do {
                return try await readRoute(of: workout, store: store)
            } catch {
                if isLocked(error), waits < 5 {
                    waits += 1
                    while !(await MainActor.run { UIApplication.shared.isProtectedDataAvailable }) {
                        try await Task.sleep(for: .seconds(1))
                    }
                } else if !retried {
                    retried = true
                    try await Task.sleep(for: .milliseconds(300))
                } else {
                    throw error
                }
            }
        }
    }

    private static func readRoute(of workout: HKWorkout, store: HKHealthStore) async throws -> [[Track.Point]] {
        let routes = try await HKSampleQueryDescriptor(
            predicates: [.sample(type: HKSeriesType.workoutRoute(), predicate: HKQuery.predicateForObjects(from: workout))],
            sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: store)
        var segments: [[Track.Point]] = []
        for case let route as HKWorkoutRoute in routes {
            var points: [Track.Point] = []
            for try await location in HKWorkoutRouteQueryDescriptor(route).results(for: store) {
                points.append(point(location))
            }
            segments.append(points)
        }
        return segments
    }

    private static func isLocked(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == HKError.errorDomain && e.code == HKError.Code.errorDatabaseInaccessible.rawValue
    }

    /// Why a workout couldn't be read, in words for the summary.
    private static func reason(_ error: Error) -> String {
        if isLocked(error) {
            return String(localized: "The iPhone was locked: Apple Health shares no data then.")
        }
        return String(localized: "Apple Health: \(error.localizedDescription)")
    }

    private static func point(_ l: CLLocation) -> Track.Point {
        Track.Point(coordinate: GeoCoordinate(latitude: l.coordinate.latitude, longitude: l.coordinate.longitude),
                    elevation: l.verticalAccuracy >= 0 ? l.altitude : nil, time: l.timestamp)
    }

    private static func kind(_ type: HKWorkoutActivityType) -> ActivityKind {
        switch type {
        case .hiking: .hike
        case .climbing: .climbing
        case .walking: .walk
        case .running: .run
        case .cycling, .handCycling: .ride
        case .downhillSkiing, .snowboarding, .crossCountrySkiing, .snowSports: .ski
        default: .other
        }
    }
}
