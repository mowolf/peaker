import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A recorded or planned route: one or more segments of points (a gap between segments is a pause or a jump,
/// never a straight line). From GPX or KML (`TrackParser`); ascent, distance and times by `TrackStats`.
public struct Track: Sendable, Equatable {
    public struct Point: Sendable, Equatable {
        public var coordinate: GeoCoordinate
        /// Metres, as recorded (GPS or barometric); nil if the file has none.
        public var elevation: Double?
        public var time: Date?

        public init(coordinate: GeoCoordinate, elevation: Double? = nil, time: Date? = nil) {
            self.coordinate = coordinate; self.elevation = elevation; self.time = time
        }
    }

    public var name: String?
    /// The activity as the file names it: GPX `trk/type` ("hiking"), TCX `Activity Sport`, FIT sport
    /// (see `ActivityKind`).
    public var type: String?
    public var segments: [[Point]]

    public init(name: String? = nil, type: String? = nil, segments: [[Point]]) {
        self.name = name
        self.type = type
        self.segments = segments.filter { !$0.isEmpty }
    }

    public var points: [Point] { segments.flatMap { $0 } }
    public var isEmpty: Bool { segments.isEmpty }
    /// Every point has a recorded elevation.
    public var hasElevations: Bool { !isEmpty && points.allSatisfy { $0.elevation != nil } }

    public var bounds: GeoBox? {
        let p = points
        guard let first = p.first else { return nil }
        var box = GeoBox(south: first.coordinate.latitude, north: first.coordinate.latitude,
                         west: first.coordinate.longitude, east: first.coordinate.longitude)
        for q in p {
            box.south = min(box.south, q.coordinate.latitude); box.north = max(box.north, q.coordinate.latitude)
            box.west = min(box.west, q.coordinate.longitude); box.east = max(box.east, q.coordinate.longitude)
        }
        return box
    }

    /// The track split where it jumps, with points left on their own dropped: a stale fix from before the
    /// recording (minutes earlier, kilometres away) or a single GPS outlier would otherwise add a straight line of
    /// kilometres to the distance and the map. A jump is a step longer than `minJump` metres after more than
    /// `maxGap` seconds, or faster than `maxSpeed` m/s. Points without times are never split.
    public func withoutJumps(minJump: Double = 200, maxGap: TimeInterval = 300, maxSpeed: Double = 14) -> Track {
        var out: [[Point]] = []
        for segment in segments {
            var run: [Point] = []
            for p in segment {
                if let last = run.last, let t0 = last.time, let t1 = p.time {
                    let d = Geo.distance(last.coordinate, p.coordinate)
                    let dt = t1.timeIntervalSince(t0)
                    if d > minJump, dt > maxGap || (dt > 0 && d / dt > maxSpeed) || dt < 0 {
                        out.append(run)
                        run = []
                    }
                }
                run.append(p)
            }
            out.append(run)
        }
        let kept = out.filter { $0.count >= 2 }
        // Nothing but lone points (a waypoint list): keep them as they were.
        return Track(name: name, type: type, segments: kept.isEmpty ? segments : kept)
    }

    /// Elevation tiles the track crosses.
    public var tiles: [TileID] {
        guard let b = bounds else { return [] }
        var out: [TileID] = []
        for lat in Int(floor(b.south))...Int(floor(b.north)) {
            for lon in Int(floor(b.west))...Int(floor(b.east)) { out.append(TileID(lat: lat, lon: lon)) }
        }
        return out
    }
}

// MARK: - Parsing

public enum TrackParser {
    public enum Failure: Error, Equatable, LocalizedError {
        case unreadable(String)
        case noTrack

        public var errorDescription: String? {
            switch self {
            case .unreadable(let reason): "The file couldn't be read as GPX or KML (\(reason))."
            case .noTrack: "The file contains no track or route."
            }
        }
    }

    /// Read a GPX (tracks, else routes), KML (`LineString`, `gx:Track`) or TCX (`Trackpoint`) file.
    public static func parse(_ data: Data) throws -> Track {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            throw Failure.unreadable(parser.parserError?.localizedDescription ?? "invalid XML")
        }
        let segments = delegate.trackSegments.allSatisfy(\.isEmpty) ? delegate.routeSegments : delegate.trackSegments
        let track = Track(name: delegate.name, type: delegate.type, segments: segments)
        guard !track.isEmpty else { throw Failure.noTrack }
        return track
    }

    /// ISO 8601 times as GPX/KML write them: with or without fractional seconds, `Z` or an offset.
    static func date(_ text: String) -> Date? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: t) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: t) { return d }
        // No time zone: read as UTC.
        f.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.date(from: t)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var trackSegments: [[Track.Point]] = []
        var routeSegments: [[Track.Point]] = []
        var name: String?
        var type: String?

        private var stack: [String] = []
        private var text = ""
        // GPX
        private var point: Track.Point?
        private var segment: [Track.Point] = []
        private var route: [Track.Point] = []
        // KML gx:Track
        private var whens: [Date?] = []
        private var coords: [Track.Point] = []
        // TCX: Trackpoint (Time, Position/LatitudeDegrees + LongitudeDegrees, AltitudeMeters) within Track
        private var tcxPoint: (lat: Double?, lon: Double?, ele: Double?, time: Date?)?
        private var tcxSegment: [Track.Point] = []

        private static func local(_ name: String) -> String {
            name.split(separator: ":").last.map(String.init) ?? name
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            let el = Self.local(elementName)
            let qualified = elementName
            stack.append(qualified)
            text = ""
            switch el {
            case "trkseg": segment = []
            case "rte": route = []
            case "trkpt", "rtept":
                if let lat = attributes["lat"].flatMap(Double.init), let lon = attributes["lon"].flatMap(Double.init),
                   (-90...90).contains(lat), (-180...180).contains(lon) {
                    point = Track.Point(coordinate: GeoCoordinate(latitude: lat, longitude: lon))
                } else {
                    point = nil
                }
            case "Track" where qualified.hasPrefix("gx:") || qualified == "Track":
                whens = []
                coords = []
                tcxSegment = []
            case "Trackpoint": tcxPoint = (nil, nil, nil, nil)
            case "Activity" where type == nil: type = attributes["Sport"]
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            text += String(decoding: CDATABlock, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName: String?) {
            let el = Self.local(elementName)
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            stack.removeLast()
            let parent = stack.last.map(Self.local)
            switch el {
            case "ele" where point != nil:
                point?.elevation = Double(value)
            case "time" where point != nil:
                point?.time = TrackParser.date(value)
            case "type" where parent == "trk" && type == nil:
                if !value.isEmpty { type = value }
            case "LatitudeDegrees" where tcxPoint != nil: tcxPoint?.lat = Double(value)
            case "LongitudeDegrees" where tcxPoint != nil: tcxPoint?.lon = Double(value)
            case "AltitudeMeters" where tcxPoint != nil: tcxPoint?.ele = Double(value)
            case "Time" where tcxPoint != nil: tcxPoint?.time = TrackParser.date(value)
            case "Trackpoint":
                // Points without a position (heart rate only, e.g. a pause indoors) are left out.
                if let p = tcxPoint, let lat = p.lat, let lon = p.lon, (-90...90).contains(lat), (-180...180).contains(lon) {
                    tcxSegment.append(Track.Point(coordinate: GeoCoordinate(latitude: lat, longitude: lon),
                                                  elevation: p.ele, time: p.time))
                }
                tcxPoint = nil
            case "trkpt":
                if let point { segment.append(point) }
                point = nil
            case "rtept":
                if let point { route.append(point) }
                point = nil
            case "trkseg":
                trackSegments.append(segment)
                segment = []
            case "rte":
                routeSegments.append(route)
                route = []
            case "name" where name == nil && ["trk", "rte", "Placemark", "Document", "Folder", "metadata"].contains(parent ?? ""):
                if !value.isEmpty { name = value }
            case "coordinates" where parent == "LineString":
                trackSegments.append(Self.kmlCoordinates(value))
            case "when":
                whens.append(TrackParser.date(value))
            case "coord":
                let parts = value.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
                if parts.count >= 2, (-90...90).contains(parts[1]), (-180...180).contains(parts[0]) {
                    coords.append(Track.Point(coordinate: GeoCoordinate(latitude: parts[1], longitude: parts[0]),
                                              elevation: parts.count > 2 ? parts[2] : nil))
                }
            case "Track":
                var points = coords
                if whens.count == coords.count {
                    for i in points.indices { points[i].time = whens[i] }
                }
                trackSegments.append(points)
                trackSegments.append(tcxSegment)
                tcxSegment = []
            default: break
            }
            text = ""
        }

        /// KML `coordinates`: "lon,lat[,alt]" tuples separated by white space. An altitude of exactly 0 everywhere
        /// means "clamped to ground" (no data), not sea level.
        private static func kmlCoordinates(_ text: String) -> [Track.Point] {
            var points = text.split(whereSeparator: \.isWhitespace).compactMap { tuple -> Track.Point? in
                let parts = tuple.split(separator: ",").compactMap { Double($0) }
                guard parts.count >= 2, (-90...90).contains(parts[1]), (-180...180).contains(parts[0]) else { return nil }
                return Track.Point(coordinate: GeoCoordinate(latitude: parts[1], longitude: parts[0]),
                                   elevation: parts.count > 2 ? parts[2] : nil)
            }
            if points.allSatisfy({ $0.elevation == nil || $0.elevation == 0 }) {
                for i in points.indices { points[i].elevation = nil }
            }
            return points
        }
    }
}

