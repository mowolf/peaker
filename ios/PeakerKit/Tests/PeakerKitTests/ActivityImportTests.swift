import Foundation
import Testing
@testable import PeakerKit

struct ActivityFileTests {
    @Test func gpxType() throws {
        let gpx = #"<gpx><trk><name>Tour</name><type>hiking</type><trkseg><trkpt lat="47" lon="11"/></trkseg></trk></gpx>"#
        let track = try TrackParser.parse(Data(gpx.utf8))
        #expect(track.type == "hiking")
        #expect(ActivityKind(track.type) == .hike)
    }

    @Test func tcx() throws {
        let tcx = """
            <?xml version="1.0" encoding="UTF-8"?>
            <TrainingCenterDatabase xmlns="http://www.garmin.com/xmlschemas/TrainingCenterDatabase/v2">
              <Activities><Activity Sport="Hiking"><Id>2026-08-14T06:00:00Z</Id>
                <Lap StartTime="2026-08-14T06:00:00Z"><TotalTimeSeconds>60</TotalTimeSeconds><Track>
                  <Trackpoint><Time>2026-08-14T06:00:00Z</Time>
                    <Position><LatitudeDegrees>47.1</LatitudeDegrees><LongitudeDegrees>12.3</LongitudeDegrees></Position>
                    <AltitudeMeters>1500</AltitudeMeters></Trackpoint>
                  <Trackpoint><Time>2026-08-14T06:00:30Z</Time><HeartRateBpm><Value>120</Value></HeartRateBpm></Trackpoint>
                  <Trackpoint><Time>2026-08-14T06:01:00Z</Time>
                    <Position><LatitudeDegrees>47.101</LatitudeDegrees><LongitudeDegrees>12.301</LongitudeDegrees></Position>
                    <AltitudeMeters>1510</AltitudeMeters></Trackpoint>
                </Track></Lap>
              </Activity></Activities>
            </TrainingCenterDatabase>
            """
        let track = try ActivityFile.parse(Data(("\n  " + tcx).utf8))
        #expect(track.type == "Hiking")
        #expect(track.segments.count == 1)
        #expect(track.points.count == 2)  // the point without a position is left out
        #expect(track.points[1].elevation == 1510)
        #expect(track.points[1].time == Date(timeIntervalSince1970: 1_786_687_260))
    }

