import Foundation
import Testing
@testable import PeakerKit

struct TrackParserTests {
    @Test func gpxTracksSegmentsAndTimes() throws {
        let gpx = """
            <?xml version="1.0" encoding="UTF-8"?>
            <gpx version="1.1" creator="test" xmlns="http://www.topografix.com/GPX/1/1">
              <metadata><time>2026-08-14T05:00:00Z</time></metadata>
              <wpt lat="47.0" lon="12.0"><ele>999</ele><name>Hut</name></wpt>
              <trk><name>Großvenediger</name>
                <trkseg>
                  <trkpt lat="47.10" lon="12.30"><ele>1500.5</ele><time>2026-08-14T06:00:00Z</time></trkpt>
                  <trkpt lat="47.11" lon="12.31"><ele>1600</ele><time>2026-08-14T06:30:00.500Z</time></trkpt>
                </trkseg>
                <trkseg>
                  <trkpt lat="47.12" lon="12.32"><ele>1700</ele><time>2026-08-14T08:00:00+02:00</time></trkpt>
                </trkseg>
              </trk>
              <rte><rtept lat="1" lon="1"/></rte>
            </gpx>
            """
        let track = try TrackParser.parse(Data(gpx.utf8))
        #expect(track.name == "Großvenediger")
        #expect(track.segments.count == 2)
        #expect(track.segments[0].count == 2 && track.segments[1].count == 1)
        #expect(track.segments[0][0].elevation == 1500.5)
        #expect(track.segments[0][0].time == Date(timeIntervalSince1970: 1_786_687_200))
        #expect(track.segments[0][1].time?.timeIntervalSince(track.segments[0][0].time!) == 1800.5)
        #expect(track.segments[1][0].time == track.segments[0][0].time)  // 08:00+02:00 = 06:00Z
        #expect(track.hasElevations)
    }

    @Test func gpxRouteFallback() throws {
        let gpx = #"<gpx><rte><name>Plan</name><rtept lat="46" lon="7"/><rtept lat="46.1" lon="7.1"/></rte></gpx>"#
        let track = try TrackParser.parse(Data(gpx.utf8))
        #expect(track.points.count == 2 && track.name == "Plan" && !track.hasElevations)
    }

    @Test func kmlLineStringAndGxTrack() throws {
        let kml = """
            <kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2">
              <Document><Placemark><name>Tour</name>
                <LineString><coordinates>
                  12.30,47.10,0 12.31,47.11,0
                  12.32,47.12,0
                </coordinates></LineString>
              </Placemark>
              <Placemark><gx:Track>
                <when>2026-08-14T06:00:00Z</when><when>2026-08-14T06:10:00Z</when>
                <gx:coord>12.30 47.10 1500</gx:coord><gx:coord>12.31 47.11 1550</gx:coord>
              </gx:Track></Placemark></Document>
            </kml>
            """
        let track = try TrackParser.parse(Data(kml.utf8))
        #expect(track.name == "Tour")
        #expect(track.segments.count == 2)
        #expect(track.segments[0].count == 3)
        #expect(track.segments[0].allSatisfy { $0.elevation == nil })  // all 0: clamped to ground
        #expect(track.segments[0][0].coordinate == GeoCoordinate(latitude: 47.10, longitude: 12.30))
        #expect(track.segments[1].map(\.elevation) == [1500, 1550])
        #expect(track.segments[1][1].time != nil)
    }

    @Test func failures() {
        #expect(throws: TrackParser.Failure.noTrack) { try TrackParser.parse(Data("<gpx></gpx>".utf8)) }
        #expect(throws: (any Error).self) { try TrackParser.parse(Data("not xml <".utf8)) }
    }
}

struct TrackStatsTests {
    /// Points heading north every `spacing` metres along `length`, elevation from `profile`, one per `secondsPerPoint`.
    private func track(length: Double, spacing: Double, secondsPerPoint: Double? = nil,
                       profile: (Double) -> Double?) -> Track {
        let start = GeoCoordinate(latitude: 47, longitude: 12)
        let count = Int(length / spacing)
        let points = (0...count).map { i -> Track.Point in
            let d = Double(i) * spacing
            return Track.Point(coordinate: Geo.destination(from: start, bearing: 0, distance: d), elevation: profile(d),
                               time: secondsPerPoint.map { Date(timeIntervalSince1970: Double(i) * $0) })
        }
        return Track(segments: [points])
    }

    /// 0→400 m, a real 40 m dip, up to 500 m, down to 0: 540 m up and 540 m down.
    private func twoSummits(_ d: Double) -> Double {
        if d <= 4000 { return d * 0.1 }
        if d <= 4400 { return 400 - (d - 4000) * 0.1 }
        if d <= 5800 { return 360 + (d - 4400) * 0.1 }
        return max(0, 500 - (d - 5800) * 0.1)
    }

