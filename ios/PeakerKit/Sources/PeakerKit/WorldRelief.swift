import Foundation

/// Heights of the whole Earth on a coarse grid (~5 km, ETOPO 2022), shipped with the app: the globe and the map
/// beyond the downloaded countries (drawn there in grey). Format `PKR1`: pipeline/peaker_pipeline/relief.py.
public struct WorldRelief: Sendable {
    public let width: Int
    public let height: Int
    /// Metres, row-major, row 0 in the north; sea 0.
    public let heights: [UInt16]

    public static let headerSize = 16

    public init(width: Int, height: Int, heights: [UInt16]) {
        precondition(heights.count == width * height)
        self.width = width; self.height = height; self.heights = heights
    }

    public init(data: Data, inflate: TileCodec.Inflate = TileCodec.systemInflate) throws {
        guard data.count >= Self.headerSize else { throw TileDecodingError.truncated }
        let b = [UInt8](data.prefix(Self.headerSize))
        guard b[0] == 0x50, b[1] == 0x4B, b[2] == 0x52, b[3] == 0x31 else { throw TileDecodingError.badMagic }  // "PKR1"
        let w = Int(b[4]) | Int(b[5]) << 8, h = Int(b[6]) | Int(b[7]) << 8
        let length = Int(b[8]) | Int(b[9]) << 8 | Int(b[10]) << 16 | Int(b[11]) << 24
        guard b[12] == 1 else { throw TileDecodingError.unsupportedCodec(b[12]) }
        guard w > 0, h > 0, data.count >= Self.headerSize + length else { throw TileDecodingError.truncated }
        let start = data.startIndex + Self.headerSize
        let n = w * h
        let raw = try inflate(data.subdata(in: start..<(start + length)), 2 * n)
        guard raw.count == 2 * n else { throw TileDecodingError.sizeMismatch(expected: 2 * n, got: raw.count) }
        var heights = [UInt16](repeating: 0, count: n)
        raw.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            let bytes = p.bindMemory(to: UInt8.self)
            for row in 0..<h {
                var v: UInt16 = 0
                for col in 0..<w {
                    let i = row * w + col
                    v = v &+ (UInt16(bytes[i]) | UInt16(bytes[n + i]) << 8)
                    heights[i] = v
                }
            }
        }
        self.init(width: w, height: h, heights: heights)
    }

    /// Height (metres) at a coordinate, interpolated between the cell centres; longitudes wrap around.
    public func height(latitude: Double, longitude: Double) -> Float {
        let y = (90 - latitude) / 180 * Double(height) - 0.5
        let x = (longitude + 180) / 360 * Double(width) - 0.5
        let y0 = Int(y.rounded(.down)), x0 = Int(x.rounded(.down))
        let fy = Float(y - Double(y0)), fx = Float(x - Double(x0))
        func at(_ r: Int, _ c: Int) -> Float {
            let row = min(max(r, 0), height - 1)
            let col = ((c % width) + width) % width
            return Float(heights[row * width + col])
        }
        let top = at(y0, x0) * (1 - fx) + at(y0, x0 + 1) * fx
        let bottom = at(y0 + 1, x0) * (1 - fx) + at(y0 + 1, x0 + 1) * fx
        return top * (1 - fy) + bottom * fy
    }
}

public extension HeightGrid {
    /// Fill the samples without data (NaN) from `value` (e.g. the world relief); returns which samples had data.
    mutating func fillMissing(_ value: (Double, Double) -> Float) -> [Bool] {
        var known = [Bool](repeating: true, count: heights.count)
        let w = width, h = height, size = cellSize, center = center
        let metresPerDegreeLon = 111_320 * cos(center.latitude * .pi / 180)
        // Rows in parallel: `value` must only read shared state.
        known.withUnsafeMutableBufferPointer { known in
            nonisolated(unsafe) let known = known
            Parallel.writeRows(&heights, rows: h) { rows, heights in
                for row in rows {
                    let north = (Double(w - 1) / 2 - Double(row)) * size  // as `coordinate(row:col:)`
                    let lat = center.latitude + north / 111_320
                    for col in 0..<w where heights[row * w + col].isNaN {
                        let east = (Double(col) - Double(w - 1) / 2) * size
                        heights[row * w + col] = value(lat, center.longitude + east / metresPerDegreeLon)
                        known[row * w + col] = false
                    }
                }
            }
        }
        return known
    }
}

public extension HeightGrid {
    /// Where heights come from the coarse world relief (`known` false), sea and land follow the country outlines
    /// (sharper than ~5 km cells): outside every country sea level, inside one at least a metre above it.
    mutating func alignCoasts(known: [Bool], countries mask: [UInt16]) {
        for i in 0..<heights.count where !known[i] {
            if mask[i] == 0 {
                heights[i] = 0
            } else if mask[i] != CountryOutlines.lake, !(heights[i] > 0.5) {
                heights[i] = 1
            }
        }
    }
}

public extension MapStyle {
    /// Land without downloaded data in grey: the style's colours (height tint, shading, contours, borders) with
    /// the colour taken out. `known`: per pixel, whether its heights come from downloaded tiles.
    func grayOut(_ pixels: inout [UInt8], grid: HeightGrid, known: [Bool], countries mask: [UInt16]? = nil) {
        for i in 0..<known.count where !known[i] {
            let h = grid.heights[i]
            if h.isNaN || h <= 0.5 { continue }  // sea
            if let mask, mask[i] == CountryOutlines.lake { continue }
            let r = Float(pixels[i * 4]), g = Float(pixels[i * 4 + 1]), b = Float(pixels[i * 4 + 2])
            let y = UInt8(max(0, min(255, 0.3 * r + 0.59 * g + 0.11 * b)))
            pixels[i * 4] = y; pixels[i * 4 + 1] = y; pixels[i * 4 + 2] = y
        }
    }
}
