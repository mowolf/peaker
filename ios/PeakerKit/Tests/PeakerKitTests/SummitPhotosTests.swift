import Foundation
import Testing
@testable import PeakerKit

struct SummitPhotosTests {
    let berlin = TimeZone(identifier: "Europe/Berlin")!
    let summit = PeakInfo(id: "wd:Q1", name: "Spitze", coordinate: GeoCoordinate(latitude: 47.5, longitude: 12.3),
                          elevation: 2039, importance: 1)
    let neighbour = PeakInfo(id: "osm:n2", name: "Nachbar", coordinate: GeoCoordinate(latitude: 47.51, longitude: 12.3),
                             elevation: 1900, importance: 0.5)

    /// A photo `north` metres north of a peak, `below` metres under it.
    func shot(_ id: String, _ peak: PeakInfo, _ date: String, north: Double = 10, below: Double? = 5) -> SummitPhotos.Shot {
        .init(id: id, coordinate: GeoCoordinate(latitude: peak.coordinate.latitude + north / 111_320,
                                                longitude: peak.coordinate.longitude),
              date: ISO8601DateFormatter().date(from: date)!, altitude: below.map { (peak.elevation ?? 0) - $0 })
    }

    func outings(_ shots: [SummitPhotos.Shot], lift: Set<String> = [], peaks: [PeakInfo]? = nil)
        -> (outings: [SummitPhotos.Outing], homes: Int) {
        SummitPhotos.outings(SummitPhotos.matches(shots, peaks: peaks ?? [summit, neighbour]), withLift: lift,
                             timeZone: berlin)
    }

    @Test func matchesOnlyPhotosAtTheSummit() {
        let day = "2024-08-14T10:00:00Z"
        let found = SummitPhotos.matches([
            shot("top", summit, day), shot("edge", summit, day, north: 95), shot("far", summit, day, north: 130),
            shot("below", summit, day, north: 60, below: 120), shot("noHeight", summit, day, below: nil),
        ], peaks: [neighbour, summit])
        #expect(found.map(\.shot.id) == ["top", "edge", "noHeight"])
        #expect(found.map(\.hasHeight) == [true, true, false])
        #expect(found.allSatisfy { $0.peak.id == "wd:Q1" })
        // Two tops close together: the nearer one.
        var second = summit
        second = PeakInfo(id: "osm:n3", name: "Vorgipfel", coordinate: GeoCoordinate(latitude: 47.5007, longitude: 12.3),
                          elevation: 2030, importance: 0)
        #expect(SummitPhotos.matches([shot("a", summit, day, north: 70)], peaks: [summit, second])[0].peak.id == "osm:n3")
    }

    @Test func boxesCoverEveryPeakInReach() {
        // Either side of a cell's edge, south of the equator, west of Greenwich, and far north.
        let places = [(47.5, 12.3), (47.49999, 12.35), (-13.16, -72.55), (0.00001, -0.00001), (78.2, 15.6)]
        for (lat, lon) in places {
            let shots = [SummitPhotos.Shot(id: "s", coordinate: GeoCoordinate(latitude: lat, longitude: lon), date: .now, altitude: nil)]
            let boxes = SummitPhotos.boxes(around: shots)
            #expect(boxes.count == 1)
            for (north, east) in [(99.0, 0.0), (-99, 0), (0, 99), (0, -99)] {
                let c = GeoCoordinate(latitude: lat + north / 111_320,
                                      longitude: lon + east / (111_320 * cos(lat * .pi / 180)))
                #expect(boxes.contains { $0.contains(c) })
                let peak = PeakInfo(id: "p", name: "P", coordinate: c, elevation: nil, importance: 0)
                #expect(SummitPhotos.matches(shots, peaks: [peak]).count == 1)
            }
        }
        // Neighbouring places share a box.
        let row = (0..<10).map { shot("\($0)", summit, "2024-08-14T10:00:00Z") }.enumerated().map { i, s in
            var s = s; s.coordinate.longitude += Double(i) * 0.05; return s
        }
        #expect(SummitPhotos.boxes(around: row).count == 1)
    }

    @Test func oneOutingPerDay() {
        let (found, homes) = outings([
            shot("c", neighbour, "2024-08-14T13:00:00Z"), shot("a", summit, "2024-08-14T10:00:00Z"),
            shot("b", summit, "2024-08-14T10:05:00Z"), shot("d", neighbour, "2024-08-14T13:01:00Z"),
            shot("e", summit, "2025-07-01T09:00:00Z"),
        ])
        #expect(homes == 0 && found.count == 2)
        #expect(found[0].day == DayDate(year: 2024, month: 8, day: 14))
        #expect(found[0].peaks.map(\.id) == ["wd:Q1", "osm:n2"])  // highest first
        #expect(found[0].matches.map(\.shot.id) == ["a", "b", "c", "d"])
        #expect(found[0].keys == ["photo:2024-08-14/wd:Q1", "photo:2024-08-14/osm:n2"])
        #expect(found[0].doubts.isEmpty)
        #expect(found[1].doubts == [.onePhoto])
    }