    @Test func climbHysteresis() {
        #expect(TrackStats.climb([0, 10, 0, 10], threshold: 5) == (20, 10))
        #expect(TrackStats.climb([0, 3, 0, 3, 0], threshold: 5) == (0, 0))
        // A climb counts from the lowest point before it.
        #expect(TrackStats.climb([100, 97, 200], threshold: 5) == (103, 0))
    }

    @Test func intermediateDipCounts() {
        let stats = TrackStats(track(length: 10_800, spacing: 10, profile: twoSummits))
        #expect(abs(stats.ascent! - 540) <= 10)
        #expect(abs(stats.descent! - 540) <= 10)
        #expect(abs(stats.distance - 10.8) < 0.05)
        #expect(stats.highest?.elevation == 500)
        #expect(!stats.profile.isEmpty && stats.profile.count <= 400)
    }

    @Test func noiseDoesntCount() {
        var i = 0
        let flat = TrackStats(track(length: 2000, spacing: 10) { _ in i += 1; return i % 2 == 0 ? 3 : -3 })
        #expect(flat.ascent == 0 && flat.descent == 0)
        var j = 0
        let noisy = TrackStats(track(length: 10_800, spacing: 10) { d in j += 1; return twoSummits(d) + (j % 2 == 0 ? 3 : -3) })
        #expect(abs(noisy.ascent! - 540) <= 10)
    }

    @Test func densityDoesntMatter() {
        let dense = TrackStats(track(length: 10_800, spacing: 10, profile: twoSummits))
        let sparse = TrackStats(track(length: 10_800, spacing: 50, profile: twoSummits))
        #expect(abs(dense.ascent! - sparse.ascent!) <= 5)
        #expect(abs(dense.distance - sparse.distance) < 0.05)
    }

    @Test func demElevationsWhenMissing() {
        let t = track(length: 1000, spacing: 10) { _ in nil }
        #expect(TrackStats(t).ascent == nil)
        let start = GeoCoordinate(latitude: 47, longitude: 12)
        let withDEM = TrackStats(t) { c in Geo.distance(start, c) * 0.2 }  // 200 m up over 1 km
        #expect(abs(withDEM.ascent! - 200) <= 3)
    }

    @Test func timesAndPauses() {
        // 3 km at 1 m/s (a point every 10 s), then 10 minutes standing (jitter of 2 m), then 1 km more.
        let start = GeoCoordinate(latitude: 47, longitude: 12)
        var points: [Track.Point] = []
        var t = 0.0
        for i in 0...300 {
            points.append(Track.Point(coordinate: Geo.destination(from: start, bearing: 0, distance: Double(i) * 10),
                                      elevation: 1000, time: Date(timeIntervalSince1970: t)))
            t += 10
        }
        let stop = Geo.destination(from: start, bearing: 0, distance: 3000)
        for i in 0..<60 {
            points.append(Track.Point(coordinate: Geo.destination(from: stop, bearing: Double(i * 90), distance: 2),
                                      elevation: 1000, time: Date(timeIntervalSince1970: t)))
            t += 10
        }
        for i in 1...100 {
            points.append(Track.Point(coordinate: Geo.destination(from: stop, bearing: 0, distance: Double(i) * 10),
                                      elevation: 1000, time: Date(timeIntervalSince1970: t)))
            t += 10
        }
        let stats = TrackStats(Track(segments: [points]))
        #expect(abs(stats.distance - 4.0) < 0.03)
        #expect(stats.totalTime == Int(((t - 10) / 60).rounded()))
        #expect(abs(stats.movingTime! - 67) <= 3)  // 4000 s walking; the 10 min stop doesn't count
    }

    @Test func gpsJumpsAreDropped() {
        let start = GeoCoordinate(latitude: 47, longitude: 12)
        var points = (0...100).map { i in
            Track.Point(coordinate: Geo.destination(from: start, bearing: 0, distance: Double(i) * 10),
                        elevation: 1000, time: Date(timeIntervalSince1970: Double(i) * 10))
        }
        points[50].coordinate = Geo.destination(from: start, bearing: 90, distance: 2000)  // 2 km off in 10 s
        let stats = TrackStats(Track(segments: [points]))
        #expect(abs(stats.distance - 1.0) < 0.03)
    }

