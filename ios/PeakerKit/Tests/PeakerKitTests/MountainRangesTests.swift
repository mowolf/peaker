import Foundation
import Testing
@testable import PeakerKit

struct MountainRangesTests {
    @Test func prefersSubrangesAndUsesParentForAnIdenticalSummitName() throws {
        var payload = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { payload.append(contentsOf: $0) }
        }
        func string(_ name: String) {
            append(UInt16(name.utf8.count))
            payload.append(contentsOf: name.utf8)
        }
        func range(_ name: String, german: String = "", west: Int16, size: Int16) {
            for label in [name, german, "", ""] { string(label) }
            append(UInt32(1))
            append(UInt32(4))
            for (x, y) in [(west, Int16(0)), (size, 0), (0, size), (-size, 0)] {
                append(x)
                append(y)
            }
        }

        append(UInt16(2))
        range("Denali", west: -15_200, size: 100)
        range("Alaska Range", german: "Alaskakette", west: -15_500, size: 500)
        let ranges = try MountainRanges(payload: payload)
        let summit = GeoCoordinate(latitude: 0.5, longitude: -151.5)
        #expect(ranges.name(at: summit, language: "de") == "Denali")
        #expect(ranges.name(at: summit, language: "de", excluding: ["denali"]) == "Alaskakette")
        #expect(ranges.name(at: summit, language: "it", excluding: ["Denali"]) == "Alaska Range")
        #expect(ranges.name(at: GeoCoordinate(latitude: 6, longitude: -151.5), language: nil) == nil)
        #expect(throws: CountryOutlines.DecodingError.self) {
            try MountainRanges(payload: payload.dropLast())
        }
    }
}