    @Test func fit() throws {
        var body: [UInt8] = []
        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] { (0..<4).map { UInt8(v >> (8 * $0) & 0xFF) } }
        func semicircles(_ deg: Double) -> [UInt8] { u32(Int(Int32(deg * 2_147_483_648.0 / 180)).bitPatternUInt32) }
        // Definition, local 0: record (20) with timestamp, lat, lon, enhanced altitude.
        body += [0x40, 0, 0] + u16(20) + [4, 253, 4, 0x86, 0, 4, 0x85, 1, 4, 0x85, 78, 4, 0x86]
        let t0 = 1_000_000_000  // a multiple of 32
        body += [0x00] + u32(t0) + semicircles(47.1) + semicircles(12.3) + u32((1500 + 500) * 5)
        // A record with no position (indoor second): skipped.
        body += [0x00] + u32(t0 + 1) + u32(0x7FFF_FFFF) + u32(0x7FFF_FFFF) + u32(0xFFFF_FFFF)
        // Definition, local 2: record without timestamp; then a compressed time stamp header (offset 5).
        body += [0x42, 0, 0] + u16(20) + [2, 0, 4, 0x85, 1, 4, 0x85]
        body += [0x80 | (2 << 5) | 5] + semicircles(47.2) + semicircles(12.4)
        // Developer-field definition (skipped by size) and a session (18) with sport hiking (17).
        body += [0x61, 0, 0] + u16(18) + [2, 5, 1, 0, 6, 1, 0] + [1, 0, 2, 0]
        body += [0x01, 17, 0, 0xAA, 0xBB]
        var data: [UInt8] = [14, 0x10] + u16(2100) + u32(body.count) + Array(".FIT".utf8) + [0, 0]
        data += body + [0, 0]
        let track = try ActivityFile.parse(Data(data))
        #expect(track.type == "hiking")
        #expect(track.points.count == 2)
        let first = try #require(track.points.first)
        #expect(abs(first.coordinate.latitude - 47.1) < 1e-6 && abs(first.coordinate.longitude - 12.3) < 1e-6)
        #expect(abs((first.elevation ?? 0) - 1500) < 0.01)
        #expect(first.time == Date(timeIntervalSince1970: FITParser.epoch + Double(t0)))
        #expect(track.points[1].time == Date(timeIntervalSince1970: FITParser.epoch + Double(t0 + 5)))
        #expect(track.points[1].elevation == nil)
    }

    @Test func gpxWriterRoundTrip() throws {
        let t = Date(timeIntervalSince1970: 1_786_687_200)
        let track = Track(name: "A & B", type: "hiking", segments: [
            [Track.Point(coordinate: GeoCoordinate(latitude: 47.1, longitude: 12.3), elevation: 1500, time: t)],
            [Track.Point(coordinate: GeoCoordinate(latitude: 47.2, longitude: 12.4))],
        ])
        let back = try TrackParser.parse(GPXWriter.gpx(track))
        #expect(back.name == "A & B" && back.type == "hiking")
        #expect(back.segments.count == 2)
        #expect(back.points[0].time == t && back.points[0].elevation == 1500)
    }

    @Test func fileNames() {
        #expect(ActivityFile.isTrackFile("123.fit.gz"))
        #expect(ActivityFile.isTrackFile("Tour.GPX"))
        #expect(!ActivityFile.isTrackFile("photo.jpg"))
        #expect(!ActivityFile.isTrackFile("._Tour.gpx"))
        #expect(!ActivityFile.isTrackFile("gpx"))
        #expect(ActivityFile.stem("123.fit.gz") == "123")
        #expect(ActivityFile.stem("My.Tour.gpx") == "My.Tour")
    }

    @Test func kinds() {
        #expect(ActivityKind("Hike") == .hike)
        #expect(ActivityKind("Backcountry Ski") == .skiTour)
        #expect(ActivityKind("Alpine Ski") == .ski)
        #expect(ActivityKind("Snowshoe") == .snowshoe)
        #expect(ActivityKind("Rock Climbing") == .climbing)
        #expect(ActivityKind("Trail Run") == .run)
        #expect(ActivityKind("Mountain Bike Ride") == .ride)
        #expect(ActivityKind("mountaineering") == .mountaineering)
        #expect(ActivityKind("Walk") == .walk)
        #expect(ActivityKind("Yoga") == .other)
        #expect(ActivityKind(nil) == .other)
        #expect(ActivityKind("Wanderung") == .hike)
        #expect(ActivityKind("Schneeschuhwanderung") == .snowshoe)
        #expect(ActivityKind("Radfahrt") == .ride)
    }

    @Test func titlesFromFileNames() {
        #expect(ActivityFile.title(fromFileName: "Zugspitze 2019.gpx") == "Zugspitze 2019")
        #expect(ActivityFile.title(fromFileName: "Watzmann_Ueberschreitung.gpx.gz") == "Watzmann Ueberschreitung")
        #expect(ActivityFile.title(fromFileName: "123456.fit") == nil)
        #expect(ActivityFile.title(fromFileName: "12345678_ACTIVITY.fit") == nil)
        #expect(ActivityFile.title(fromFileName: "activity_42.gpx") == nil)
        #expect(ActivityFile.title(fromFileName: "Track 3.gpx") == nil)
    }

    /// The recorder's battery ran out: what is in the file counts.
    @Test func cutOffFiles() throws {
        var body: [UInt8] = [0x40, 0, 0, 20, 0, 3, 253, 4, 0x86, 0, 4, 0x85, 1, 4, 0x85]
        func le(_ v: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
        for i in 0..<100 { body += [0] + le(1_000_000 + i * 5) + le(536_870_912 + i * 500) + le(89_478_485) }
        func file(size: Int, dropping cut: Int = 0) -> Data {
            Data(([14, 0x10, 0x34, 8] + le(size) + Array(".FIT".utf8) + [0, 0] + body).dropLast(cut))
        }
        #expect(try FITParser.parse(file(size: 0)).points.count >= 99)  // never finished: no size, no checksum
        #expect(try FITParser.parse(file(size: body.count, dropping: 9)).points.count == 99)

        let gpx = #"<gpx><trk><name>Tour</name><trkseg><trkpt lat="47" lon="12"/><trkpt lat="47.1" lon="12"/><trkpt lat="47.2" lo"#
        #expect(try TrackParser.parse(Data(gpx.utf8)).points.count == 2)
        // Broken in the middle: a part mustn't pass as the whole tour.
        let broken = #"<gpx><trk><trkseg><trkpt lat="47" lon="12"/><trkpt lat="47.1" lon="12"/><</trkseg></trk></gpx>"#
        #expect(throws: TrackParser.Failure.self) { try TrackParser.parse(Data(broken.utf8)) }
    }

    /// 15:30 on 4 July in Yosemite is that day also for someone at home in Zurich.
    @Test func dayOfAFarTour() throws {
        let zurich = try #require(TimeZone(identifier: "Europe/Zurich"))
        let start = Date(timeIntervalSince1970: 1_783_204_200)  // 2026-07-04T22:30Z
        func day(longitude: Double) -> DayDate? {
            let place = GeoCoordinate(latitude: 37.7, longitude: longitude)
            return TrackStats.day(of: Track(segments: [[Track.Point(coordinate: place, time: start)]]), timeZone: zurich)
        }
        #expect(day(longitude: -119.5) == DayDate(year: 2026, month: 7, day: 4))
        #expect(day(longitude: 8) == DayDate(year: 2026, month: 7, day: 5))
    }

    @Test func noTrackIsNotAFailure() {
        #expect(ActivityFile.isEmpty(FITParser.Failure.noTrack))
        #expect(ActivityFile.isEmpty(TrackParser.Failure.noTrack))
        #expect(!ActivityFile.isEmpty(FITParser.Failure.truncated))
    }
}

