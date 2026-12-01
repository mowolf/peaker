import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Every named peak of the world (OpenStreetMap + GeoNames: name, position, height), shipped with the app, so
/// search and matching tracks to summits work also where no country is downloaded. The file is the pipeline's
/// compact `PKW1` format (pipeline/peaker_pipeline/world.py), memory-mapped: nothing is decoded up front.
public final class WorldPeaks: Sendable {
    private let data: Data
    public let count: Int
    private let cellCount: Int
    private let lat: Int, lon: Int, ele: Int, kind: Int, rank: Int, idType: Int, idNum: Int
    private let nameOff: Int, searchOff: Int, names: Int, search: Int, searchBytes: Int

    private static let kinds = ["peak", "volcano", "mountain", "hill"]

    /// Nil for a missing or malformed file.
    public convenience init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data)
    }

    public init?(data: Data) {
        guard data.count >= 20, data.prefix(4).elementsEqual("PKW1".utf8) else { return nil }
        func u32(_ o: Int) -> Int {
            Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) }.littleEndian)
        }
        let count = u32(4), cells = u32(8), namesBytes = u32(12), searchBytes = u32(16)
        var o = 20 + 8 * cells
        lat = o; o += 4 * count
        lon = o; o += 4 * count
        ele = o; o += 2 * count
        kind = o; o += count
        rank = o; o += count
        idType = o; o += count
        idNum = o; o += 8 * count
        nameOff = o; o += 4 * (count + 1)
        searchOff = o; o += 4 * (count + 1)
        names = o; o += namesBytes
        search = o; o += searchBytes
        guard o == data.count else { return nil }
        self.data = data
        self.count = count
        self.cellCount = cells
        self.searchBytes = searchBytes
    }

    // MARK: - Queries

    /// Peaks inside the boxes.
    public func peaks(in boxes: [GeoBox]) -> [PeakInfo] {
        var out: [PeakInfo] = []
        for box in boxes {
            for c in 0..<cellCount {
                let (cellLat, cellLon, first) = cell(c)
                guard Double(cellLat) <= box.north, Double(cellLat + 1) >= box.south,
                      Double(cellLon) <= box.east, Double(cellLon + 1) >= box.west else { continue }
                let end = c + 1 < cellCount ? cell(c + 1).first : count
                for i in first..<end {
                    if box.contains(coordinate(i)) { out.append(peak(i)) }
                }
            }
        }
        return out
    }

    public func peaks(near center: GeoCoordinate, radius: Double) -> [PeakInfo] {
        let dLat = radius / 111_320
        let dLon = radius / (111_320 * max(0.01, cos(center.latitude * .pi / 180)))
        let box = GeoBox(south: center.latitude - dLat, north: center.latitude + dLat,
                         west: center.longitude - dLon, east: center.longitude + dLon)
        return peaks(in: [box]).filter { Geo.distance(center, $0.coordinate) <= radius }
    }

    /// The peak with this ID (as the packs write it: `wd:Q…`, `osm:n…`, `gn:…`, `ll:…`).
    public func peak(id: String) -> PeakInfo? {
        let wanted: (type: UInt8, number: UInt64)
        if id.hasPrefix("wd:Q"), let n = UInt64(id.dropFirst(4)) { wanted = (0, n) }
        else if id.hasPrefix("osm:n"), let n = UInt64(id.dropFirst(5)) { wanted = (1, n) }
        else if id.hasPrefix("gn:"), let n = UInt64(id.dropFirst(3)) { wanted = (2, n) }
        else { return nil }  // coordinate IDs: found by position instead
        return data.withUnsafeBytes { raw -> PeakInfo? in
            for i in 0..<count where raw[idType + i] == wanted.type
                && raw.loadUnaligned(fromByteOffset: idNum + 8 * i, as: UInt64.self).littleEndian == wanted.number {
                return peak(i)
            }
            return nil
        }
    }

    /// Peaks whose names match every word of `query` as a word prefix, accents and case ignored; most
    /// important first.
    public func search(_ query: String, limit: Int = 40) -> [PeakInfo] {
        let words = PeakSearch.fold(query).components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.prefix(6)
        guard let longest = words.max(by: { $0.utf8.count < $1.utf8.count }) else { return [] }
        let needles = words.map { Array((" " + $0).utf8) }
        let first = Array((" " + longest).utf8)
        var hits: [Int] = []
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.advanced(by: search) else { return }
            var from = 0
            while from < searchBytes,
                  let found = memmem(base + from, searchBytes - from, first, first.count) {
                let at = base.distance(to: UnsafeRawPointer(found))
                let i = entry(containing: at)
                let start = offset(searchOff, i), end = offset(searchOff, i + 1)
                let text = UnsafeRawBufferPointer(start: base + start, count: end - start)
                if needles.allSatisfy({ contains(text, $0) }) { hits.append(i) }
                from = end
            }
        }
        return hits.sorted { rankValue($0) > rankValue($1) }.prefix(limit).map { peak($0) }
    }

    // MARK: - Reading

    private func cell(_ c: Int) -> (lat: Int, lon: Int, first: Int) {
        data.withUnsafeBytes { raw in
            let o = 20 + 8 * c
            return (Int(raw.loadUnaligned(fromByteOffset: o, as: Int16.self).littleEndian),
                    Int(raw.loadUnaligned(fromByteOffset: o + 2, as: Int16.self).littleEndian),
                    Int(raw.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self).littleEndian))
        }
    }

    private func offset(_ table: Int, _ i: Int) -> Int {
        Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: table + 4 * i, as: UInt32.self) }.littleEndian)
    }

    private func coordinate(_ i: Int) -> GeoCoordinate {
        data.withUnsafeBytes { raw in
            GeoCoordinate(latitude: Double(raw.loadUnaligned(fromByteOffset: lat + 4 * i, as: Int32.self).littleEndian) / 1e6,
                          longitude: Double(raw.loadUnaligned(fromByteOffset: lon + 4 * i, as: Int32.self).littleEndian) / 1e6)
        }
    }

    private func rankValue(_ i: Int) -> UInt8 { data.withUnsafeBytes { $0[rank + i] } }

    /// The peak whose search entry holds byte `at` (binary search in the offsets).
    private func entry(containing at: Int) -> Int {
        var lo = 0, hi = count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if offset(searchOff, mid) <= at { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    private func contains(_ text: UnsafeRawBufferPointer, _ needle: [UInt8]) -> Bool {
        guard let base = text.baseAddress, text.count >= needle.count else { return false }
        return memmem(base, text.count, needle, needle.count) != nil
    }

    private func peak(_ i: Int) -> PeakInfo {
        let c = coordinate(i)
        return data.withUnsafeBytes { raw in
            let start = offset(nameOff, i), end = offset(nameOff, i + 1)
            let fields = String(decoding: UnsafeRawBufferPointer(rebasing: raw[(names + start)..<(names + end)]),
                                as: UTF8.self).split(separator: "\u{1F}", omittingEmptySubsequences: false)
            var translations: [String: String] = [:]
            for field in fields.dropFirst() {
                let parts = field.split(separator: "\u{1E}", maxSplits: 1)
                if parts.count == 2 { translations[String(parts[0])] = String(parts[1]) }
            }
            let height = raw.loadUnaligned(fromByteOffset: ele + 2 * i, as: Int16.self).littleEndian
            let number = raw.loadUnaligned(fromByteOffset: idNum + 8 * i, as: UInt64.self).littleEndian
            let id: String
            switch raw[idType + i] {
            case 0: id = "wd:Q\(number)"
            case 1: id = "osm:n\(number)"
            case 2: id = "gn:\(number)"
            default:
                id = String(format: "ll:%.5f,%.5f", c.latitude, c.longitude) + (number > 0 ? "#\(number)" : "")
            }
            let kindIndex = Int(raw[kind + i])
            return PeakInfo(id: id, name: fields.first.map(String.init) ?? "", names: translations, coordinate: c,
                            elevation: height == Int16.min ? nil : Double(height),
                            importance: Double(raw[rank + i]) / 255,
                            kind: kindIndex < Self.kinds.count ? Self.kinds[kindIndex] : "peak")
        }
    }
}
