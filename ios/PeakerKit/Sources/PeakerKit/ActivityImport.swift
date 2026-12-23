import Foundation

// Importing a history of tours from other services (docs/history-import-plan.md): reading their files, telling
// hikes from bike rides, the Strava archive's activity list, and not importing a tour twice.

// MARK: - Kinds

/// What an imported activity was, from the words the services use ("Hike", "hiking", "Backcountry Ski", FIT sports,
/// HealthKit types), and the activities of peak book entries (`PeakEntry.activities`). Decides what an import picks by
/// default.
public enum ActivityKind: String, Sendable, CaseIterable, Identifiable {
    case hike, viaFerrata, mountaineering, climbing, skiTour, snowshoe, walk, run, ski, ride, other

    public var id: String { rawValue }

    /// Read a service's word for the activity (English, and the German ones of localized exports). Unknown words
    /// are `other`.
    public init(_ text: String?) {
        let t = (text ?? "").lowercased().replacingOccurrences(of: "_", with: " ")
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        if t.isEmpty { self = .other }
        else if has("backcountry", "ski tour", "skitour", "ski mountaineering", "skimo", "randonee") { self = .skiTour }
        else if has("snowshoe", "schneeschuh") { self = .snowshoe }
        else if has("mountaineer", "alpinism", "alpine climb", "bergsteig", "hochtour") { self = .mountaineering }
        else if has("via ferrata", "klettersteig") { self = .viaFerrata }
        else if has("climb", "bouldering", "kletter") { self = .climbing }
        else if has("hik", "trek", "wander", "mountain walk") { self = .hike }
        else if has("ski", "snowboard") { self = .ski }
        else if has("run", "jog", "lauf") { self = .run }
        else if has("walk", "spazier", "gehen") { self = .walk }
        else if has("ride", "bik", "cycl", "gravel", "mtb", "radfahrt", "fahrrad") { self = .ride }
        else { self = .other }
    }

    public var title: String {
        switch self {
        case .hike: "Hikes"
        case .viaFerrata: "Via ferratas"
        case .mountaineering: "Mountaineering"
        case .climbing: "Climbing"
        case .skiTour: "Ski tours"
        case .snowshoe: "Snowshoe tours"
        case .walk: "Walks"
        case .run: "Runs"
        case .ski: "Skiing"
        case .ride: "Rides"
        case .other: "Other"
        }
    }

    /// One of the kind, as a fallback title ("Hike").
    public var singularTitle: String {
        switch self {
        case .hike: "Hike"
        case .viaFerrata: "Via ferrata"
        case .mountaineering: "Mountaineering tour"
        case .climbing: "Climb"
        case .skiTour: "Ski tour"
        case .snowshoe: "Snowshoe tour"
        case .walk: "Walk"
        case .run: "Run"
        case .ski: "Skiing"
        case .ride: "Ride"
        case .other: "Tour"
        }
    }

    public var systemImage: String {
        switch self {
        case .hike: "figure.hiking"
        case .viaFerrata: "figure.climbing"
        case .mountaineering: "mountain.2"
        case .climbing: "figure.climbing"
        case .skiTour: "figure.skiing.crosscountry"
        case .snowshoe: "snowflake"
        case .walk: "figure.walk"
        case .run: "figure.run"
        case .ski: "figure.skiing.downhill"
        case .ride: "figure.outdoor.cycle"
        case .other: "figure.mixed.cardio"
        }
    }

    /// The tag imports gave the entry before entries had an activity (see `PeakEntry.activities`).
    public var tag: String? {
        switch self {
        case .skiTour: "skitour"
        case .snowshoe: "snowshoe"
        case .climbing: "climbing"
        case .run: "trailrun"
        case .ride: "bike"
        case .ski: "ski"
        case .hike, .viaFerrata, .mountaineering, .walk, .other: nil
        }
    }

    /// Picked by default when it reaches a summit. Rides and lift-served skiing pass peaks too, but are rarely
    /// what a peak book is about.
    public var isPickedByDefault: Bool { self != .ride && self != .ski }

    /// A tour on foot or skins in the mountains: belongs in the tour book even without a summit.
    public var isTour: Bool {
        switch self {
        case .hike, .viaFerrata, .mountaineering, .climbing, .skiTour, .snowshoe: true
        case .walk, .run, .ski, .ride, .other: false
        }
    }
}