struct StravaArchiveTests {
    @Test func csvWithQuotesAndLineBreaks() {
        let rows = CSV.rows("a,b,c\r\n1,\"x, \"\"y\"\"\nz\",3\n\n")
        #expect(rows == [["a", "b", "c"], ["1", "x, \"y\"\nz", "3"]])
    }

    @Test func activities() {
        let csv = """
            Activity ID,Activity Date,Activity Name,Activity Type,Activity Description,Elapsed Time,Filename,Elapsed Time
            1,"Aug 14, 2026",Großvenediger,Hike,"long
            day",3600,activities/9.gpx.gz,3600
            2,"Aug 15, 2026",Indoor,Workout,,600,,600
            """
        let info = StravaArchive.activities(csv: csv)
        #expect(info.count == 1)
        #expect(info["activities/9.gpx.gz"] == StravaArchive.Info(name: "Großvenediger", type: "Hike"))
    }

    @Test func localizedColumnNames() {
        let csv = """
            Aktivitäts-ID,Datum der Aktivität,Name der Aktivität,Aktivitätstyp,Beschreibung,Dateiname
            1,"14.08.2026",Großvenediger,Wanderung,,activities/9.fit.gz
            """
        let info = StravaArchive.activities(csv: csv)
        #expect(info["activities/9.fit.gz"] == StravaArchive.Info(name: "Großvenediger", type: "Wanderung"))
    }
}

struct ArchiveTests {
    static let storedZip = "UEsDBBQAAAAAAABAgV3kQplvowAAAKMAAAAVAAAAZXhwb3J0L2FjdGl2aXRpZXMuY3N2QWN0aXZpdHkgSUQsQWN0aXZpdHkgRGF0ZSxBY3Rpdml0eSBOYW1lLEFjdGl2aXR5IFR5cGUsQWN0aXZpdHkgRGVzY3JpcHRpb24sRmlsZW5hbWUKMSwiQXVnIDE0LCAyMDI2IixNb3JuaW5nIEhpa2UsSGlrZSwidHdvCmxpbmVzLCAiInF1b3RlZCIiIixhY3Rpdml0aWVzLzkuZ3B4Lmd6ClBLAwQUAAAAAAAAQIFdVtisWWwAAABsAAAAGgAAAGV4cG9ydC9hY3Rpdml0aWVzLzkuZ3B4Lmd6H4sIAAAAAAAC/7NJL6iwsykpygYSlQWpdhmZ2Zl56Tb6YA5IvDg1HUwXlCjkJJbYKpmYKynk5OfZKhkaKtnZpOak2hkaGBjY6INYQG0ghWjq9QwMMbQYYmjRh9mlD3aMPshdAE+P+UCdAAAAUEsDBBQAAAAAAABAgV0AAAAAAAAAAAAAAAANAAAAZXhwb3J0L21lZGlhL1BLAQIUAxQAAAAAAABAgV3kQplvowAAAKMAAAAVAAAAAAAAAAAAAACAAQAAAABleHBvcnQvYWN0aXZpdGllcy5jc3ZQSwECFAMUAAAAAAAAQIFdVtisWWwAAABsAAAAGgAAAAAAAAAAAAAAgAHWAAAAZXhwb3J0L2FjdGl2aXRpZXMvOS5ncHguZ3pQSwECFAMUAAAAAAAAQIFdAAAAAAAAAAAAAAAADQAAAAAAAAAAABAA/UF6AQAAZXhwb3J0L21lZGlhL1BLBQYAAAAAAwADAMYAAAClAQAAAAA="
    static let deflatedZip = "UEsDBBQAAAAIAABAgV3kQplvfAAAAKMAAAAVAAAAZXhwb3J0L2FjdGl2aXRpZXMuY3N2c0wuySzLLKlU8HTRcYSxXRJLUhE8v8RcJF5IZQESzyW1OLkos6AkMz9Pxy0zJzUPqJbLUEfJsTRdwdBER8HIwMhMScc3vygvMy9dwSMzO1UHTCiVlOdz5WTmpRbrKCgpFZbml6SmKCkp6SRCDM5MLda31EsvqNBLr+ICAFBLAwQUAAAACAAAQIFdVtisWW8AAABsAAAAGgAAAGV4cG9ydC9hY3Rpdml0aWVzLzkuZ3B4Lmd6k+/mYAABpv+bPfVXbNisqXmKTWgq68oyyZk3Z1a+NPuVwOexx8JU1kd8isYTlWk3tGbO0NZ88uT5TS1JKa2bN5c8W3JLUkpC4saL5giHXIXWjFdfeXgMt0gkZVxsv7mUv6zH7kQsg3//T4e5QDsAUEsDBBQAAAAIAABAgV0AAAAAAgAAAAAAAAANAAAAZXhwb3J0L21lZGlhLwMAUEsBAhQDFAAAAAgAAECBXeRCmW98AAAAowAAABUAAAAAAAAAAAAAAIABAAAAAGV4cG9ydC9hY3Rpdml0aWVzLmNzdlBLAQIUAxQAAAAIAABAgV1W2KxZbwAAAGwAAAAaAAAAAAAAAAAAAACAAa8AAABleHBvcnQvYWN0aXZpdGllcy85LmdweC5nelBLAQIUAxQAAAAIAABAgV0AAAAAAgAAAAAAAAANAAAAAAAAAAAAEAD9QVYBAABleHBvcnQvbWVkaWEvUEsFBgAAAAADAAMAxgAAAIMBAAAAAA=="