// MARK: - Statistics

/// Distance, ascent, descent and times of a track, computed so that real intermediate ups and downs count and
/// GPS noise doesn't (see docs/tour-log-plan.md, L-7).
public struct TrackStats: Sendable, Equatable {
    /// Kilometres along the ground (2D, as hiking apps report it).
    public var distance: Double
    /// Metres; nil without elevations.
    public var ascent: Double?
    public var descent: Double?
    /// Minutes from the first to the last timestamp; nil without times.
    public var totalTime: Int?
    /// Minutes spent moving (pauses and standing still left out); nil without times.
    public var movingTime: Int?
    public var start: Track.Point?
    /// Highest point (by the elevations used for the ascent).
    public var highest: Track.Point?
    /// (kilometres from the start, metres) every ~10 m, for an elevation profile; empty without elevations.
    public var profile: [ProfilePoint]

    public struct ProfilePoint: Sendable, Equatable {
        public var distance: Double
        public var elevation: Double
    }

    /// How the stats are computed; the defaults suit hiking.
    public struct Options: Sendable {
        /// A climb or descent counts once the elevation moved this far (metres) from the last turning point.
        public var threshold: Double = 5
        /// Points closer than this (metres) to the last kept point are GPS jitter while standing.
        public var minStep: Double = 5
        /// Implied speeds above this (m/s, ~50 km/h) are GPS jumps.
        public var maxSpeed: Double = 14
        /// Moving: faster than this (m/s, ~0.9 km/h, counting climbing too) and no gap longer than `maxGap`.
        public var minMovingSpeed: Double = 0.25
        public var maxGap: TimeInterval = 300
        /// Elevation samples every this many metres before smoothing.
        public var sampleSpacing: Double = 10
        /// Moving-average window (metres) over the samples.
        public var smoothingWindow: Double = 50

