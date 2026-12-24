import Foundation

/// What the ground is: the classes of ESA WorldCover as stored in the land cover tiles
/// (docs/landcover-format.md; the pipeline's `WORLDCOVER_CLASSES`).
public enum LandCoverClass: UInt8, Sendable, CaseIterable {
    /// No data (not downloaded, or outside the dataset): the map colours by height alone.
    case none = 0
    case tree, shrub, grass, crop, built
    /// Bare or sparsely vegetated: rock, scree, sand.
    case bare
    /// Snow and ice: glaciers, permanent snow.
    case snow
    case water, wetland, mangrove, moss
}

/// A decoded land cover tile: `rows` × `cols` cells covering the 1°×1° tile, row 0 in the north, column 0 in the
/// west. Unlike the elevation tiles the grid is cell-registered: cell (r, c) covers latitudes
/// `lat + 1 - (r + 1) / rows … lat + 1 - r / rows`.
public struct LandCoverTile: Sendable {
    public let id: TileID
    public let rows: Int
    public let cols: Int
    /// `LandCoverClass` raw values, row-major.
    public let classes: [UInt8]

    public init(id: TileID, rows: Int, cols: Int, classes: [UInt8]) {
        precondition(rows >= 1 && cols >= 1 && classes.count == rows * cols)
        self.id = id; self.rows = rows; self.cols = cols; self.classes = classes
    }

    /// Class of the cell containing a coordinate (clamped to the tile).
    @inline(__always)
    public func value(latitude: Double, longitude: Double) -> UInt8 {
        let r = (Double(id.lat + 1) - latitude) * Double(rows)
        let c = (longitude - Double(id.lon)) * Double(cols)
        let row = r < 0 ? 0 : min(Int(r), rows - 1)
        let col = c < 0 ? 0 : min(Int(c), cols - 1)
        return classes[row * cols + col]
    }

    /// Like `value`, at a point moved by up to ~¾ of a cell in a smoothly varying direction, so the borders between
    /// classes (forest, meadow, rock) wander like real ones instead of following the cells' square outline. The
    /// same point always gives the same class; seamless between tiles of the same resolution (the shift depends
    /// on the global cell grid only). For the peak finder's terrain, where the squares show from the ground.
    public func organicValue(latitude: Double, longitude: Double) -> UInt8 {
        // Global cell coordinates, then a shift from two octaves of value noise (wavelengths ~2 and ~0.8 cells).
        let r = (90 - latitude) * Double(rows), c = (longitude + 180) * Double(cols)
        let dr = 0.5 * Self.noise(r * 0.5, c * 0.5, seed: 1) + 0.25 * Self.noise(r * 1.3, c * 1.3, seed: 2)
        let dc = 0.5 * Self.noise(r * 0.5, c * 0.5, seed: 3) + 0.25 * Self.noise(r * 1.3, c * 1.3, seed: 4)
        return value(latitude: latitude - dr / Double(rows), longitude: longitude + dc / Double(cols))
    }

    /// Smooth value noise in −1…1: random values on the integer lattice, interpolated with smoothstep.
    static func noise(_ x: Double, _ y: Double, seed: UInt64) -> Double {
        let x0 = x.rounded(.down), y0 = y.rounded(.down)
        let fx = x - x0, fy = y - y0
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
        let i = Int64(x0), j = Int64(y0)
        let a = lattice(i, j, seed), b = lattice(i + 1, j, seed)
        let c = lattice(i, j + 1, seed), d = lattice(i + 1, j + 1, seed)
        return (a + (b - a) * sx) + ((c + (d - c) * sx) - (a + (b - a) * sx)) * sy
    }

    @inline(__always)
    private static func lattice(_ i: Int64, _ j: Int64, _ seed: UInt64) -> Double {
        // SplitMix64 finaliser over the lattice point.
        var z = UInt64(bitPattern: i) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(bitPattern: j) &* 0xC2B2_AE3D_27D4_EB4F
            ^ seed &* 0x1656_67B1_9E37_79F9
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 52) - 1
    }

    /// `step`×`step` cells merged into one, each the most common class among them (ignoring no data): for the
    /// zoomed-out map, where one texture pixel covers several cells.
    public func downsampled(step: Int) -> LandCoverTile {
        guard step > 1 else { return self }
        let r = (rows + step - 1) / step, c = (cols + step - 1) / step
        var out = [UInt8](repeating: 0, count: r * c)
        var counts = [Int](repeating: 0, count: 256)
        classes.withUnsafeBufferPointer { src in
            for row in 0..<r {
                for col in 0..<c {
                    var best: UInt8 = 0, bestCount = 0
                    let ys = (row * step)..<min(rows, (row + 1) * step), xs = (col * step)..<min(cols, (col + 1) * step)
                    for y in ys {
                        for x in xs {
                            let v = src[y * cols + x]
                            guard v != 0 else { continue }
                            counts[Int(v)] += 1
                            if counts[Int(v)] > bestCount || (counts[Int(v)] == bestCount && v < best) {
                                best = v; bestCount = counts[Int(v)]
                            }
                        }
                    }
                    for y in ys { for x in xs { counts[Int(src[y * cols + x])] = 0 } }
                    out[row * c + col] = best
                }
            }
        }
        return LandCoverTile(id: id, rows: r, cols: c, classes: out)
    }
}

/// Decoder for the `.pkl` land cover format (docs/landcover-format.md).
public enum LandCoverCodec {
    public static let headerSize = 20

    public static func decode(_ data: Data, inflate: TileCodec.Inflate = TileCodec.systemInflate) throws -> LandCoverTile {
        guard data.count >= headerSize else { throw TileDecodingError.truncated }
        let b = [UInt8](data.prefix(headerSize))
        guard b[0] == 0x50, b[1] == 0x4B, b[2] == 0x4C, b[3] == 0x31 else { throw TileDecodingError.badMagic }  // "PKL1"
        func u16(_ i: Int) -> Int { Int(UInt16(b[i]) | UInt16(b[i + 1]) << 8) }
        func i16(_ i: Int) -> Int { Int(Int16(bitPattern: UInt16(u16(i)))) }
        let lat = i16(4), lon = i16(6), rows = u16(8), cols = u16(10)
        guard b[12] == 1 else { throw TileDecodingError.unsupportedCodec(b[12]) }
        guard b[13] == 1 else { throw TileDecodingError.unsupportedLayout }  // class scheme: WorldCover v1
        let length = u16(16) | u16(18) << 16
        guard rows >= 1, cols >= 1, lat >= -90, lat <= 89, lon >= -180, lon <= 179 else {
            throw TileDecodingError.truncated
        }
        guard data.count >= headerSize + length else { throw TileDecodingError.truncated }
        let start = data.startIndex + headerSize
        let n = rows * cols
        let raw = try inflate(data.subdata(in: start..<(start + length)), n)
        guard raw.count == n else { throw TileDecodingError.sizeMismatch(expected: n, got: raw.count) }
        return LandCoverTile(id: TileID(lat: lat, lon: lon), rows: rows, cols: cols, classes: [UInt8](raw))
    }
}

public extension HeightGrid {
    /// Land cover class of each sample of the grid `HeightGrid.sample` makes with the same arguments
    /// (row-major, row 0 in the north), for `MapStyle.render(_:cover:)`.
    static func sampleClasses(center: GeoCoordinate, size: Double, samples: Int,
                              classAt: (Double, Double) -> UInt8) -> [UInt8] {
        sampleValues(center: center, size: size, samples: samples, classAt)
    }
}