    @Test func staleFirstFixIsLeftOut() {
        // A fix 8.5 km away, 19 minutes before the recording starts: not 8.5 km of the tour, nor its time.
        let start = GeoCoordinate(latitude: 47, longitude: 12)
        var points = (0...100).map { i in
            Track.Point(coordinate: Geo.destination(from: start, bearing: 0, distance: Double(i) * 10),
                        elevation: 1000, time: Date(timeIntervalSince1970: 10_000 + Double(i) * 10))
        }
        points.insert(Track.Point(coordinate: Geo.destination(from: start, bearing: 180, distance: 8500),
                                  elevation: 500, time: Date(timeIntervalSince1970: 10_000 - 19 * 60)), at: 0)
        let track = Track(segments: [points])
        let stats = TrackStats(track)
        #expect(abs(stats.distance - 1.0) < 0.03)
        #expect(stats.totalTime == 17)
        #expect(stats.start?.coordinate == start)
        #expect(track.withoutJumps().points.count == 101)
        #expect(TrackLine(track)?.bounds.south ?? 0 >= 47 - 1e-9)
    }

    @Test func untimedRoutesAreNotSplit() {
        let route = Track(segments: [[Track.Point(coordinate: GeoCoordinate(latitude: 47, longitude: 12)),
                                      Track.Point(coordinate: GeoCoordinate(latitude: 47.2, longitude: 12))]])
        #expect(route.withoutJumps() == route)
        #expect(abs(TrackStats(route).distance - 22.2) < 0.1)
    }

    @Test func peaksPassed() {
        let t = track(length: 1000, spacing: 10) { _ in 1000 }
        let start = GeoCoordinate(latitude: 47, longitude: 12)
        let on = PeakInfo(id: "a", name: "On", coordinate: Geo.destination(from: start, bearing: 90, distance: 30),
                          elevation: 1000, importance: 1)
        let off = PeakInfo(id: "b", name: "Off", coordinate: Geo.destination(from: start, bearing: 90, distance: 500),
                           elevation: 2000, importance: 1)
        #expect(t.peaksPassed([on, off]).map(\.id) == ["a"])
    }

    @Test func peaksPassedBetweenPointsFarApart() {
        // A point every 200 m: a summit on the line between two of them is 100 m from both.
        let t = track(length: 1000, spacing: 200) { _ in 1000 }
        func peak(_ id: String, at: Double, aside: Double) -> PeakInfo {
            let on = Geo.destination(from: t.points[0].coordinate, bearing: 0, distance: at)
            return PeakInfo(id: id, name: id, coordinate: Geo.destination(from: on, bearing: 90, distance: aside),
                            elevation: 2000, importance: 1)
        }
        let line = Geo.distance(t.points[0].coordinate, t.points[1].coordinate)
        #expect(line > 150 && line < 250)
        #expect(t.peaksPassed([peak("on", at: 300, aside: 10), peak("off", at: 300, aside: 90)]).map(\.id) == ["on"])
        // Across a jump (500 m) nobody walked.
        let jump = track(length: 1000, spacing: 500) { _ in 1000 }
        #expect(jump.peaksPassed([peak("jumped", at: 250, aside: 10)]).isEmpty)
    }

    @Test func peaksFartherAwayOnlyWhenReached() {
        let t = track(length: 1000, spacing: 10) { _ in 1980 }
        let on = Geo.destination(from: t.points[0].coordinate, bearing: 0, distance: 500)
        func peak(_ id: String, _ aside: Double, _ elevation: Double?) -> PeakInfo {
            PeakInfo(id: id, name: id, coordinate: Geo.destination(from: on, bearing: 90, distance: aside),
                     elevation: elevation, importance: 1)
        }
        let found = t.peaksPassed([peak("wideTop", 130, 2010), peak("above", 130, 2100), peak("unknown", 130, nil),
                                   peak("far", 170, 1985), peak("close", 60, 2100)])
        #expect(found.map(\.id) == ["close", "wideTop"])
    }

    @Test func firstPassesGiveTheOrderAlongTheTrack() {
        // East for ~1.5 km at 47° N (a point every ~15 m), then back the same way.
        let out = (0...100).map { GeoCoordinate(latitude: 47, longitude: 11 + Double($0) * 0.0002) }
        let track = Track(segments: [(out + out.reversed()).map { Track.Point(coordinate: $0) }])
        let late = GeoCoordinate(latitude: 47.0005, longitude: 11.018)
        let early = GeoCoordinate(latitude: 46.9995, longitude: 11.004)
        let far = GeoCoordinate(latitude: 47.002, longitude: 11.01)
        let passes = track.firstPasses(of: [late, far, early], radius: 100)
        #expect(passes[1] == nil)
        // Compared with every point: the same first one, on the way out.
        for (place, pass) in zip([late, early], [passes[0], passes[2]]) {
            #expect(pass == track.points.firstIndex { Geo.distance($0.coordinate, place) <= 100 })
        }
        #expect((passes[2] ?? .max) < (passes[0] ?? .min))
        #expect(Track(segments: []).firstPasses(of: [late], radius: 100) == [nil])
    }