// MARK: - Files

/// One activity read from a file or another service.
public struct Activity: Sendable {
    /// Stable key of the activity in its source, the same in every import ("Strava/activities/123.gpx.gz",
    /// "health:<uuid>"): `ImportLog` skips the ones seen before.
    public var source: String
    public var name: String?
    public var kind: ActivityKind
    public var track: Track
    /// Where it came from, for the list ("Strava", "komoot", a file name).
    public var origin: String?

    public init(source: String, name: String?, kind: ActivityKind, track: Track, origin: String? = nil) {
        self.source = source; self.name = name; self.kind = kind; self.track = track; self.origin = origin
    }

    public var start: Date? { track.points.lazy.compactMap(\.time).first }
}

public enum ActivityFile {
    /// File name extensions read as tracks (".gz" of any of them too).
    public static let extensions: Set<String> = ["gpx", "kml", "tcx", "fit"]

    /// True for the file names worth reading: "x.gpx", "x.fit.gz".
    public static func isTrackFile(_ name: String) -> Bool {
        var lower = name.lowercased()
        if lower.hasSuffix(".gz") { lower = String(lower.dropLast(3)) }
        guard let ext = lower.split(separator: ".").last, lower.contains(".") else { return false }
        return extensions.contains(String(ext)) && !name.hasPrefix("._")  // "._x.gpx": macOS metadata in ZIPs
    }

    /// Read GPX, KML, TCX or FIT, gzipped or not (decided by the contents, not the name).
    public static func parse(_ data: Data) throws -> Track {
        var data = data
        if Gzip.isGzip(data) { data = try Gzip.decompress(data) }
        if FITParser.isFIT(data) { return try FITParser.parse(data) }
        // Some exports (TCX from Garmin) start with white space before the XML declaration, which XMLParser rejects.
        if let first = data.firstIndex(where: { $0 == UInt8(ascii: "<") }), first != data.startIndex {
            data = Data(data[first...])
        }
        return try TrackParser.parse(data)
    }

    /// "No track" errors: indoor activities (a treadmill run, a gym session), routes without points. Not a failure
    /// to read the file, just nothing to import.
    public static func isEmpty(_ error: Error) -> Bool {
        (error as? FITParser.Failure) == .noTrack || (error as? TrackParser.Failure) == .noTrack
    }

    /// A title from a file name when the file has none: "Zugspitze 2019.gpx" → "Zugspitze 2019", but nothing from
    /// the numbers and codes devices and services use ("123456.fit", "12345678_ACTIVITY.fit", "activity_42.gpx").
    public static func title(fromFileName name: String) -> String? {
        let base = stem(name).replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        let letters = base.filter(\.isLetter)
        guard letters.count >= 3 else { return nil }
        if letters.allSatisfy(\.isUppercase) { return nil }  // "12345678 ACTIVITY"
        let generic: Set<String> = ["activity", "track", "route", "export", "workout", "tour"]
        let words = base.lowercased().split(separator: " ").filter { !$0.allSatisfy(\.isNumber) }
        if words.allSatisfy({ generic.contains(String($0)) }) { return nil }
        return base
    }

    /// The file name without ".gz" and the track extension: "123.fit.gz" → "123".
    public static func stem(_ name: String) -> String {
        var s = name
        if s.lowercased().hasSuffix(".gz") { s = String(s.dropLast(3)) }
        if let dot = s.lastIndex(of: "."), extensions.contains(s[s.index(after: dot)...].lowercased()) {
            s = String(s[..<dot])
        }
        return s
    }
}

// MARK: - GPX

