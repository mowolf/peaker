import Foundation
import Testing
@testable import PeakerKit

/// Files from elsewhere, damaged or with odd values: they are refused or read as far as possible, never a crash.
struct DamagedInputTests {
    private static func le(_ value: UInt64, _ bytes: Int) -> [UInt8] {
        (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    /// An empty ZIP64 archive whose end record has the given entry count and directory offset.
    private func zip64(count: UInt64, directory: UInt64, recordOffset: UInt64 = 4) -> Data {
        var bytes: [UInt8] = []
        func add(_ value: UInt64, _ size: Int) { bytes.append(contentsOf: Self.le(value, size)) }
        add(0x0403_4B50, 4)  // what a ZIP file starts with
        add(0x0606_4B50, 4)
        bytes.append(contentsOf: [UInt8](repeating: 0, count: 28))
        for value in [count, 0, directory] { add(value, 8) }
        add(0x0706_4B50, 4); add(0, 4); add(recordOffset, 8); add(1, 4)
        add(0x0605_4B50, 4); add(0, 4); add(0xFFFF, 2); add(0xFFFF, 2)
        add(0xFFFF_FFFF, 4); add(0xFFFF_FFFF, 4); add(0, 2)
        return Data(bytes)
    }

    @Test func zip64WithHugeValues() throws {
        #expect(try ZipArchive(zip64(count: 0, directory: 0)).entries.isEmpty)
        let huge = UInt64(Int64.max)
        #expect(throws: ArchiveFailure.corrupt) { try ZipArchive(zip64(count: 0, directory: 0, recordOffset: huge)) }
        #expect(throws: ArchiveFailure.corrupt) { try ZipArchive(zip64(count: 1, directory: huge)) }
        #expect(throws: ArchiveFailure.corrupt) { try ZipArchive(zip64(count: .max, directory: 0)) }
    }

    /// A record with the invalid timestamp, then one with a compressed time after it.
    @Test func fitWithInvalidTimestamp() throws {
        var body: [UInt8] = []
        func add(_ bytes: [UInt8]) { body.append(contentsOf: bytes) }
        func addPosition() { add(Self.le(536_870_912, 4)); add(Self.le(89_478_485, 4)) }  // 45° N, 7.5° E
        add([0x40, 0, 0, 20, 0, 3, 253, 4, 0x86, 0, 4, 0x85, 1, 4, 0x85])
        for time: UInt64 in [1_000_000, 0xFFFF_FFFF] {
            add([0x00])
            add(Self.le(time, 4))
            addPosition()
        }
        add([0x41, 0, 0, 20, 0, 2, 0, 4, 0x85, 1, 4, 0x85])
        add([0b1010_0011])  // local type 1, compressed time 3
        addPosition()
        var file = Data([14, 0x10, 0x34, 0x08])
        file.append(contentsOf: Self.le(UInt64(body.count), 4))
        file.append(contentsOf: Array(".FIT".utf8))
        file.append(contentsOf: [0, 0])
        file.append(contentsOf: body)
        file.append(contentsOf: [0, 0])
        let track = try FITParser.parse(file)
        #expect(track.pointCount == 3)
        // Relative to the last valid time.
        let last = try #require(track.segments.last?.last?.time)
        #expect((0..<32).contains(last.timeIntervalSince1970 - FITParser.epoch - 1_000_000))
    }

    @Test func tileWithTooFewRows() throws {
        var data = try #require(Data(base64Encoded: TileFixture.pktBase64))
        let rows = try #require(data.indices.first { data[$0] == 9 && data[$0 + 1] == 0 && data[$0 + 2] == 7 })
        data[rows] = 1
        #expect(throws: TileDecodingError.unsupportedLayout) { try TileCodec.decode(data) }
    }

    @Test func waterwayWithHugeSteps() {
        let huge = [UInt8](repeating: 0xFF, count: 9) + [1]
        var data = Data([0, 3])
        for _ in 0..<6 { data.append(contentsOf: huge) }
        #expect(Waterway.decode(data, tile: TileID(lat: 45, lon: 7)).count <= 1)
    }

    @Test func gpxWithoutANumberForTheHeight() throws {
        let gpx = """
            <gpx><trk><trkseg><trkpt lat="45" lon="7"><ele>NaN</ele></trkpt>\
            <trkpt lat="45.001" lon="7"><ele>1200</ele></trkpt></trkseg></trk></gpx>
            """
        let track = try TrackParser.parse(Data(gpx.utf8))
        #expect(track.segments.first?.map(\.elevation) == [nil, 1200])
        #expect(!track.hasElevations)
        #expect(track.pointCount == 2 && track.start == nil)
    }

    @Test func absurdDurations() {
        #expect(TourValues.minutes("9223372036854775807:00") == nil)
        #expect(TourValues.minutes("99999999999999999999999 h") == nil)
        #expect(TourValues.minutes("6:30") == 390)
        #expect(TourValues.minutes("1.5 h") == 90)
    }

    @Test func companionsWithApostrophes() {
        func read(_ list: String) -> [String] {
            PeakEntry(markdown: "---\ndate: 2026-08-14\ncompanions: [\(list)]\n---\n").companions
        }
        #expect(read("Pat O'Brien, Anna") == ["Pat O'Brien", "Anna"])
        #expect(read("'Pat O''Brien, Jr.', Anna") == ["Pat O'Brien, Jr.", "Anna"])
        #expect(read(#""Anna \"Nan\" Berg, Dr.", Ben"#) == [#"Anna "Nan" Berg, Dr."#, "Ben"])
        let names = ["Pat O'Brien", "Ben, Jr.", #"Anna "Nan" Berg"#, "[Guide]", "'Quoted'"]
        let entry = PeakEntry(date: nil, status: .summited, peaks: [], companions: names, body: "")
        #expect(PeakEntry(markdown: entry.markdown()).companions == names)
    }

    @Test func difficultyGrades() {
        #expect(Difficulty("sac t4") == Difficulty(scale: .hiking, grade: "T4"))
        #expect(Difficulty("wt3").scale == .snowshoe)
        #expect(Difficulty("quite hard") == Difficulty(scale: nil, grade: "quite hard"))
        for scale in DifficultyScale.allCases {
            for grade in scale.grades {
                let read = Difficulty("\(scale.prefix) \(grade)")
                #expect(read == Difficulty(scale: scale, grade: grade))
            }
        }
    }
}