    @Test func peaksPassedAlongALongTrackAndAcrossCells() {
        // 100 km north from 60°N, a point every 20 m; peaks 70 m east (passed) and 90 m west (not) of every 10th km.
        let start = GeoCoordinate(latitude: 60, longitude: 12)
        let points = (0...5000).map { i in
            Track.Point(coordinate: Geo.destination(from: start, bearing: 0, distance: Double(i) * 20))
        }
        let t = Track(segments: [points])
        var peaks: [PeakInfo] = []
        for k in 1...10 {
            let on = Geo.destination(from: start, bearing: 0, distance: Double(k) * 10_000 - 5)
            peaks.append(PeakInfo(id: "on\(k)", name: "On", coordinate: Geo.destination(from: on, bearing: 90, distance: 70),
                                  elevation: Double(k), importance: 1))
            peaks.append(PeakInfo(id: "off\(k)", name: "Off", coordinate: Geo.destination(from: on, bearing: 270, distance: 90),
                                  elevation: Double(k), importance: 1))
        }
        #expect(t.peaksPassed(peaks).map(\.id) == (1...10).reversed().map { "on\($0)" })
    }
}

struct DuplicatePeakTests {
    @Test func sameNameNearbyIsOnePeak() {
        let c = GeoCoordinate(latitude: 47.5, longitude: 10.9)
        let osm = PeakInfo(id: "osm:n1", name: "Schellschlicht", coordinate: c, elevation: 2052, importance: 0.5)
        let wd = PeakInfo(id: "wd:Q9", name: "Schellschlicht", coordinate: Geo.destination(from: c, bearing: 0, distance: 40),
                          elevation: 2052, importance: 0.5)
        let twin = PeakInfo(id: "gn:7", name: "hoher brand", coordinate: Geo.destination(from: c, bearing: 90, distance: 5000),
                            elevation: 1756, importance: 0.2)
        let brand = PeakInfo(id: "osm:n2", name: "Hoher Brand", coordinate: Geo.destination(from: c, bearing: 90, distance: 5200),
                             elevation: 1764, importance: 0.4)
        let farNamesake = PeakInfo(id: "osm:n3", name: "Schellschlicht", coordinate: Geo.destination(from: c, bearing: 180, distance: 3000),
                                   elevation: 1500, importance: 0.1)
        let result = PeakInfo.deduplicated([osm, twin, wd, brand, farNamesake])
        #expect(result.map(\.id) == ["wd:Q9", "osm:n2", "osm:n3"])
    }
}

struct TrackDateTests {
    /// The formatter path the hand-written one replaces, for comparison.
    private func formatted(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.date(from: text)
    }

    @Test(arguments: ["2026-08-14T06:00:00Z", "2026-08-14T06:30:00.500Z", "2026-08-14T08:00:00+02:00",
                      "2026-08-14T08:00:00-05:30", "2026-08-14T06:00:00", "2024-02-29T23:59:59Z",
                      "1999-12-31T23:59:59.123Z", "2000-03-01T00:00:00Z", "1969-07-20T20:17:40Z",
                      "2026-01-01T00:00:00.000+00:00"])
    func sameAsFormatter(_ text: String) throws {
        let fast = try #require(TrackParser.fastDate(text))
        let reference = try #require(formatted(text))
        #expect(abs(fast.timeIntervalSince(reference)) < 0.001)
    }

    @Test func otherForms() {
        #expect(TrackParser.fastDate("2026-08-14T08:00:00+0200") == TrackParser.fastDate("2026-08-14T06:00:00Z"))
        #expect(TrackParser.fastDate("2026-08-14T08:00:00+02") == TrackParser.fastDate("2026-08-14T06:00:00Z"))
        #expect(TrackParser.fastDate("2026-08-14T06:00:00.25Z")?.timeIntervalSince1970 == 1_786_687_200.25)
    }

    @Test(arguments: ["", "2026-08-14", "2026-13-01T00:00:00Z", "2026-02-30T00:00:00Z", "2026-08-14 06:00:00Z",
                      "2026-08-14T06:00:00Q", "2026-08-14T06:00:00.Z", "2026-08-14T25:00:00Z", "x026-08-14T06:00:00Z"])
    func rejected(_ text: String) {
        #expect(TrackParser.fastDate(text) == nil)
    }

    /// A long track's times: the reason for the hand-written parser.
    @Test func manyTimesAreFast() {
        let start = Date()
        for i in 0..<20_000 {
            _ = TrackParser.date("2026-08-14T06:\(String(format: "%02d", i % 60)):00Z")
        }
        #expect(Date().timeIntervalSince(start) < 1)
    }
}
