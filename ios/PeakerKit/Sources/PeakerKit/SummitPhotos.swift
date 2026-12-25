import Foundation

/// Past climbs from the photo library (RV-12): photos taken at a summit, by their place, date and height alone.
///
/// `matches` finds the photos at a peak, `outings` groups them into days. A photo can't tell how its owner got there,
/// or whether they stood on the top or a few metres below: what isn't clear carries a `Doubt` and is only offered.
public enum SummitPhotos {
    /// What is read of a photo.
    public struct Shot: Sendable, Equatable {
        /// The photo library's identifier.
        public var id: String
        public var coordinate: GeoCoordinate
        public var date: Date
        /// Metres; nil where the photo has none.
        public var altitude: Double?

        public init(id: String, coordinate: GeoCoordinate, date: Date, altitude: Double?) {
            self.id = id; self.coordinate = coordinate; self.date = date; self.altitude = altitude
        }
    }

    public struct Match: Sendable {
        public var shot: Shot
        public var peak: PeakInfo
        /// Photo and peak both have a height, and they agree (where they don't, there is no match).
        public var hasHeight: Bool
    }

    /// Why an outing is offered but not picked.
    public enum Doubt: String, Sendable, CaseIterable {
        /// Photos were taken there on many days: a viewpoint near home rather than so many climbs?
        case often
        /// Reached by lift or road, going by what stands on the top.
        case lift
        /// No height to tell the summit from the ground beside it.
        case noHeight
        case onePhoto
    }

    /// The summits photographed on one day.
    public struct Outing: Sendable {
        public var day: DayDate
        /// Highest first.
        public var peaks: [PeakInfo]
        /// In the order they were taken.
        public var matches: [Match]
        public var doubts: Set<Doubt>

        public var start: Date? { matches.first?.shot.date }

        /// One key per summit and day, the same in every scan whatever photos are added or deleted
        /// ("photo:2026-08-14/wd:Q1374"): for `ImportLog.seen` and `PeakEntry.importedFrom`.
        public var keys: [String] { peaks.map { "photo:\(day)/\($0.id)" } }

        /// At most `limit` photos for the entry: one of every summit first (the highest summits if there are too
        /// many), the rest spread over the day. In the order they were taken.
        public func picks(limit: Int) -> [Shot] {
            guard matches.count > limit else { return matches.map(\.shot) }
            var chosen = Set<Int>()
            for peak in peaks.prefix(limit) {
                let own = matches.indices.filter { matches[$0].peak.id == peak.id }
                if !own.isEmpty { chosen.insert(own[own.count / 2]) }
            }
            // The photo furthest (in the day's order) from those chosen, until there are enough.
            while chosen.count < limit {
                let next = matches.indices.filter { !chosen.contains($0) }.max { a, b in
                    func gap(_ i: Int) -> Int { chosen.map { abs($0 - i) }.min() ?? .max }
                    return gap(a) < gap(b)
                }
                guard let next else { break }
                chosen.insert(next)
            }
            return chosen.sorted().map { matches[$0].shot }
        }
    }

    /// Metres from the summit within which a photo counts as taken on it.
    public static let radius = 100.0
    /// Metres the photo's height may differ from the peak's.
    public static let heightTolerance = 80.0
    /// From this many days on, a peak is `often` photographed, …
    static let oftenDays = 8
    /// … and taken for a home (left out) if photos were taken at night on this many of them.
    static let homeNights = 3

    // MARK: - Matching

    /// Boxes to look for peaks in: around the photos, as few as cover them closely (a library has tens of thousands
    /// of photos in some hundred places).
    public static func boxes(around shots: [Shot]) -> [GeoBox] {
        let cell = 0.05
        var rows: [Int: Set<Int>] = [:]
        for s in shots {
            rows[Int((s.coordinate.latitude / cell).rounded(.down)), default: []]
                .insert(Int((s.coordinate.longitude / cell).rounded(.down)))
        }
        var out: [GeoBox] = []
        for (row, columns) in rows.sorted(by: { $0.key < $1.key }) {
            let south = Double(row) * cell, north = south + cell
            let (dLat, dLon) = reach(latitude: max(abs(south), abs(north)))
            var run: (first: Int, last: Int)?
            func close() {
                guard let run else { return }
                out.append(GeoBox(south: south - dLat, north: north + dLat, west: Double(run.first) * cell - dLon,
                                  east: Double(run.last + 1) * cell + dLon))
            }
            for column in columns.sorted() {
                if let r = run, column == r.last + 1 {
                    run = (r.first, column)
                } else {
                    close()
                    run = (column, column)
                }
            }
            close()
        }
        return out
    }

