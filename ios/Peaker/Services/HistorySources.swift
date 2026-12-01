import CoreLocation
import Foundation
import HealthKit
import PeakerKit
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

extension UTType {
    static let tcx = UTType(importedAs: "com.garmin.tcx", conformingTo: .xml)
    static let fit = UTType(importedAs: "com.garmin.fit", conformingTo: .data)
}

enum HistoryFiles {
    /// What the file picker offers.
    static let types: [UTType] = [.folder, .zip, .gzip, .gpx, .kml, .tcx, .fit]

    /// Read every track in `urls`: files, folders (recursively) and ZIPs (also ZIPs inside ZIPs, as Garmin's export
    /// has them). Strava's `activities.csv` (in a ZIP or an unzipped folder) gives names and kinds. Returns the
    /// number of track files that couldn't be read.
    nonisolated static func scan(_ urls: [URL], found: FoundActivity) async -> Int {
        var failed = 0
        for url in urls {
            if Task.isCancelled { break }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isFolder {
                failed += await scanFolder(url, found: found)
            } else if url.pathExtension.lowercased() == "zip" {
                failed += await scanZip(url, found: found)
            } else {
                do {
                    try await read(try Data(contentsOf: url), fileName: url.lastPathComponent, source: url.path,
                                   info: nil, origin: nil, found: found)
                } catch {
                    failed += 1
                }
            }
        }
        return failed
    }

    private static func scanFolder(_ folder: URL, found: FoundActivity) async -> Int {
        let files = filesIn(folder)
        // An unzipped Strava archive: the list next to the activities folder.
        var info: [String: StravaArchive.Info] = [:]
        for csv in files where csv.lastPathComponent == "activities.csv" {
            guard let text = try? String(contentsOf: csv, encoding: .utf8) else { continue }
            let base = csv.deletingLastPathComponent()
            for (path, i) in StravaArchive.activities(csv: text) {
                info[base.appendingPathComponent(path).standardizedFileURL.path] = i
            }
        }
        let origin = info.isEmpty ? folder.lastPathComponent : "Strava"
        var failed = 0
        for url in files {
            if Task.isCancelled { break }
            let name = url.lastPathComponent
            if name.lowercased().hasSuffix(".zip") {
                failed += await scanZip(url, found: found)
            } else if ActivityFile.isTrackFile(name) {
                let path = url.standardizedFileURL.path
                // The user may have unpacked the ".gz" files.
                let meta = info[path] ?? info[path + ".gz"]
                do {
                    try await read(try Data(contentsOf: url), fileName: name, source: path, info: meta, origin: origin,
                                   found: found)
                } catch {
                    failed += 1
                }
            }
        }
        return failed
    }

    /// Every file in the folder and its subfolders (synchronous: the enumerator can't be used in async code).
    private static func filesIn(_ folder: URL) -> [URL] {
        var files: [URL] = []
        let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                               options: [.skipsHiddenFiles])
        while let url = e?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { files.append(url) }
        }
        return files
    }

    private static func scanZip(_ url: URL, found: FoundActivity) async -> Int {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), let zip = try? ZipArchive(data) else {
            return 1
        }
        return await scanZip(zip, label: url.lastPathComponent, depth: 0, found: found)
    }

    private static func scanZip(_ zip: ZipArchive, label: String, depth: Int, found: FoundActivity) async -> Int {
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
        var failed = 0
        for entry in entries {
            if Task.isCancelled { break }
            let name = entry.fileName
            if name.lowercased().hasSuffix(".zip"), depth < 3 {
                if let data = try? zip.contents(of: entry), let inner = try? ZipArchive(data) {
                    failed += await scanZip(inner, label: label, depth: depth + 1, found: found)
                } else {
                    failed += 1
                }
            } else if ActivityFile.isTrackFile(name) {
                do {
                    try await read(try zip.contents(of: entry), fileName: name, source: "\(label)/\(entry.path)",
                                   info: info[entry.path] ?? info[entry.path + ".gz"], origin: origin, found: found)
                } catch {
                    failed += 1
                }
            }
        }
        return failed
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
        let activity = Activity(source: source, name: info?.name ?? track.name ?? ActivityFile.stem(fileName),
                                kind: ActivityKind(info?.type ?? track.type), track: track, origin: origin)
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
        var errorDescription: String? { "Apple Health isn't available on this device." }
    }

    /// Asks for read access to workouts and routes, then hands over every workout that has a route, newest first.
    /// Returns the number of workouts whose route couldn't be read.
    nonisolated static func scan(found: FoundActivity) async throws -> Int {
        guard HKHealthStore.isHealthDataAvailable() else { throw Failure.unavailable }
        let store = HKHealthStore()
        try await store.requestAuthorization(toShare: [], read: [HKObjectType.workoutType(), HKSeriesType.workoutRoute()])
        let workouts = try await HKSampleQueryDescriptor(predicates: [.workout()],
                                                         sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)])
            .result(for: store)
        var failed = 0
        for workout in workouts {
            if Task.isCancelled { break }
            do {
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
                let track = Track(type: nil, segments: segments)
                guard !track.isEmpty else { continue }  // no route (indoor, or the app didn't save one)
                let activity = Activity(source: "health:\(workout.uuid.uuidString)", name: nil,
                                        kind: kind(workout.workoutActivityType), track: track,
                                        origin: workout.sourceRevision.source.name)
                await found(activity, nil)
            } catch {
                failed += 1
            }
        }
        return failed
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
