import Foundation

/// A decoded elevation tile: point-registered grid, row 0 = northern edge, column 0 = western edge.
public struct ElevationTile: Sendable {
    public let id: TileID
    public let rows: Int
    public let cols: Int
    /// Metres, row-major. Settable inside PeakerKit so `SummitBurnIn` can raise summits in place
    /// (a 30 m tile is 26 MB; a copy per tile adds up).
    public internal(set) var heights: [Int16]
    public let minHeight: Int16
    public internal(set) var maxHeight: Int16

    public init(id: TileID, rows: Int, cols: Int, heights: [Int16]) {
        precondition(rows >= 2 && cols >= 2 && heights.count == rows * cols)
        self.id = id
        self.rows = rows
        self.cols = cols
        self.heights = heights
        self.minHeight = heights.min() ?? 0
        self.maxHeight = heights.max() ?? 0
    }

    /// Bilinear height at a coordinate inside this tile (clamped to the tile).
    @inline(__always)
    public func height(latitude: Double, longitude: Double) -> Float {
        let r = (Double(id.lat + 1) - latitude) * Double(rows - 1)
        let c = (longitude - Double(id.lon)) * Double(cols - 1)
        return height(row: r, col: c)
    }

    @inline(__always)
    public func height(row: Double, col: Double) -> Float {
        let r = min(max(row, 0), Double(rows - 1))
        let c = min(max(col, 0), Double(cols - 1))
        let r0 = min(Int(r), rows - 2), c0 = min(Int(c), cols - 2)
        let fr = Float(r - Double(r0)), fc = Float(c - Double(c0))
        return heights.withUnsafeBufferPointer { h in
            let i = r0 * cols + c0
            let top = Float(h[i]) * (1 - fc) + Float(h[i + 1]) * fc
            let bottom = Float(h[i + cols]) * (1 - fc) + Float(h[i + cols + 1]) * fc
            return top * (1 - fr) + bottom * fr
        }
    }

    /// Like `height`, but interpolated with a Catmull–Rom spline through the 4×4 samples around the point instead
    /// of bilinearly. It passes through the same samples (nothing is blurred), but the slope changes smoothly
    /// across cell edges: lit from the side, bilinear heights show every cell as a flat facet (the peak finder's
    /// terrain, where 90 m cells are a few pixels wide).
    public func smoothHeight(latitude: Double, longitude: Double) -> Float {
        let r = min(max((Double(id.lat + 1) - latitude) * Double(rows - 1), 0), Double(rows - 1))
        let c = min(max((longitude - Double(id.lon)) * Double(cols - 1), 0), Double(cols - 1))
        let r0 = min(Int(r), rows - 2), c0 = min(Int(c), cols - 2)
        let wr = Self.catmullRom(Float(r - Double(r0))), wc = Self.catmullRom(Float(c - Double(c0)))
        return heights.withUnsafeBufferPointer { h in
            var sum: Float = 0
            for i in 0..<4 {
                let row = min(max(r0 - 1 + i, 0), rows - 1) * cols
                var line: Float = 0
                for j in 0..<4 { line += wc[j] * Float(h[row + min(max(c0 - 1 + j, 0), cols - 1)]) }
                sum += wr[i] * line
            }
            return sum
        }
    }

    /// Catmull–Rom weights of the samples at −1, 0, 1, 2 for a point `t` (0…1) between 0 and 1.
    @inline(__always)
    static func catmullRom(_ t: Float) -> SIMD4<Float> {
        let t2 = t * t, t3 = t2 * t
        return SIMD4(0.5 * (-t3 + 2 * t2 - t), 0.5 * (3 * t3 - 5 * t2 + 2), 0.5 * (-3 * t3 + 4 * t2 + t),
                     0.5 * (t3 - t2))
    }
}

public enum TileDecodingError: Error, Equatable {
    case badMagic
    case truncated
    case unsupportedCodec(UInt8)
    case unsupportedLayout
    case sizeMismatch(expected: Int, got: Int)
}

/// Decoder for the `.pkt` format (docs/tile-format.md).
public enum TileCodec {
    /// Raw DEFLATE decompression: (compressed payload, expected output size) → bytes.
    public typealias Inflate = @Sendable (Data, Int) throws -> Data

    public struct Header: Sendable, Equatable {
        public var lat: Int, lon: Int, rows: Int, cols: Int
        public var scale: Float, offset: Float
        public var codec: UInt8, predictor: UInt8, layout: UInt8
        public var minHeight: Int, maxHeight: Int
        public var payloadLength: Int
    }

    public static let headerSize = 32

