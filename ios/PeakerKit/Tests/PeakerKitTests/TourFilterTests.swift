import Foundation
import Testing
@testable import PeakerKit

struct TourFilterTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }
    /// 23 December 2026, 15:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_798_038_000)

    private let zugspitze = TourFilter.Stop(peakID: "z", name: "Zugspitze", country: "DE", region: "Wetterstein")
    private let dreitor = TourFilter.Stop(peakID: "d", name: "Dreitorspitze", country: "DE", region: "Wetterstein")
    private let kleinkaiser = TourFilter.Stop(peakID: "k", name: "Kleinkaiser", country: "AT", region: "Kaisergebirge")
    private let start = TourFilter.Stop(peakID: nil, name: "", country: "AT", region: nil)

    private func item(_ day: String?, _ stops: [TourFilter.Stop] = [], edited: Date? = nil) -> TourFilter.Item {
        .init(day: day.flatMap { DayDate($0) }, edited: edited, stops: stops)
    }

    private func matches(_ filter: TourFilter, _ item: TourFilter.Item) -> Bool {
        filter.matches(item, now: now, calendar: calendar)
    }

    @Test func emptyFilterMatchesAll() {
        #expect(!TourFilter().isActive)
        #expect(matches(TourFilter(), item(nil)))
    }

    @Test func places() {
        var filter = TourFilter()
        filter.places = [.country("AT")]
        #expect(filter.isActive)
        #expect(matches(filter, item("2026-08-14", [kleinkaiser])))
        #expect(matches(filter, item("2026-08-14", [start])))
        #expect(matches(filter, item("2026-08-14", [zugspitze, kleinkaiser])))
        #expect(!matches(filter, item("2026-08-14", [zugspitze])))
        #expect(!matches(filter, item("2026-08-14")))
        filter.places = [.region("Wetterstein", country: "DE")]
        #expect(matches(filter, item(nil, [dreitor])) && !matches(filter, item(nil, [kleinkaiser])))
        // The part of a region in another country is its own.
        filter.places = [.region("Wetterstein", country: "AT")]
        #expect(!matches(filter, item(nil, [dreitor])))
        filter.places = [.region(nil, country: "AT")]
        #expect(matches(filter, item(nil, [start])) && !matches(filter, item(nil, [kleinkaiser])))
        filter.places = [.peak("z"), .peak("k")]
        #expect(matches(filter, item(nil, [kleinkaiser])) && !matches(filter, item(nil, [dreitor])))
    }

    @Test func periods() throws {
        var filter = TourFilter()
        filter.period = .thisYear
        #expect(matches(filter, item("2026-01-01")) && !matches(filter, item("2025-12-31")) && !matches(filter, item(nil)))
        filter.period = .last12Months
        #expect(matches(filter, item("2025-12-24")) && matches(filter, item("2026-12-23")))
        #expect(!matches(filter, item("2025-12-23")) && !matches(filter, item("2026-12-24")))
        let a = try #require(DayDate("2020-05-01")), b = try #require(DayDate("2021-05-01"))
        for period in [TourFilter.Period.between(a, b), .between(b, a)] {
            filter.period = period
            #expect(matches(filter, item("2020-05-01")) && matches(filter, item("2021-05-01")))
            #expect(!matches(filter, item("2021-05-02")) && !matches(filter, item(nil)))
        }
    }

    @Test func edited() {
        var filter = TourFilter()
        filter.edited = .today
        #expect(matches(filter, item(nil, edited: now.addingTimeInterval(-14 * 3600))))
        #expect(!matches(filter, item(nil, edited: now.addingTimeInterval(-16 * 3600))))
        #expect(!matches(filter, item(nil)))
        filter.edited = .last7Days
        #expect(matches(filter, item(nil, edited: now.addingTimeInterval(-6 * 86_400))))
        #expect(!matches(filter, item(nil, edited: now.addingTimeInterval(-7 * 86_400))))
        // All criteria together.
        filter.period = .thisYear
        #expect(!matches(filter, item("2025-08-14", edited: now)) && matches(filter, item("2026-08-14", edited: now)))
    }

    @Test func groupsPlaces() {
        let unknown = TourFilter.Stop(peakID: "x", name: "X", country: nil, region: nil)
        let found = TourFilter.countries(of: [item(nil, [zugspitze, dreitor]), item(nil, [zugspitze]), item(nil, [kleinkaiser]),
                                              item(nil, [start]), item(nil, [start]), item(nil, [unknown])])
        #expect(found.map(\.code) == ["AT", "DE", nil])
        #expect(found.map(\.count) == [3, 2, 1])
        #expect(found[0].regions.map(\.name) == ["Kaisergebirge", nil])
        #expect(found[0].regions[1].peaks.isEmpty && found[0].regions[1].count == 2)
        #expect(found[1].regions.map(\.count) == [2])
        #expect(found[1].regions[0].peaks.map(\.name) == ["Dreitorspitze", "Zugspitze"])
        #expect(found[1].regions[0].peaks.map(\.count) == [1, 2])
    }
}
