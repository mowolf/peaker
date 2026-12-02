import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Every named peak of the world (OpenStreetMap + GeoNames: name, position, height), shipped with the app, so
/// search and matching tracks to summits work also where no country is downloaded. The file is the pipeline's
/// compact `PKW2` format (pipeline/peaker_pipeline/world.py), memory-mapped: nothing is decoded up front.
public final class WorldPeaks: Sendable {
    private let data: Data
    public let count: Int
    private let cellCount: Int
    private let dLat: Int, dLon: Int, ele: Int, kind: Int, rank: Int, idType: Int, idNum: Int
    private let textOff: Int, text: Int, textBytes: Int

    private static let kinds = ["peak", "volcano", "mountain", "hill"]
    /// Positions are offsets in their 1° cell, in 1/65536°.
    private static let scale = 65536.0
    private static let header = 16

    /// Nil for a missing or malformed file.
    public convenience init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data)
    }

    public init?(data: Data) {
        guard data.count >= Self.header, data.prefix(4).elementsEqual("PKW2".utf8) else { return nil }
        func u32(_ o: Int) -> Int {
            Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) }.littleEndian)
        }
        let count = u32(4), cells = u32(8), textBytes = u32(12)
        var o = Self.header + 8 * cells
        dLat = o; o += 2 * count
        dLon = o; o += 2 * count
        ele = o; o += 2 * count
        kind = o; o += count
        rank = o; o += count
        idType = o; o += count
        idNum = o; o += 5 * count
        textOff = o; o += 4 * (count + 1)
        text = o; o += textBytes
        guard o == data.count else { return nil }
        self.data = data
        self.count = count
        self.cellCount = cells
        self.textBytes = textBytes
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
                for i in first..<end where box.contains(coordinate(i, cellLat: cellLat, cellLon: cellLon)) {
                    out.append(peak(i))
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

    /// The peak with this ID (as the packs write it: `wd:Q…`, `osm:n…`, `gn:…`).
    public func peak(id: String) -> PeakInfo? {
        let wanted: (type: UInt8, number: UInt64)
        if id.hasPrefix("wd:Q"), let n = UInt64(id.dropFirst(4)) { wanted = (0, n) }
        else if id.hasPrefix("osm:n"), let n = UInt64(id.dropFirst(5)) { wanted = (1, n) }
        else if id.hasPrefix("gn:"), let n = UInt64(id.dropFirst(3)) { wanted = (2, n) }
        else { return nil }  // coordinate IDs: found by position instead
        let index: Int? = data.withUnsafeBytes { raw in
            (0..<count).first { raw[idType + $0] == wanted.type && number(raw, $0) == wanted.number }
        }
        return index.map { peak($0) }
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
            guard let base = raw.baseAddress?.advanced(by: text) else { return }
            var from = 0
            while from < textBytes, let found = memmem(base + from, textBytes - from, first, first.count) {
                let i = entry(containing: base.distance(to: UnsafeRawPointer(found)))
                let start = offset(i), end = offset(i + 1)
                // Only the search words (after the 0x1D separator), not the names as shown.
                let entry = UnsafeRawBufferPointer(start: base + start, count: end - start)
                if let separator = entry.firstIndex(of: 0x1D) {
                    let words = UnsafeRawBufferPointer(rebasing: entry[separator...])
                    if needles.allSatisfy({ contains(words, $0) }) { hits.append(i) }
                }
                from = max(end, from + 1)
            }
        }
        return hits.sorted { rankValue($0) > rankValue($1) }.prefix(limit).map { peak($0) }
    }

    // MARK: - Reading

    private func cell(_ c: Int) -> (lat: Int, lon: Int, first: Int) {
        data.withUnsafeBytes { raw in
            let o = Self.header + 8 * c
            return (Int(raw.loadUnaligned(fromByteOffset: o, as: Int16.self).littleEndian),
                    Int(raw.loadUnaligned(fromByteOffset: o + 2, as: Int16.self).littleEndian),
                    Int(raw.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self).littleEndian))
        }
    }

    /// The cell holding peak `i` (binary search in the cells' first peaks).
    private func cell(of i: Int) -> (lat: Int, lon: Int) {
        var lo = 0, hi = cellCount - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if cell(mid).first <= i { lo = mid } else { hi = mid - 1 }
        }
        let c = cell(lo)
        return (c.lat, c.lon)
    }

    private func coordinate(_ i: Int, cellLat: Int, cellLon: Int) -> GeoCoordinate {
        data.withUnsafeBytes { raw in
            let la = raw.loadUnaligned(fromByteOffset: dLat + 2 * i, as: UInt16.self).littleEndian
            let lo = raw.loadUnaligned(fromByteOffset: dLon + 2 * i, as: UInt16.self).littleEndian
            return GeoCoordinate(latitude: Double(cellLat) + Double(la) / Self.scale,
                                 longitude: Double(cellLon) + Double(lo) / Self.scale)
        }
    }

    private func offset(_ i: Int) -> Int {
        Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: textOff + 4 * i, as: UInt32.self) }.littleEndian)
    }

    /// The 5-byte little-endian ID number of peak `i`.
    private func number(_ raw: UnsafeRawBufferPointer, _ i: Int) -> UInt64 {
        var n: UInt64 = 0
        for b in 0..<5 { n |= UInt64(raw[idNum + 5 * i + b]) << UInt64(8 * b) }
        return n
    }

    private func rankValue(_ i: Int) -> UInt8 { data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in raw[rank + i] } }

    /// The peak whose text holds byte `at` (binary search in the offsets).
    private func entry(containing at: Int) -> Int {
        var lo = 0, hi = count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if offset(mid) <= at { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    private func contains(_ text: UnsafeRawBufferPointer, _ needle: [UInt8]) -> Bool {
        guard let base = text.baseAddress, text.count >= needle.count else { return false }
        return memmem(base, text.count, needle, needle.count) != nil
    }

    private func peak(_ i: Int) -> PeakInfo {
        let (cellLat, cellLon) = cell(of: i)
        let c = coordinate(i, cellLat: cellLat, cellLon: cellLon)
        return data.withUnsafeBytes { raw in
            let start = offset(i), end = offset(i + 1)
            let entry = String(decoding: UnsafeRawBufferPointer(rebasing: raw[(text + start)..<(text + end)]),
                               as: UTF8.self)
            let shown = entry.split(separator: "\u{1D}", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let fields = shown.split(separator: "\u{1F}", omittingEmptySubsequences: false)
            var translations: [String: String] = [:]
            for field in fields.dropFirst() {
                let parts = field.split(separator: "\u{1E}", maxSplits: 1)
                if parts.count == 2 { translations[String(parts[0])] = String(parts[1]) }
            }
            let height = raw.loadUnaligned(fromByteOffset: ele + 2 * i, as: Int16.self).littleEndian
            let n = number(raw, i)
            let id: String
            switch raw[idType + i] {
            case 0: id = "wd:Q\(n)"
            case 1: id = "osm:n\(n)"
            case 2: id = "gn:\(n)"
            default: id = String(format: "ll:%.5f,%.5f", c.latitude, c.longitude) + (n > 0 ? "#\(n)" : "")
            }
            let kindIndex = Int(raw[kind + i])
            return PeakInfo(id: id, name: fields.first.map(String.init) ?? "", names: translations, coordinate: c,
                            elevation: height == Int16.min ? nil : Double(height),
                            importance: Double(raw[rank + i]) / 255,
                            kind: kindIndex < Self.kinds.count ? Self.kinds[kindIndex] : "peak")
        }
    }
}