    public static func header(of data: Data) throws -> Header {
        guard data.count >= headerSize else { throw TileDecodingError.truncated }
        let b = [UInt8](data.prefix(headerSize))
        guard b[0] == 0x50, b[1] == 0x4B, b[2] == 0x54, b[3] == 0x31 else { throw TileDecodingError.badMagic }  // "PKT1"
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        func i16(_ i: Int) -> Int { Int(Int16(bitPattern: u16(i))) }
        func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
        func f32(_ i: Int) -> Float { Float(bitPattern: u32(i)) }
        return Header(lat: i16(4), lon: i16(6), rows: Int(u16(8)), cols: Int(u16(10)),
                      scale: f32(12), offset: f32(16), codec: b[20], predictor: b[21], layout: b[22],
                      minHeight: i16(24), maxHeight: i16(26), payloadLength: Int(u32(28)))
    }

    public static func decode(_ data: Data, inflate: Inflate = TileCodec.systemInflate) throws -> ElevationTile {
        let h = try header(of: data)
        guard h.codec == 1 else { throw TileDecodingError.unsupportedCodec(h.codec) }
        guard h.predictor == 1, h.layout == 1 else { throw TileDecodingError.unsupportedLayout }
        guard data.count >= headerSize + h.payloadLength else { throw TileDecodingError.truncated }
        guard h.rows >= 2, h.cols >= 2 else { throw TileDecodingError.unsupportedLayout }
        let start = data.startIndex + headerSize
        let payload = data.subdata(in: start..<(start + h.payloadLength))
        let n = h.rows * h.cols
        let planes = try inflate(payload, 2 * n)
        guard planes.count == 2 * n else { throw TileDecodingError.sizeMismatch(expected: 2 * n, got: planes.count) }
        // Decode straight from the inflated bytes (no copy into an array first).
        let heights = planes.withUnsafeBytes { raw in
            decodeResidualPlanes(raw.bindMemory(to: UInt8.self), rows: h.rows, cols: h.cols, scale: h.scale,
                                 offset: h.offset)
        }
        return ElevationTile(id: TileID(lat: h.lat, lon: h.lon), rows: h.rows, cols: h.cols, heights: heights)
    }

    /// Undo byte planes + planar predictor (mod 2^16), then quantisation.
    public static func decodeResidualPlanes(_ p: [UInt8], rows: Int, cols: Int, scale: Float, offset: Float) -> [Int16] {
        precondition(p.count == 2 * rows * cols)
        return p.withUnsafeBufferPointer { decodeResidualPlanes($0, rows: rows, cols: cols, scale: scale, offset: offset) }
    }

    /// Same, from a buffer. Writes the heights directly and keeps only two rows of predictor state, so a
    /// 30 m tile (3601², 26 MB of heights) needs no extra full-size arrays while decoding.
    public static func decodeResidualPlanes(_ p: UnsafeBufferPointer<UInt8>, rows: Int, cols: Int, scale: Float,
                                            offset: Float) -> [Int16] {
        let n = rows * cols
        precondition(p.count == 2 * n)
        let integer = scale == 1 && offset == offset.rounded()
        let intOffset = integer ? Int32(offset) : 0
        var previous = [UInt16](repeating: 0, count: cols)
        var current = [UInt16](repeating: 0, count: cols)
        return [Int16](unsafeUninitializedCapacity: n) { out, initialized in
            previous.withUnsafeMutableBufferPointer { prevBuf in
                current.withUnsafeMutableBufferPointer { curBuf in
                    var prev = prevBuf, cur = curBuf
                    for r in 0..<rows {
                        let row = r * cols
                        for c in 0..<cols {
                            let i = row + c
                            let res = UInt16(p[i]) << 8 | UInt16(p[n + i])
                            let pred: UInt16
                            if r == 0 {
                                pred = c > 0 ? cur[c - 1] : 0
                            } else if c == 0 {
                                pred = prev[0]
                            } else {
                                pred = cur[c - 1] &+ prev[c] &- prev[c - 1]
                            }
                            let q = res &+ pred
                            cur[c] = q
                            out[i] = integer ? Int16(clamping: Int32(q) + intOffset)
                                : Int16(clamping: Int((Float(q) * scale + offset).rounded()))
                        }
                        swap(&prev, &cur)
                    }
                }
            }
            initialized = n
        }
    }

    /// Raw DEFLATE via Apple's Compression framework (NSData `.zlib` = RFC 1951 without header).
    public static let systemInflate: Inflate = { data, _ in
        #if canImport(Darwin)
        return try (data as NSData).decompressed(using: .zlib) as Data
        #else
        throw TileDecodingError.unsupportedCodec(1)
        #endif
    }
}
