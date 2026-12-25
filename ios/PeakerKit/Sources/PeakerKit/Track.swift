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

    /// All points, as a new array: for a count, the start or the bounds use the properties below.
    public var points: [Point] { segments.flatMap { $0 } }
    public var pointCount: Int { segments.reduce(0) { $0 + $1.count } }
    /// The first recorded time.
    public var start: Date? { segments.lazy.joined().lazy.compactMap(\.time).first }
    public var isEmpty: Bool { segments.isEmpty }
    /// Every point has a recorded elevation.
    public var hasElevations: Bool { !isEmpty && segments.allSatisfy { $0.allSatisfy { $0.elevation != nil } } }

    public var bounds: GeoBox? {
        guard let first = segments.first?.first else { return nil }
        var box = GeoBox(south: first.coordinate.latitude, north: first.coordinate.latitude,
                         west: first.coordinate.longitude, east: first.coordinate.longitude)
        for q in segments.lazy.joined() {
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
        let isRead = parser.parse()
        // Cut off (the recording app stopped): what is there counts. Broken in the middle, a part would pass as all.
        if isCutOff(data) {
            delegate.closeOpenParts()
            if let track = track(from: delegate), track.points.count > 1 { return track }
        }
        guard isRead else {
            throw Failure.unreadable(parser.parserError?.localizedDescription ?? "invalid XML")
        }
        guard let track = track(from: delegate) else { throw Failure.noTrack }
        return track
    }

    private static func track(from delegate: Delegate) -> Track? {
        let segments = delegate.trackSegments.allSatisfy(\.isEmpty) ? delegate.routeSegments : delegate.trackSegments
        let track = Track(name: delegate.name, type: delegate.type, segments: segments)
        return track.isEmpty ? nil : track
    }

    /// The file ends before its outermost element does.
    private static func isCutOff(_ data: Data) -> Bool {
        let end = String(decoding: data.suffix(200), as: UTF8.self).lowercased()
        return !["gpx", "kml", "trainingcenterdatabase"].contains {
            end.range(of: "</([a-z0-9]+:)?\($0)", options: .regularExpression) != nil
        }
    }

    /// ISO 8601 times as GPX/KML write them: with or without fractional seconds, `Z` or an offset.
    ///
    /// Every point of a track has one, so the usual forms are read by hand (`fastDate`): an `ISO8601DateFormatter`
    /// per point made a long track take seconds to open. Anything else goes through the formatter.
    static func date(_ text: String) -> Date? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = fastDate(t) { return d }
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

    /// "YYYY-MM-DDThh:mm:ss", optionally with a fraction (".5", ",123") and a zone ("Z", "+02:00", "+0200",
    /// "+02"); without a zone it is UTC. Nil for anything else (the caller then tries the formatter).
    static func fastDate(_ text: String) -> Date? {
        var text = text
        return text.withUTF8 { fastDate($0) }
    }

    private static func fastDate(_ b: UnsafeBufferPointer<UInt8>) -> Date? {
        let n = b.count
        func digits(_ at: Int, _ count: Int) -> Int? {
            guard at + count <= n else { return nil }
            var v = 0
            for i in at..<(at + count) {
                let c = b[i]
                guard c >= 48, c <= 57 else { return nil }
                v = v * 10 + Int(c - 48)
            }
            return v
        }
        guard n >= 19, b[4] == 45, b[7] == 45, b[10] == 84, b[13] == 58, b[16] == 58,  // - - T : :
              let year = digits(0, 4), let month = digits(5, 2), let day = digits(8, 2),
              let hour = digits(11, 2), let minute = digits(14, 2), let second = digits(17, 2),
              (1...12).contains(month), hour < 24, minute < 60, second < 60
        else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let monthDays = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        guard (1...monthDays).contains(day) else { return nil }

        var i = 19
        var fraction = 0.0
        if i < n, b[i] == 46 || b[i] == 44 {  // . or ,
            i += 1
            var scale = 0.1
            let start = i
            while i < n, b[i] >= 48, b[i] <= 57 {
                fraction += Double(b[i] - 48) * scale
                scale /= 10
                i += 1
            }
            guard i > start else { return nil }
        }
        var offset = 0
        if i < n {
            switch b[i] {
            case 90, 122:  // Z z
                i += 1
            case 43, 45:  // + -
                let sign = b[i] == 45 ? -1 : 1
                i += 1
                guard let h = digits(i, 2), h < 24 else { return nil }
                i += 2
                var m = 0
                if i < n {
                    if b[i] == 58 { i += 1 }
                    guard let mm = digits(i, 2), mm < 60 else { return nil }
                    m = mm
                    i += 2
                }
                offset = sign * (h * 3600 + m * 60)
            default:
                return nil
            }
        }
        guard i == n else { return nil }

        // Days since 1970-01-01 (proleptic Gregorian; H. Hinnant's days_from_civil).
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        let seconds = days * 86_400 + hour * 3600 + minute * 60 + second - offset
        return Date(timeIntervalSince1970: Double(seconds) + fraction)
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

        /// The file ended in the middle: keep the points of what was still open (GPX and TCX).
        func closeOpenParts() {
            trackSegments += [segment, tcxSegment]
            routeSegments.append(route)
            segment = []
            tcxSegment = []
            route = []
        }

        private static func local(_ name: String) -> String {
            name.split(separator: ":").last.map(String.init) ?? name
        }

        /// A number; nil also for "NaN", which some apps write where there is no height.
        private static func finite(_ text: some StringProtocol) -> Double? {
            Double(text).flatMap { $0.isFinite ? $0 : nil }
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
                point?.elevation = Self.finite(value)
            case "time" where point != nil:
                point?.time = TrackParser.date(value)
            case "type" where parent == "trk" && type == nil:
                if !value.isEmpty { type = value }
            case "LatitudeDegrees" where tcxPoint != nil: tcxPoint?.lat = Double(value)
            case "LongitudeDegrees" where tcxPoint != nil: tcxPoint?.lon = Double(value)
            case "AltitudeMeters" where tcxPoint != nil: tcxPoint?.ele = Self.finite(value)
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
                let parts = value.split(whereSeparator: \.isWhitespace).compactMap(Self.finite)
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
                let parts = tuple.split(separator: ",").compactMap(Self.finite)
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

    /// Day of the first timestamp, in `timeZone` or, far from it, in the time of the place (as for summit photos).
    public static func day(of track: Track, timeZone: TimeZone = .current) -> DayDate? {
        guard let start = track.points.filter({ $0.time != nil }).min(by: { $0.time! < $1.time! }),
              let first = start.time else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = SummitPhotos.zone(at: start.coordinate, date: first, home: timeZone)
        return DayDate(first, calendar: calendar)
    }
}

// MARK: - Places along a track

public extension Track {
    /// Peaks from `candidates` the track reaches, highest first: those within `radius` metres, and those within
    /// `wideRadius` where the track also comes within `maxBelow` metres of the summit's height (a wide top, a summit
    /// cross or a recording off to the side). A path along the slope below a summit stays lower.
    func peaksPassed(_ candidates: [PeakInfo], radius: Double = 75, wideRadius: Double = 150,
                     maxBelow: Double = 40) -> [PeakInfo] {
        let wide = zip(candidates, firstPasses(of: candidates.map(\.coordinate), radius: wideRadius))
            .filter { $0.1 != nil }.map(\.0)
        let close = firstPasses(of: wide.map(\.coordinate), radius: radius)
        let pts = points
        return zip(wide, close).filter { peak, pass in
            if pass != nil { return true }
            guard let summit = peak.elevation else { return false }
            return pts.contains { p in
                guard let height = p.elevation, height >= summit - maxBelow else { return false }
                return Geo.distance(p.coordinate, peak.coordinate) <= wideRadius
            }
        }
        .map(\.0)
        .sorted { ($0.elevation ?? 0) > ($1.elevation ?? 0) }
    }

    /// Steps longer than this (metres) may be a pause or a jump: the straight line across isn't where anyone went.
    private static let longestStep = 300.0

    /// For each place, the index (in `points`) of the track's first point within `radius` metres of it, or of the
    /// point after the line that passes it (recordings may have a point only every 100 m); nil if the track doesn't
    /// pass it.
    ///
    /// The points go into a grid of cells at least `radius` wide, so each place is compared only with the points of
    /// its own and the 8 neighbouring cells: a long ride across a mountain range (tens of thousands of points and
    /// peaks) stays fast.
    func firstPasses(of places: [GeoCoordinate], radius: Double) -> [Int?] {
        guard !isEmpty, !places.isEmpty else { return places.map { _ in nil } }
        // The points, and more along the lines between them where they are far apart, each with its index.
        var pts: [(coordinate: GeoCoordinate, index: Int)] = []
        var index = 0
        for segment in segments {
            for (i, p) in segment.enumerated() {
                if i > 0 {
                    let a = segment[i - 1].coordinate, b = p.coordinate
                    let step = Geo.distance(a, b)
                    if step > radius / 3, step <= Self.longestStep, abs(b.longitude - a.longitude) < 180 {
                        let parts = Int((step / (radius / 3)).rounded(.up))
                        for k in 1..<max(parts, 1) {
                            let f = Double(k) / Double(parts)
                            pts.append((GeoCoordinate(latitude: a.latitude + (b.latitude - a.latitude) * f,
                                                      longitude: a.longitude + (b.longitude - a.longitude) * f), index))
                        }
                    }
                }
                pts.append((p.coordinate, index))
                index += 1
            }
        }
        let cellLat = 1.05 * radius / 111_320  // a little wider than `radius`: rounding and the earth's shape
        // One longitude scale for the whole track, from its most poleward point: cells are then at least `radius`
        // wide everywhere on it.
        let maxLat = pts.map { abs($0.coordinate.latitude) }.max() ?? 0
        let cellLon = cellLat / max(0.05, cos(min(maxLat, 89) * .pi / 180))
        struct Cell: Hashable { var lat: Int; var lon: Int }
        func cell(_ c: GeoCoordinate) -> Cell {
            Cell(lat: Int((c.latitude / cellLat).rounded(.down)), lon: Int((c.longitude / cellLon).rounded(.down)))
        }
        // Point indices per cell, in the track's order.
        var grid: [Cell: [Int]] = [:]
        for (i, p) in pts.enumerated() { grid[cell(p.coordinate), default: []].append(i) }
        return places.map { place in
            let c = cell(place)
            var first: Int?
            for dLat in -1...1 {
                for dLon in -1...1 {
                    guard let near = grid[Cell(lat: c.lat + dLat, lon: c.lon + dLon)],
                          let i = near.first(where: { Geo.distance(pts[$0].coordinate, place) <= radius }) else { continue }
                    first = min(first ?? pts[i].index, pts[i].index)
                }
            }
            return first
        }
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
