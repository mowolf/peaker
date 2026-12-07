import Foundation

/// Named areas from the GMBA Mountain Inventory v2. The pipeline writes the most
/// specific names first, so subranges take precedence over their parent ranges.
public struct MountainRanges: Sendable {
    private struct Range: Sendable {
        var outline: CountryOutlines.Country
        var names: [String: String]
    }

    private let ranges: [Range]
    private static let translatedLanguages = ["de", "es", "fr"]

    public init(data: Data) throws {
        guard data.count >= 8, data.prefix(4).elementsEqual("PKMR".utf8) else {
            throw CountryOutlines.DecodingError.badHeader
        }
        let length = data.withUnsafeBytes { raw in
            Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian)
        }
        let payload = try TileCodec.systemInflate(Data(data.dropFirst(8)), length)
        guard payload.count == length else {
            throw TileDecodingError.sizeMismatch(expected: length, got: payload.count)
        }
        try self.init(payload: payload)
    }

    init(payload: Data) throws {
        ranges = try payload.withUnsafeBytes { raw in
            var offset = 0
            func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
                let size = MemoryLayout<T>.size
                guard offset <= raw.count - size else { throw CountryOutlines.DecodingError.truncated }
                defer { offset += size }
                return raw.loadUnaligned(fromByteOffset: offset, as: type).littleEndian
            }
            func name() throws -> String {
                let length = Int(try integer(UInt16.self))
                guard length <= raw.count - offset else { throw CountryOutlines.DecodingError.truncated }
                defer { offset += length }
                return String(decoding: raw[offset..<(offset + length)], as: UTF8.self)
            }
            let count = Int(try integer(UInt16.self))
            var entries: [Range] = []
            entries.reserveCapacity(count)
            for _ in 0..<count {
                let fallback = try name()
                var names: [String: String] = [:]
                for language in Self.translatedLanguages {
                    let translated = try name()
                    if !translated.isEmpty { names[language] = translated }
                }
                let ringCount = Int(try integer(UInt32.self))
                var rings: [[SIMD2<Float>]] = []
                var west = Float.infinity, south = Float.infinity, east = -Float.infinity, north = -Float.infinity
                for _ in 0..<ringCount {
                    let pointCount = Int(try integer(UInt32.self))
                    guard pointCount <= (raw.count - offset) / 4 else {
                        throw CountryOutlines.DecodingError.truncated
                    }
                    var ring: [SIMD2<Float>] = []
                    ring.reserveCapacity(pointCount)
                    var lon: Int16 = 0, lat: Int16 = 0
                    for _ in 0..<pointCount {
                        lon = lon &+ (try integer(Int16.self))
                        lat = lat &+ (try integer(Int16.self))
                        let x = Float(lon) / 100
                        let y = Float(lat) / 100
                        west = min(west, x); east = max(east, x)
                        south = min(south, y); north = max(north, y)
                        ring.append(SIMD2(x, y))
                    }
                    rings.append(ring)
                }
                let outline = CountryOutlines.Country(code: fallback, rings: rings, west: west,
                                                      south: south, east: east, north: north)
                entries.append(Range(outline: outline, names: names))
            }
            return entries
        }
    }

    /// The most specific named range containing the summit, if one is known.
    public func name(at coordinate: GeoCoordinate, language: String?, excluding summitNames: [String] = []) -> String? {
        let x = Float(coordinate.longitude), y = Float(coordinate.latitude)
        let excluded = Set(summitNames.map(PeakSearch.fold))
        for range in ranges where range.outline.contains(longitude: x, latitude: y) {
            let defaultName = range.outline.code
            let label = language.flatMap { range.names[$0] } ?? defaultName
            if !excluded.contains(PeakSearch.fold(label)), !excluded.contains(PeakSearch.fold(defaultName)) {
                return label
            }
        }
        return nil
    }
}