    /// Degrees that `radius` metres span at a latitude (a little more, for rounding and the Earth's shape).
    private static func reach(latitude: Double) -> (lat: Double, lon: Double) {
        let lat = 1.05 * radius / 111_320
        return (lat, lat / max(0.01, cos(min(latitude, 89.4) * .pi / 180)))
    }

    /// The photos taken at one of `peaks`, each with the closest peak whose height fits.
    public static func matches(_ shots: [Shot], peaks: [PeakInfo]) -> [Match] {
        struct Cell: Hashable { var lat: Int; var lon: Int }
        let size = 0.01
        func index(_ degrees: Double) -> Int { Int((degrees / size).rounded(.down)) }
        var grid: [Cell: [PeakInfo]] = [:]
        for p in peaks { grid[Cell(lat: index(p.coordinate.latitude), lon: index(p.coordinate.longitude)), default: []].append(p) }
        return shots.compactMap { shot in
            let c = shot.coordinate
            let (dLat, dLon) = reach(latitude: abs(c.latitude))
            var best: (peak: PeakInfo, distance: Double)?
            for lat in index(c.latitude - dLat)...index(c.latitude + dLat) {
                for lon in index(c.longitude - dLon)...index(c.longitude + dLon) {
                    for p in grid[Cell(lat: lat, lon: lon)] ?? [] {
                        let distance = Geo.distance(c, p.coordinate)
                        guard distance <= radius, distance < best?.distance ?? .infinity else { continue }
                        if let a = shot.altitude, let e = p.elevation, abs(a - e) > heightTolerance { continue }
                        best = (p, distance)
                    }
                }
            }
            return best.map { Match(shot: shot, peak: $0.peak, hasHeight: shot.altitude != nil && $0.peak.elevation != nil) }
        }
    }

    // MARK: - Days

    /// One outing per day, oldest first, without the peaks that look like a home. `homes`: how many those were.
    /// - Parameters:
    ///   - withLift: IDs of peaks that a lift or road seems to reach.
    ///   - timeZone: the user's; far from it a photo's day is told by the sun.
    public static func outings(_ matches: [Match], withLift: Set<String> = [], timeZone: TimeZone = .current)
        -> (outings: [Outing], homes: Int) {
        var days: [String: Set<DayDate>] = [:], nights: [String: Set<DayDate>] = [:]
        var byDay: [DayDate: [Match]] = [:]
        for m in matches {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone(at: m.shot, home: timeZone)
            let day = DayDate(m.shot.date, calendar: calendar)
            byDay[day, default: []].append(m)
            days[m.peak.id, default: []].insert(day)
            let hour = calendar.component(.hour, from: m.shot.date)
            if hour >= 22 || hour < 4 { nights[m.peak.id, default: []].insert(day) }
        }
        let often = Set(days.filter { $0.value.count >= oftenDays }.keys)
        let homes = often.filter { (nights[$0]?.count ?? 0) >= homeNights }
        let outings = byDay.keys.sorted().compactMap { day -> Outing? in
            let own = byDay[day]!.filter { !homes.contains($0.peak.id) }.sorted { $0.shot.date < $1.shot.date }
            guard !own.isEmpty else { return nil }
            let byPeak = Dictionary(grouping: own) { $0.peak.id }
            var doubts = Set<Doubt>()
            // Every summit has to be clear: the outing is picked as a whole.
            for (id, photos) in byPeak {
                if often.contains(id) { doubts.insert(.often) }
                if withLift.contains(id) { doubts.insert(.lift) }
                if !photos.contains(where: \.hasHeight) { doubts.insert(.noHeight) }
                if photos.count == 1 { doubts.insert(.onePhoto) }
            }
            let peaks = byPeak.values.map { $0[0].peak }
                .sorted { ($0.elevation ?? 0, $0.id) > ($1.elevation ?? 0, $1.id) }
            return Outing(day: day, peaks: peaks, matches: own, doubts: doubts)
        }
        return (outings, homes.count)
    }

    /// The user's time zone, or (more than 3 hours from the sun's time there) the one that goes with the longitude:
    /// a summit at noon in the Andes isn't the next day's.
    static func zone(at shot: Shot, home: TimeZone) -> TimeZone { zone(at: shot.coordinate, date: shot.date, home: home) }

    static func zone(at place: GeoCoordinate, date: Date, home: TimeZone) -> TimeZone {
        let solar = Int((place.longitude / 15).rounded()) * 3600
        guard abs(home.secondsFromGMT(for: date) - solar) > 3 * 3600 else { return home }
        return TimeZone(secondsFromGMT: solar) ?? home
    }
}