    @Test func storedZipListsAndReads() throws {
        let zip = try ZipArchive(try #require(Data(base64Encoded: Self.storedZip)))
        #expect(zip.entries.map(\.path) == ["export/activities.csv", "export/activities/9.gpx.gz", "export/media/"])
        #expect(zip.entries[2].isDirectory)
        #expect(zip.entries[1].fileName == "9.gpx.gz")
        let csv = String(decoding: try zip.contents(of: zip.entries[0]), as: UTF8.self)
        #expect(StravaArchive.activities(csv: csv)["activities/9.gpx.gz"]?.type == "Hike")
    }

    @Test func notAZip() {
        #expect(throws: ArchiveFailure.notAnArchive) { try ZipArchive(Data("hello world, not a zip file".utf8)) }
    }

    #if canImport(Darwin)
    @Test func gzip() throws {
        let data = try #require(Data(base64Encoded: "H4sIAAAAAAAC/8tIzcnJV8hAkACAiPnlEQAAAA=="))
        #expect(String(decoding: try Gzip.decompress(data), as: UTF8.self) == "hello hello hello")
    }

    @Test func deflatedZipWithGzippedTrack() throws {
        let zip = try ZipArchive(try #require(Data(base64Encoded: Self.deflatedZip)))
        let csv = String(decoding: try zip.contents(of: zip.entries[0]), as: UTF8.self)
        #expect(csv.hasPrefix("Activity ID,"))
        let track = try ActivityFile.parse(try zip.contents(of: zip.entries[1]))
        #expect(track.points.count == 2 && track.type == "hiking")
    }
    #endif
}

struct HistoryImportTests {
    private func activity(_ source: String, start: TimeInterval, points: Int, step: Double = 0.001) -> Activity {
        let pts = (0..<points).map { i in
            Track.Point(coordinate: GeoCoordinate(latitude: 47 + Double(i) * step * 10 / Double(points), longitude: 11),
                        time: Date(timeIntervalSince1970: start + Double(i) * 10))
        }
        return Activity(source: source, name: nil, kind: .hike, track: Track(segments: [pts]))
    }

    @Test func repeatsKeepTheDensestCopy() {
        let a = activity("strava", start: 1000, points: 10)
        let b = activity("health", start: 1060, points: 50)
        let c = activity("other day", start: 100_000, points: 10)
        let kept = HistoryImport.withoutRepeats([a, c, b]) { HistoryImport.Fingerprint($0.track) }
        #expect(kept.map(\.source) == ["health", "other day"])
    }

    @Test func names() {
        #expect(HistoryImport.meaningfulName("Morning Hike") == nil)
        #expect(HistoryImport.meaningfulName("Afternoon Trail Run") == nil)
        #expect(HistoryImport.meaningfulName("  ") == nil)
        #expect(HistoryImport.meaningfulName("Großvenediger mit Paul") == "Großvenediger mit Paul")
        #expect(HistoryImport.meaningfulName("Morning on the Zugspitze ridge") == "Morning on the Zugspitze ridge")
    }

    @Test func known() {
        let day = DayDate(year: 2026, month: 8, day: 14)
        let known = [HistoryImport.Known(date: day, peakIDs: ["wd:Q1"], distance: 14),
                     HistoryImport.Known(date: DayDate(year: 2026, month: 8, day: 15), peakIDs: [], distance: 10)]
        #expect(HistoryImport.isKnown(day: day, peakIDs: ["wd:Q1", "wd:Q2"], distance: 3, in: known))
        #expect(!HistoryImport.isKnown(day: day, peakIDs: ["wd:Q3"], distance: 14, in: known))
        #expect(HistoryImport.isKnown(day: DayDate(year: 2026, month: 8, day: 15), peakIDs: [], distance: 10.4, in: known))
        #expect(!HistoryImport.isKnown(day: DayDate(year: 2026, month: 8, day: 15), peakIDs: [], distance: 20, in: known))
        #expect(!HistoryImport.isKnown(day: nil, peakIDs: ["wd:Q1"], distance: 14, in: known))
    }

    @Test func knownBySourceAfterEdits() {
        // Imported from a Health workout, then the date and the peak were changed by hand.
        let known = [HistoryImport.Known(date: DayDate(year: 2026, month: 8, day: 20), peakIDs: ["wd:Q9"],
                                         distance: 5, sources: ["health:ABC"])]
        let day = DayDate(year: 2026, month: 8, day: 14)
        #expect(HistoryImport.isKnown(day: day, peakIDs: ["wd:Q1"], distance: 14, sources: ["health:ABC"], in: known))
        #expect(HistoryImport.isKnown(day: nil, peakIDs: [], distance: 14, sources: ["x", "health:ABC"], in: known))
        #expect(!HistoryImport.isKnown(day: day, peakIDs: ["wd:Q1"], distance: 14, sources: ["health:DEF"], in: known))
    }
}

private extension Int {
    var bitPatternUInt32: Int { Int(UInt32(truncatingIfNeeded: self)) }
}

struct TourBookImportTests {
    @Test func toursWithoutSummitArePicked() {
        #expect(HistoryImport.isPickedByDefault(kind: .hike, hasPeaks: false, hasDate: true, isKnown: false))
        #expect(HistoryImport.isPickedByDefault(kind: .skiTour, hasPeaks: false, hasDate: true, isKnown: false))
        #expect(!HistoryImport.isPickedByDefault(kind: .run, hasPeaks: false, hasDate: true, isKnown: false))
        #expect(HistoryImport.isPickedByDefault(kind: .run, hasPeaks: true, hasDate: true, isKnown: false))
        #expect(!HistoryImport.isPickedByDefault(kind: .ride, hasPeaks: true, hasDate: true, isKnown: false))
        #expect(!HistoryImport.isPickedByDefault(kind: .hike, hasPeaks: true, hasDate: true, isKnown: true))
        #expect(!HistoryImport.isPickedByDefault(kind: .hike, hasPeaks: true, hasDate: false, isKnown: false))
    }

    @Test func shown() {
        #expect(HistoryImport.isShownByDefault(kind: .hike, hasPeaks: false))
        #expect(HistoryImport.isShownByDefault(kind: .ride, hasPeaks: true))
        #expect(!HistoryImport.isShownByDefault(kind: .walk, hasPeaks: false))
    }

    @Test func importLogRoundTrip() throws {
        var log = ImportLog()
        #expect(log.isEmpty)
        let early = Date(timeIntervalSince1970: 1_000), late = Date(timeIntervalSince1970: 2_000)
        log.record(keys: ["health:A", "health:B"], newest: late, source: "health")
        log.record(keys: ["health:C"], newest: early, source: "health")
        #expect(log.seen == ["health:A", "health:B", "health:C"])
        #expect(log.newest["health"] == late)
        log.healthAnchor = Data([1, 2, 3])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("log.json")
        try log.save(to: url)
        #expect(ImportLog.load(from: url) == log)
        #expect(ImportLog.load(from: url.appendingPathExtension("missing")).isEmpty)
    }
}