public enum GPXWriter {
    /// A GPX 1.1 file of the track (one `trkseg` per segment), for tracks that came as FIT, TCX or from Health:
    /// the peak book keeps every track as GPX or KML, which any app can open.
    public static func gpx(_ track: Track, name: String? = nil) -> Data {
        var out = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gpx version="1.1" creator="Peaker" xmlns="http://www.topografix.com/GPX/1/1">
            <trk>

            """
        if let name = name ?? track.name { out += "<name>\(escape(name))</name>\n" }
        if let type = track.type { out += "<type>\(escape(type))</type>\n" }
        let time = ISO8601DateFormatter()
        for segment in track.segments {
            out += "<trkseg>\n"
            for p in segment {
                out += String(format: "<trkpt lat=\"%.7f\" lon=\"%.7f\">", p.coordinate.latitude, p.coordinate.longitude)
                if let e = p.elevation { out += String(format: "<ele>%.1f</ele>", e) }
                if let t = p.time { out += "<time>\(time.string(from: t))</time>" }
                out += "</trkpt>\n"
            }
            out += "</trkseg>\n"
        }
        out += "</trk>\n</gpx>\n"
        return Data(out.utf8)
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

// MARK: - Strava

/// Strava's account archive ("Download your data"): `activities.csv` lists every activity with its name, type and
/// the file in `activities/` (whose number is not the activity ID, so the `Filename` column is the link).
public enum StravaArchive {
    public struct Info: Sendable, Equatable {
        public var name: String?
        public var type: String?
    }

    /// File path in the archive ("activities/123.gpx.gz") → name and type.
    ///
    /// The column names follow the account's language. Without the English ones: the file column is the one holding
    /// "activities/…" paths, and name and type are the 3rd and 4th columns, where every export so far has them.
    public static func activities(csv: String) -> [String: Info] {
        let rows = CSV.rows(csv)
        guard let header = rows.first else { return [:] }
        func column(_ name: String) -> Int? { header.firstIndex { $0.trimmingCharacters(in: .whitespaces) == name } }
        let fileColumn = column("Filename") ?? (0..<header.count).first { i in
            rows.dropFirst().contains { i < $0.count && $0[i].hasPrefix("activities/") }
        }
        guard let file = fileColumn else { return [:] }
        let english = column("Filename") != nil
        let name = english ? column("Activity Name") : (header.count > 2 ? 2 : nil)
        let type = english ? column("Activity Type") : (header.count > 3 ? 3 : nil)
        var out: [String: Info] = [:]
        for row in rows.dropFirst() where file < row.count {
            let path = row[file].trimmingCharacters(in: .whitespaces)
            guard !path.isEmpty else { continue }
            func value(_ i: Int?) -> String? {
                guard let i, i < row.count else { return nil }
                let v = row[i].trimmingCharacters(in: .whitespacesAndNewlines)
                return v.isEmpty ? nil : v
            }
            out[path] = Info(name: value(name), type: value(type))
        }
        return out
    }
}

/// RFC 4180 CSV: quoted fields may hold commas, quotes ("") and line breaks (Strava's descriptions do).
public enum CSV {
    public static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = text.makeIterator()
        var pending: Character?
        while let c = pending ?? chars.next() {
            pending = nil
            if quoted {
                if c == "\"" {
                    if let next = chars.next() {
                        if next == "\"" { field.append("\"") } else { quoted = false; pending = next }
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(c)
                }
                continue
            }
            switch c {
            case "\"" where field.isEmpty: quoted = true
            case ",": row.append(field); field = ""
            case "\n", "\r\n", "\r":
                row.append(field); field = ""
                rows.append(row); row = []
            default: field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows.filter { !($0.count == 1 && $0[0].isEmpty) }
    }
}

// MARK: - Not twice

public enum HistoryImport {
    /// Shown in the review without "Show all activities": tours that reach a summit, and tours (hikes, ski tours,
    /// …) without one, since the peak book is a tour book too.
    public static func isShownByDefault(kind: ActivityKind, hasPeaks: Bool) -> Bool {
        hasPeaks || kind.isTour
    }

    /// Picked in the review: dated, not in the peak book yet, and a summit (not by bike or lift) or a tour.
    public static func isPickedByDefault(kind: ActivityKind, hasPeaks: Bool, hasDate: Bool, isKnown: Bool) -> Bool {
        guard hasDate, !isKnown else { return false }
        return (hasPeaks && kind.isPickedByDefault) || kind.isTour
    }

    /// What an existing peak book entry tells about a tour.
    public struct Known: Sendable {
        public var date: DayDate?
        public var peakIDs: Set<String>
        /// Kilometres.
        public var distance: Double?
        /// The import's source keys the entry came from (`PeakEntry.importedFrom`).
        public var sources: Set<String>

        public init(date: DayDate?, peakIDs: Set<String>, distance: Double?, sources: Set<String> = []) {
            self.date = date; self.peakIDs = peakIDs; self.distance = distance; self.sources = sources
        }
    }

    /// Already in the peak book: an entry imported from the same source (whatever was edited since), or of the same
    /// day with one of the same peaks, or (tours without a peak) of about the same distance.
    public static func isKnown(day: DayDate?, peakIDs: Set<String>, distance: Double, sources: Set<String> = [],
                               in known: [Known]) -> Bool {
        if !sources.isEmpty, known.contains(where: { !$0.sources.isDisjoint(with: sources) }) { return true }
        guard let day else { return false }
        return known.contains { k in
            guard k.date == day else { return false }
            if !peakIDs.isEmpty || !k.peakIDs.isEmpty { return !peakIDs.isDisjoint(with: k.peakIDs) }
            guard let d = k.distance else { return false }
            return abs(d - distance) <= max(0.5, 0.1 * max(d, distance))
        }
    }

    /// What tells two copies of a tour apart, without keeping the track.
    public struct Fingerprint: Sendable, Equatable {
        public var start: Date?
        /// Metres along the track.
        public var length: Double
        public var points: Int

        public init(_ track: Track) {
            start = track.points.lazy.compactMap(\.time).first
            length = HistoryImport.length(track)
            points = track.points.count
        }

        public init(start: Date?, length: Double, points: Int) {
            self.start = start; self.length = length; self.points = points
        }

        /// Starts within 5 minutes of each other and about as long.
        public func isSameTour(as other: Fingerprint) -> Bool {
            guard let a = start, let b = other.start else { return false }
            return abs(a.timeIntervalSince(b)) <= 300 && abs(length - other.length) <= max(300, 0.1 * max(length, other.length))
        }
    }

    /// The same tour from two sources (a watch file in a Strava archive and the workout in Health, a folder with
    /// copies): see `Fingerprint.isSameTour`. Keeps the copy with the most points; order otherwise unchanged.
    public static func withoutRepeats<T>(_ items: [T], fingerprint: (T) -> Fingerprint) -> [T] {
        var kept: [T] = []
        var prints: [Fingerprint] = []
        for item in items {
            let f = fingerprint(item)
            if let i = prints.firstIndex(where: { $0.isSameTour(as: f) }) {
                if f.points > prints[i].points { kept[i] = item; prints[i] = f }
                continue
            }
            kept.append(item)
            prints.append(f)
        }
        return kept
    }

    /// Strava's automatic names ("Morning Hike", "Lunch Ride") say nothing the date and kind don't; nil for those.
    public static func meaningfulName(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        let words = name.split(separator: " ")
        let times: Set<String> = ["morning", "afternoon", "evening", "night", "lunch"]
        if words.count >= 2, words.count <= 3, times.contains(words[0].lowercased()) { return nil }
        return name
    }

    /// Metres along the track (no filtering; only for comparing two copies).
    static func length(_ track: Track) -> Double {
        track.segments.reduce(0) { sum, seg in
            sum + zip(seg, seg.dropFirst()).reduce(0) { $0 + Geo.distance($1.0.coordinate, $1.1.coordinate) }
        }
    }
}

// MARK: - What was read before

/// The record of earlier imports, so the next one reads only what is new: every activity reviewed before (imported
/// or left out) by its source key, and Apple Health's anchor (its "changes since" marker).
public struct ImportLog: Codable, Sendable, Equatable {
    /// Source keys (`Activity.source`) of every activity that was in a review the user finished.
    public var seen: Set<String> = []
    /// Apple Health's `HKQueryAnchor`, archived: workouts added after it are new.
    public var healthAnchor: Data?
    /// When tours were last imported (or the review was finished).
    public var lastImport: Date?
    /// Start of the newest activity seen, per source ("health", "files").
    public var newest: [String: Date] = [:]

    public init() {}

    public var isEmpty: Bool { seen.isEmpty && healthAnchor == nil }

    /// A finished review: remember its activities, and the newest start.
    public mutating func record(keys: some Sequence<String>, newest start: Date?, source: String, at date: Date = Date()) {
        seen.formUnion(keys)
        if let start, start > (newest[source] ?? .distantPast) { newest[source] = start }
        lastImport = date
    }

    public static func load(from url: URL) -> ImportLog {
        (try? JSONDecoder().decode(ImportLog.self, from: Data(contentsOf: url))) ?? ImportLog()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