    @Test func doubts() {
        let two = [shot("a", summit, "2024-08-14T10:00:00Z"), shot("b", summit, "2024-08-14T10:05:00Z")]
        #expect(outings(two, lift: ["wd:Q1"]).outings[0].doubts == [.lift])
        #expect(outings(two, lift: ["osm:n2"]).outings[0].doubts.isEmpty)
        #expect(outings(two.map { var s = $0; s.altitude = nil; return s }).outings[0].doubts == [.noHeight])
        // One photo with a height is enough beside others without.
        var mixed = two
        mixed[1].altitude = nil
        #expect(outings(mixed).outings[0].doubts.isEmpty)
        // A second summit with a single photo: the outing isn't clear as a whole.
        #expect(outings(two + [shot("c", neighbour, "2024-08-14T13:00:00Z")]).outings[0].doubts == [.onePhoto])
    }

    @Test func homesAreLeftOutAndFavouritesDoubted() {
        func days(_ peak: PeakInfo, _ count: Int, hour: String) -> [SummitPhotos.Shot] {
            (1...count).flatMap { d in
                ["00", "10"].map { shot("\(peak.id)-\(d)-\($0)", peak, String(format: "2024-06-%02dT%@:%@:00Z", d, hour, $0)) }
            }
        }
        // Ten summer days on a favourite mountain: listed, not picked. Seven: ordinary climbs.
        #expect(outings(days(summit, 10, hour: "09")).outings.allSatisfy { $0.doubts == [.often] })
        #expect(outings(days(summit, 7, hour: "09")).outings.allSatisfy { $0.doubts.isEmpty })
        // Also there late in the evening on several days: a home. Another summit on one of those days stays.
        let home = days(summit, 10, hour: "09") + days(summit, 3, hour: "21")  // 23:00 in Berlin
        let climb = [shot("x", neighbour, "2024-06-02T09:00:00Z"), shot("y", neighbour, "2024-06-02T09:10:00Z")]
        let (found, homes) = outings(home + climb)
        #expect(homes == 1 && found.count == 1)
        #expect(found[0].peaks.map(\.id) == ["osm:n2"] && found[0].doubts.isEmpty)
    }

    @Test func dayOfPhotosFarFromHome() {
        // Peru, 19:30 on the 14th by the sun: past midnight in Berlin.
        let far = PeakInfo(id: "wd:Q9", name: "Cerro", coordinate: GeoCoordinate(latitude: -9.1, longitude: -77.6),
                           elevation: 5000, importance: 1)
        #expect(outings([shot("a", far, "2024-08-15T00:30:00Z")], peaks: [far]).outings[0].day == DayDate(year: 2024, month: 8, day: 14))
        // At home the clock counts, summer time included: 00:30 is the new day.
        #expect(outings([shot("a", summit, "2024-08-14T22:30:00Z")]).outings[0].day == DayDate(year: 2024, month: 8, day: 15))
    }

    @Test func picksPhotosOfEverySummit() {
        let many = (0..<20).map { shot("s\($0)", summit, String(format: "2024-08-14T10:%02d:00Z", $0)) }
            + [shot("n", neighbour, "2024-08-14T13:00:00Z")]
        let outing = outings(many).outings[0]
        let picks = outing.picks(limit: 5)
        #expect(picks.count == 5 && Set(picks.map(\.id)).count == 5)
        #expect(picks.last?.id == "n")
        #expect(picks.map(\.date) == picks.map(\.date).sorted())
        #expect(picks.contains { $0.id == "s0" })  // spread over the day, not five of the same minute
        #expect(outing.picks(limit: 50).count == 21)
    }

    @Test func largeLibraryStaysFast() {
        // 100,000 photos around 5,000 peaks.
        let peaks = (0..<5000).map { i in
            PeakInfo(id: "p\(i)", name: "P", coordinate: GeoCoordinate(latitude: 46 + Double(i / 100) * 0.02, longitude: 9 + Double(i % 100) * 0.03),
                     elevation: 2000, importance: 0)
        }
        let start = Date(timeIntervalSince1970: 1_600_000_000)
        let shots = (0..<100_000).map { i in
            SummitPhotos.Shot(id: "\(i)", coordinate: GeoCoordinate(latitude: 46 + Double(i % 997) * 0.001, longitude: 9 + Double(i % 2999) * 0.001),
                              date: start + Double(i) * 1000, altitude: 2000)
        }
        let time = ContinuousClock().measure {
            _ = SummitPhotos.boxes(around: shots)
            _ = outings(shots, peaks: peaks)
        }
        #expect(time < .seconds(20))  // well under a second in a release build
    }
}