        public init() {}
    }

    /// - Parameter elevation: heights to use instead of the recorded ones (the DEM), e.g. when the track has none
    ///   or the phone's GPS heights are noisy. Points it returns nil for keep their recorded elevation.
    public init(_ track: Track, elevation: ((GeoCoordinate) -> Double?)? = nil, options: Options = Options()) {
        let track = track.withoutJumps(maxGap: options.maxGap, maxSpeed: options.maxSpeed)
        var distance = 0.0
        var ascent = 0.0, descent = 0.0
        var hasElevation = false
        var moving = 0.0
        var profile: [ProfilePoint] = []
        var highest: Track.Point?
        var profileOffset = 0.0

        for raw in track.segments {
            var points = Self.clean(raw, options: options)
            if let elevation {
                for i in points.indices {
                    if let e = elevation(points[i].coordinate) { points[i].elevation = e }
                }
            }
            // Distance and moving time along the kept points.
            var cumulative = [0.0]
            for i in points.indices.dropFirst() {
                let d = Geo.distance(points[i - 1].coordinate, points[i].coordinate)
                cumulative.append(cumulative[i - 1] + d)
                if let t0 = points[i - 1].time, let t1 = points[i].time {
                    let dt = t1.timeIntervalSince(t0)
                    let dz = abs((points[i].elevation ?? 0) - (points[i - 1].elevation ?? 0))
                    if dt > 0, dt <= options.maxGap, (d + dz) / dt >= options.minMovingSpeed { moving += dt }
                }
            }
            distance += cumulative.last ?? 0

            // Elevation: resample by distance, smooth, then count with hysteresis.
            let known = points.indices.compactMap { i in points[i].elevation.map { (cumulative[i], $0) } }
            if known.count >= 2 {
                hasElevation = true
                let samples = Self.smoothed(Self.resampled(known, spacing: options.sampleSpacing),
                                            window: options.smoothingWindow / options.sampleSpacing)
                let (up, down) = Self.climb(samples.map(\.1), threshold: options.threshold)
                ascent += up
                descent += down
                profile += samples.map { ProfilePoint(distance: (profileOffset + $0.0) / 1000, elevation: $0.1) }
            }
            profileOffset += cumulative.last ?? 0
            for p in points where p.elevation != nil && (highest?.elevation ?? -.infinity) < p.elevation! {
                highest = p
            }
        }

        let times = track.points.compactMap(\.time)
        if let first = times.min(), let last = times.max(), last > first {
            totalTime = Int((last.timeIntervalSince(first) / 60).rounded())
            movingTime = Int((moving / 60).rounded())
        }
        self.distance = distance / 1000
        self.ascent = hasElevation ? ascent.rounded() : nil
        self.descent = hasElevation ? descent.rounded() : nil
        self.start = track.points.first
        self.highest = highest
        self.profile = Self.thinned(profile, max: 400)
    }

