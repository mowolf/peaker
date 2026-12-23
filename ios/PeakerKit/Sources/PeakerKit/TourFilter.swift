import Foundation

/// Narrows a list of tours (the peak book, an import's review) by where they went, when, what was done, and when
/// they were last edited. Within the places and the activities one match is enough; the
/// criteria all have to hold.
public struct TourFilter: Equatable, Sendable {
    public enum Place: Hashable, Sendable {
        /// ISO code; nil: at sea, or not known.
        case country(String?)
        /// nil: no named region.
        case region(String?, country: String?)
        case peak(String)
    }

    public enum Period: Hashable, Sendable {
        case any, thisYear, last12Months
        /// Both days included, in either order.
        case between(DayDate, DayDate)
    }

    public enum Edited: Hashable, Sendable, CaseIterable {
        case any, today, last7Days, last30Days

        /// Days before today that still count.
        var days: Int {
            switch self {
            case .any, .today: 0
            case .last7Days: 6
            case .last30Days: 29
            }
        }
    }

    /// A place a tour went to: a peak, or (tours without one) where its track starts.
    public struct Stop: Hashable, Sendable {
        public var peakID: String?
        public var name: String
        public var country: String?
        public var region: String?

        public init(peakID: String?, name: String, country: String?, region: String?) {
            self.peakID = peakID; self.name = name; self.country = country; self.region = region
        }
    }

    /// What the filter looks at in a tour.
    public struct Item: Sendable {
        public var day: DayDate?
        public var edited: Date?
        public var stops: [Stop]
        /// Empty: not known.
        public var activities: [ActivityKind]

        public init(day: DayDate?, edited: Date?, stops: [Stop], activities: [ActivityKind] = []) {
            self.day = day; self.edited = edited; self.stops = stops; self.activities = activities
        }
    }

    public var places: Set<Place> = []
    public var period = Period.any
    public var edited = Edited.any
    /// `other`: tours whose activity isn't known.
    public var activities: Set<ActivityKind> = []

    public init() {}

    public var isActive: Bool { self != TourFilter() }

    public func matches(_ item: Item, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        matchesPlace(item) && matchesActivity(item) && matchesPeriod(item.day, today: DayDate(now, calendar: calendar))
            && matchesEdited(item.edited, now: now, calendar: calendar)
    }

    private func matchesPlace(_ item: Item) -> Bool {
        guard !places.isEmpty else { return true }
        return item.stops.contains { stop in
            places.contains(.country(stop.country)) || places.contains(.region(stop.region, country: stop.country))
                || (stop.peakID.map { places.contains(.peak($0)) } ?? false)
        }
    }

    private func matchesActivity(_ item: Item) -> Bool {
        activities.isEmpty || !activities.isDisjoint(with: item.activities.isEmpty ? [.other] : item.activities)
    }

    private func matchesPeriod(_ day: DayDate?, today: DayDate) -> Bool {
        if period == .any { return true }
        guard let day else { return false }
        switch period {
        case .any: return true
        case .thisYear: return day.year == today.year
        case .last12Months:
            // The same day last year isn't within the last 12 months any more.
            return day <= today && (day.year == today.year
                || (day.year == today.year - 1 && (day.month, day.day) > (today.month, today.day)))
        case .between(let a, let b): return day >= min(a, b) && day <= max(a, b)
        }
    }

    private func matchesEdited(_ date: Date?, now: Date, calendar: Calendar) -> Bool {
        guard edited != .any else { return true }
        guard let date, let from = calendar.date(byAdding: .day, value: -edited.days, to: calendar.startOfDay(for: now))
        else { return false }
        return date >= from
    }

    // MARK: - The activities and places to choose from

    /// The activities in `items`, with the number of tours; `other` for those without one.
    public static func activities(of items: [Item]) -> [(kind: ActivityKind, count: Int)] {
        var counts: [ActivityKind: Int] = [:]
        for item in items {
            for kind in item.activities.isEmpty ? [.other] : Set(item.activities) { counts[kind, default: 0] += 1 }
        }
        return ActivityKind.allCases.compactMap { kind in counts[kind].map { (kind, $0) } }
    }

    public struct Country: Sendable, Equatable {
        /// ISO code; nil: unknown (at sea, or no coordinates).
        public var code: String?
        /// By name; tours in no named region last.
        public var regions: [Region]
        /// Tours, each counted once.
        public var count: Int
    }

    public struct Region: Sendable, Equatable {
        public var name: String?
        /// By name.
        public var peaks: [Peak]
        public var count: Int
    }

    public struct Peak: Sendable, Equatable {
        public var id: String
        public var name: String
        public var count: Int
    }

    /// The countries, regions and peaks of `items`, the countries with the most tours first.
    public static func countries(of items: [Item]) -> [Country] {
        struct RegionKey: Hashable { var country: String?; var name: String? }
        struct PeakKey: Hashable { var region: RegionKey; var id: String }
        var countries: [String?: Int] = [:], regions: [RegionKey: Int] = [:], peaks: [PeakKey: Int] = [:]
        var names: [String: String] = [:]
        for item in items {
            for country in Set(item.stops.map(\.country)) { countries[country, default: 0] += 1 }
            for region in Set(item.stops.map { RegionKey(country: $0.country, name: $0.region) }) {
                regions[region, default: 0] += 1
            }
            for stop in Set(item.stops) {
                guard let id = stop.peakID else { continue }
                peaks[PeakKey(region: RegionKey(country: stop.country, name: stop.region), id: id), default: 0] += 1
                if names[id] == nil { names[id] = stop.name }
            }
        }
        func goesFirst(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        let peaksByRegion = Dictionary(grouping: peaks, by: \.key.region)
        let regionsByCountry = Dictionary(grouping: regions, by: \.key.country)
        return countries.map { code, count in
            let inside = (regionsByCountry[code] ?? []).map { key, count in
                Region(name: key.name,
                       peaks: (peaksByRegion[key] ?? [])
                           .map { Peak(id: $0.key.id, name: names[$0.key.id] ?? $0.key.id, count: $0.value) }
                           .sorted { $0.name == $1.name ? $0.id < $1.id : goesFirst($0.name, $1.name) },
                       count: count)
            }
            .sorted { a, b in
                guard let x = a.name, let y = b.name else { return a.name != nil }
                return goesFirst(x, y)
            }
            return Country(code: code, regions: inside, count: count)
        }
        .sorted { a, b in
            if (a.code == nil) != (b.code == nil) { return b.code == nil }
            return a.count == b.count ? (a.code ?? "") < (b.code ?? "") : a.count > b.count
        }
    }
}
