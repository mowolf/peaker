import Foundation

// ZIP archives and gzip files, as the exports of other services come (Strava's archive is a ZIP with many
// `.gpx.gz` / `.fit.gz` files; Garmin's has ZIPs inside the ZIP). Only reading, and only what those use:
// stored and deflated entries, with ZIP64 sizes. Inflating needs Apple's raw DEFLATE decoder (`NSData`
// `.zlib`), so it works on Apple platforms only; elsewhere `Failure.unsupported` is thrown.

public enum ArchiveFailure: Error, Equatable, LocalizedError {
    case notAnArchive
    case corrupt
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .notAnArchive: "The file isn't a ZIP or gzip archive."
        case .corrupt: "The archive is damaged."
        case .unsupported(let what): "The archive uses something Peaker can't read (\(what))."
        }
    }
}

/// Raw DEFLATE (RFC 1951) data → bytes.
func inflate(_ data: Data) throws -> Data {
    #if canImport(Darwin)
    if data.isEmpty { return Data() }
    do {
        return try (data as NSData).decompressed(using: .zlib) as Data
    } catch {
        throw ArchiveFailure.corrupt
    }
    #else
    throw ArchiveFailure.unsupported("DEFLATE on this platform")
    #endif
}

private extension Data {
    func le16(_ o: Int) -> Int { Int(self[startIndex + o]) | Int(self[startIndex + o + 1]) << 8 }
    func le32(_ o: Int) -> Int { le16(o) | le16(o + 2) << 16 }
    func le64(_ o: Int) -> Int { le32(o) | le32(o + 4) << 32 }
    func part(_ o: Int, _ count: Int) -> Data { self[(startIndex + o)..<(startIndex + o + count)] }
}

public enum Gzip {
    public static func isGzip(_ data: Data) -> Bool {
        data.count >= 18 && data[data.startIndex] == 0x1F && data[data.startIndex + 1] == 0x8B
    }

    /// The contents of a gzip file (RFC 1952; the first member).
    public static func decompress(_ data: Data) throws -> Data {
        guard isGzip(data) else { throw ArchiveFailure.notAnArchive }
        guard data[data.startIndex + 2] == 8 else { throw ArchiveFailure.unsupported("gzip method") }
        let flags = data[data.startIndex + 3]
        var o = 10
        if flags & 0x04 != 0 {  // FEXTRA
            guard o + 2 <= data.count else { throw ArchiveFailure.corrupt }
            o += 2 + data.le16(o)
        }
        for flag in [UInt8(0x08), 0x10] where flags & flag != 0 {  // FNAME, FCOMMENT: zero-terminated
            while o < data.count, data[data.startIndex + o] != 0 { o += 1 }
            o += 1
        }
        if flags & 0x02 != 0 { o += 2 }  // FHCRC
        guard o <= data.count - 8 else { throw ArchiveFailure.corrupt }
        return try inflate(data.part(o, data.count - 8 - o))
    }
}

/// A ZIP archive read from (memory-mapped) data: the list of files from the central directory, and their contents
/// one at a time.
public struct ZipArchive: Sendable {
    public struct Entry: Sendable, Equatable {
        /// Path inside the archive ("activities/123.gpx.gz").
        public var path: String
        var method: Int
        var compressedSize: Int
        public var size: Int
        var localHeader: Int

        public var isDirectory: Bool { path.hasSuffix("/") }
        public var fileName: String { path.split(separator: "/").last.map(String.init) ?? path }
    }

    public let entries: [Entry]
    private let data: Data

    public static func isZip(_ data: Data) -> Bool {
        data.count >= 22 && data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4B
            && data[data.startIndex + 2] == 0x03 && data[data.startIndex + 3] == 0x04
    }

    public init(_ data: Data) throws {
        self.data = data
        guard Self.isZip(data) else { throw ArchiveFailure.notAnArchive }
        // End of central directory: in the last 64 KiB + 22 bytes.
        var eocd: Int?
        var o = data.count - 22
        let lowest = max(0, data.count - 22 - 65_535)
        while o >= lowest {
            if data.le32(o) == 0x0605_4B50 { eocd = o; break }
            o -= 1
        }
        guard let eocd else { throw ArchiveFailure.corrupt }
        var count = data.le16(eocd + 10)
        var directory = data.le32(eocd + 16)
        // ZIP64: the locator just before the EOCD points to the ZIP64 EOCD with the full values.
        if (count == 0xFFFF || directory == 0xFFFF_FFFF), eocd >= 20, data.le32(eocd - 20) == 0x0706_4B50 {
            let z = data.le64(eocd - 20 + 8)
            guard z >= 0, z <= data.count - 56, data.le32(z) == 0x0606_4B50 else { throw ArchiveFailure.corrupt }
            count = data.le64(z + 32)
            directory = data.le64(z + 48)
            guard count >= 0 else { throw ArchiveFailure.corrupt }
        }
        var entries: [Entry] = []
        var p = directory
        for _ in 0..<count {
            guard p >= 0, p <= data.count - 46, data.le32(p) == 0x0201_4B50 else { throw ArchiveFailure.corrupt }
            let method = data.le16(p + 10)
            var compressed = data.le32(p + 20)
            var size = data.le32(p + 24)
            let nameLength = data.le16(p + 28), extraLength = data.le16(p + 30), commentLength = data.le16(p + 32)
            var local = data.le32(p + 42)
            guard p + 46 + nameLength + extraLength <= data.count else { throw ArchiveFailure.corrupt }
            let name = String(decoding: data.part(p + 46, nameLength), as: UTF8.self)
            // ZIP64 extra field: the 64-bit values, in this order, for those marked 0xFFFFFFFF.
            var e = p + 46 + nameLength
            let extraEnd = e + extraLength
            while e + 4 <= extraEnd {
                let id = data.le16(e), length = data.le16(e + 2)
                if id == 0x0001 {
                    var q = e + 4
                    if size == 0xFFFF_FFFF, q + 8 <= extraEnd { size = data.le64(q); q += 8 }
                    if compressed == 0xFFFF_FFFF, q + 8 <= extraEnd { compressed = data.le64(q); q += 8 }
                    if local == 0xFFFF_FFFF, q + 8 <= extraEnd { local = data.le64(q) }
                }
                e += 4 + length
            }
            entries.append(Entry(path: name, method: method, compressedSize: compressed, size: size, localHeader: local))
            p += 46 + nameLength + extraLength + commentLength
        }
        self.entries = entries
    }

    /// The file's bytes.
    public func contents(of entry: Entry) throws -> Data {
        let h = entry.localHeader
        guard h >= 0, h <= data.count - 30, data.le32(h) == 0x0403_4B50 else { throw ArchiveFailure.corrupt }
        let start = h + 30 + data.le16(h + 26) + data.le16(h + 28)
        guard entry.compressedSize >= 0, entry.compressedSize <= data.count - start else { throw ArchiveFailure.corrupt }
        let raw = data.part(start, entry.compressedSize)
        switch entry.method {
        case 0: return Data(raw)
        case 8: return try inflate(Data(raw))
        default: throw ArchiveFailure.unsupported("compression method \(entry.method)")
        }
    }
}