    /// Drop GPS jumps (impossible speeds) and jitter (points within `minStep` of the last kept one).
    static func clean(_ points: [Track.Point], options: Options) -> [Track.Point] {
        guard var last = points.first else { return [] }
        var out = [last]
        for p in points.dropFirst() {
            let d = Geo.distance(last.coordinate, p.coordinate)
            if let t0 = last.time, let t1 = p.time {
                let dt = t1.timeIntervalSince(t0)
                if dt > 0, d / dt > options.maxSpeed { continue }
            }
            if d < options.minStep { continue }
            out.append(p)
            last = p
        }
        return out
    }

    /// Linear interpolation of (distance, elevation) at every `spacing` metres, plus the end.
    static func resampled(_ known: [(Double, Double)], spacing: Double) -> [(Double, Double)] {
        guard let end = known.last?.0, let start = known.first?.0, end > start else { return known }
        var out: [(Double, Double)] = []
        var j = 0
        var x = start
        while x < end {
            while j + 1 < known.count - 1 && known[j + 1].0 < x { j += 1 }
            let (x0, y0) = known[j], (x1, y1) = known[j + 1]
            let f = x1 > x0 ? (x - x0) / (x1 - x0) : 0
            out.append((x, y0 + (y1 - y0) * min(max(f, 0), 1)))
            x += spacing
        }
        out.append(known[known.count - 1])
        return out
    }

    /// Centred moving average over `window` samples (at least 1).
    static func smoothed(_ samples: [(Double, Double)], window: Double) -> [(Double, Double)] {
        let half = max(0, Int((window / 2).rounded(.down)))
        guard half > 0, samples.count > 2 else { return samples }
        var prefix = [0.0]
        for s in samples { prefix.append(prefix.last! + s.1) }
        return samples.indices.map { i in
            let lo = max(0, i - half), hi = min(samples.count - 1, i + half)
            return (samples[i].0, (prefix[hi + 1] - prefix[lo]) / Double(hi - lo + 1))
        }
    }

    /// Ascent and descent with hysteresis: a climb is counted once the elevation has moved `threshold` metres from
    /// the last turning point, and then all of it since that turning point counts.
    static func climb(_ elevations: [Double], threshold: Double) -> (ascent: Double, descent: Double) {
        guard let first = elevations.first else { return (0, 0) }
        var anchor = first, extreme = first
        var low = first, high = first  // before the first move
        var trend = 0
        var up = 0.0, down = 0.0
        for e in elevations.dropFirst() {
            switch trend {
            case 1:
                if e > extreme {
                    extreme = e
                } else if extreme - e >= threshold {
                    up += extreme - anchor
                    anchor = extreme; extreme = e; trend = -1
                }
            case -1:
                if e < extreme {
                    extreme = e
                } else if e - extreme >= threshold {
                    down += anchor - extreme
                    anchor = extreme; extreme = e; trend = 1
                }
            default:
                // Before the first move: a climb starts from the lowest point so far, a descent from the highest.
                low = min(low, e); high = max(high, e)
                if e - low >= threshold { trend = 1; anchor = low; extreme = e }
                else if high - e >= threshold { trend = -1; anchor = high; extreme = e }
            }
        }
        if trend == 1 { up += extreme - anchor }
        if trend == -1 { down += anchor - extreme }
        return (up, down)
    }

    private static func thinned(_ profile: [ProfilePoint], max count: Int) -> [ProfilePoint] {
        guard profile.count > count else { return profile }
        let step = Double(profile.count - 1) / Double(count - 1)
        return (0..<count).map { profile[Int((Double($0) * step).rounded())] }
    }

    /// Day of the first timestamp, in `timeZone`.
    public static func day(of track: Track, timeZone: TimeZone = .current) -> DayDate? {
        guard let first = track.points.compactMap(\.time).min() else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return DayDate(first, calendar: calendar)
    }
}

// MARK: - Peaks along a track

public extension Track {
    /// Peaks from `candidates` the track passes within `radius` metres of, highest first.
    ///
    /// The points go into a grid of cells at least `radius` wide, so each peak is compared only with the points of
    /// its own and the 8 neighbouring cells: a long ride across a mountain range (tens of thousands of points and
    /// peaks) stays fast.
    func peaksPassed(_ candidates: [PeakInfo], radius: Double = 75) -> [PeakInfo] {
        let pts = points
        guard !pts.isEmpty, !candidates.isEmpty else { return [] }
        let cellLat = 1.05 * radius / 111_320  // a little wider than `radius`: rounding and the earth's shape
        // One longitude scale for the whole track, from its most poleward point: cells are then at least `radius`
        // wide everywhere on it.
        let maxLat = pts.map { abs($0.coordinate.latitude) }.max() ?? 0
        let cellLon = cellLat / max(0.05, cos(min(maxLat, 89) * .pi / 180))
        struct Cell: Hashable { var lat: Int; var lon: Int }
        func cell(_ c: GeoCoordinate) -> Cell {
            Cell(lat: Int((c.latitude / cellLat).rounded(.down)), lon: Int((c.longitude / cellLon).rounded(.down)))
        }
        var grid: [Cell: [GeoCoordinate]] = [:]
        for p in pts { grid[cell(p.coordinate), default: []].append(p.coordinate) }
        return candidates.filter { peak in
            let c = cell(peak.coordinate)
            for dLat in -1...1 {
                for dLon in -1...1 {
                    if let near = grid[Cell(lat: c.lat + dLat, lon: c.lon + dLon)],
                       near.contains(where: { Geo.distance($0, peak.coordinate) <= radius }) {
                        return true
                    }
                }
            }
            return false
        }
        .sorted { ($0.elevation ?? 0) > ($1.elevation ?? 0) }
    }
}

// MARK: - Duplicate peaks

public extension PeakInfo {
    /// Within this distance (metres), two peaks with the same name are the same summit.
    static let duplicateRadius = 300.0

    /// `peaks` without second copies of a summit: the same name (ignoring case and accents) within
    /// `duplicateRadius`. Happens across overlapping country packs built from different data (one has the
    /// Wikidata ID, the other the OSM one) and where the sources list a summit twice. Keeps the copy with a
    /// Wikidata ID, else the more important one; the order of the kept peaks is unchanged.
    static func deduplicated(_ peaks: [PeakInfo]) -> [PeakInfo] {
        func key(_ p: PeakInfo) -> String {
            p.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .trimmingCharacters(in: .whitespaces)
        }
        func better(_ a: PeakInfo, than b: PeakInfo) -> Bool {
            let aWD = a.id.hasPrefix("wd:"), bWD = b.id.hasPrefix("wd:")
            if aWD != bWD { return aWD }
            if a.importance != b.importance { return a.importance > b.importance }
            return a.elevation != nil && b.elevation == nil
        }
        var kept: [PeakInfo?] = []
        var byName: [String: [Int]] = [:]
        for p in peaks {
            let k = key(p)
            if let i = byName[k]?.first(where: { kept[$0].map { Geo.distance($0.coordinate, p.coordinate) <= duplicateRadius } ?? false }) {
                if better(p, than: kept[i]!) { kept[i] = p }
                continue
            }
            byName[k, default: []].append(kept.count)
            kept.append(p)
        }
        return kept.compactMap { $0 }
    }
}
