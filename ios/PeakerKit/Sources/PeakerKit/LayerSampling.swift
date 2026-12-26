import Foundation

/// Where a grid's samples lie: a square (or rectangle) of `width`×`height` samples around a centre, row 0 in the north.
/// `HeightGrid` without the heights, for textures whose heights exist only on the GPU.
public struct GridLayout: Sendable, Equatable {
    public let width: Int
    public let height: Int
    /// Distance between neighbouring samples (metres), the same east-west and north-south.
    public let cellSize: Double
    public let center: GeoCoordinate

    public init(width: Int, height: Int, cellSize: Double, center: GeoCoordinate) {
        self.width = width; self.height = height; self.cellSize = cellSize; self.center = center
    }

    /// The layout of `HeightGrid.sample` with the same arguments.
    public init(center: GeoCoordinate, size: Double, samples: Int) {
        self.init(width: samples, height: samples, cellSize: size / Double(samples - 1), center: center)
    }

    /// Grid position (fractional row, col) of a coordinate.
    public func position(of c: GeoCoordinate) -> (row: Double, col: Double) {
        let north = (c.latitude - center.latitude) * 111_320
        let east = (c.longitude - center.longitude) * 111_320 * cos(center.latitude * .pi / 180)
        let half = Double(width - 1) * cellSize / 2
        return ((half - north) / cellSize, (east + half) / cellSize)
    }

    /// Coordinate of a (fractional) sample position: the inverse of `position(of:)`.
    public func coordinate(row: Double, col: Double) -> GeoCoordinate {
        let half = Double(width - 1) * cellSize / 2
        let north = half - row * cellSize, east = col * cellSize - half
        return GeoCoordinate(latitude: center.latitude + north / 111_320,
                             longitude: center.longitude + east / (111_320 * cos(center.latitude * .pi / 180)))
    }
}

/// How the GPU reads a map layer's sources (`MapLayer.metal`): a sample's latitude depends on its row alone and its
/// longitude on its column alone, so what to read is worked out here once per row and once per column, in `Double`,
/// exactly as the CPU does per pixel (`TileTable`, `ElevationTile.height`, `LandCoverTile.value`, `WorldRelief.height`).
public enum LayerSampling {
    /// Two neighbouring samples to mix: `first` × (1 − `fraction`) + `second` × `fraction`. Laid out as in Metal.
    public struct Pair: Sendable, Equatable {
        public var first: UInt32
        public var second: UInt32
        public var fraction: Float
    }

    /// The pixels one tile covers, and the part of the tile they read.
    public struct Window<Tile: Sendable, Sample: Sendable>: Sendable {
        public let tile: Tile
        public let rows: Range<Int>
        public let cols: Range<Int>
        /// Rows and columns of the tile that are read.
        public let tileRows: ClosedRange<Int>
        public let tileCols: ClosedRange<Int>
        /// Per pixel row and column: what to read, counted from the start of `tileRows` and `tileCols`.
        public let rowSamples: [Sample]
        public let colSamples: [Sample]
    }

    /// Latitude of each row and longitude of each column, as `HeightGrid.sample` lays them out.
    static func axes(center: GeoCoordinate, size: Double, samples: Int) -> (latitudes: [Double], longitudes: [Double]) {
        let cell = size / Double(samples - 1)
        let metresPerDegreeLon = 111_320.0 * cos(center.latitude * .pi / 180)
        return ((0..<samples).map { center.latitude + (size / 2 - Double($0) * cell) / 111_320.0 },
                (0..<samples).map { center.longitude + (Double($0) * cell - size / 2) / metresPerDegreeLon })
    }

    /// Runs of equal, non-nil keys.
    private static func bands(_ keys: [Int?]) -> [(key: Int, range: Range<Int>)] {
        var out: [(key: Int, range: Range<Int>)] = []
        var start = 0
        for i in 1...max(1, keys.count) where i >= keys.count || keys[i] != keys[start] {
            if start < keys.count, let key = keys[start] { out.append((key, start..<min(i, keys.count))) }
            start = i
        }
        return out
    }

    /// The tile of each pixel, as `TileTable.Lookup.withTile` picks it.
    private static func windows<Tile, Sample>(
        _ table: TileTable<Tile>, _ axes: (latitudes: [Double], longitudes: [Double]),
        rowSample: (Tile, Double) -> Sample, colSample: (Tile, Double) -> Sample,
        bounds: ([Sample]) -> ClosedRange<Int>, shifted: (Sample, Int) -> Sample) -> [Window<Tile, Sample>] {
        let rowBands = bands(axes.latitudes.map { $0 >= -90 && $0 <= 90 ? min(89, Int($0.rounded(.down))) : nil })
        let colBands = bands(axes.longitudes.map {
            guard $0.isFinite else { return nil }
            let lon = $0 >= -180 && $0 < 180 ? $0 : Geo.normalizedLongitude($0)
            return min(179, Int(lon.rounded(.down)))
        })
        var out: [Window<Tile, Sample>] = []
        for (lat, rows) in rowBands {
            for (lon, cols) in colBands {
                let slot = table.slots[(lat + 90) * 360 + lon + 180]
                guard slot != 0 else { continue }
                let tile = table.tiles[Int(slot) - 1]
                let r = rows.map { rowSample(tile, axes.latitudes[$0]) }, c = cols.map { colSample(tile, axes.longitudes[$0]) }
                let tileRows = bounds(r), tileCols = bounds(c)
                out.append(Window(tile: tile, rows: rows, cols: cols, tileRows: tileRows, tileCols: tileCols,
                                  rowSamples: r.map { shifted($0, tileRows.lowerBound) },
                                  colSamples: c.map { shifted($0, tileCols.lowerBound) }))
            }
        }
        return out
    }

    /// What `HeightGrid.sample` reads from elevation tiles (`ElevationTile.height`).
    public static func elevation(_ tiles: TileTable<ElevationTile>, center: GeoCoordinate, size: Double,
                                 samples: Int) -> [Window<ElevationTile, Pair>] {
        func pair(_ position: Double, count: Int) -> Pair {
            let p = min(max(position, 0), Double(count - 1)), i = min(Int(p), count - 2)
            return Pair(first: UInt32(i), second: UInt32(i + 1), fraction: Float(p - Double(i)))
        }
        return windows(tiles, axes(center: center, size: size, samples: samples),
                       rowSample: { tile, lat in pair((Double(tile.id.lat + 1) - lat) * Double(tile.rows - 1), count: tile.rows) },
                       colSample: { tile, lon in pair((lon - Double(tile.id.lon)) * Double(tile.cols - 1), count: tile.cols) },
                       bounds: bounds, shifted: shifted)
    }

    /// What `HeightGrid.sampleClasses` reads from land cover tiles (`LandCoverTile.value`).
    public static func landCover(_ tiles: TileTable<LandCoverTile>, center: GeoCoordinate, size: Double,
                                 samples: Int) -> [Window<LandCoverTile, UInt32>] {
        func index(_ position: Double, count: Int) -> UInt32 { position < 0 ? 0 : UInt32(min(Int(position), count - 1)) }
        return windows(tiles, axes(center: center, size: size, samples: samples),
                       rowSample: { tile, lat in index((Double(tile.id.lat + 1) - lat) * Double(tile.rows), count: tile.rows) },
                       colSample: { tile, lon in index((lon - Double(tile.id.lon)) * Double(tile.cols), count: tile.cols) },
                       bounds: { Int($0.min()!)...Int($0.max()!) }, shifted: { $0 - UInt32($1) })
    }

    private static func bounds(_ pairs: [Pair]) -> ClosedRange<Int> {
        Int(pairs.map { min($0.first, $0.second) }.min()!)...Int(pairs.map { max($0.first, $0.second) }.max()!)
    }

    private static func shifted(_ pair: Pair, _ by: Int) -> Pair {
        Pair(first: pair.first - UInt32(by), second: pair.second - UInt32(by), fraction: pair.fraction)
    }

    /// The part of the world relief under a layer, and what `HeightGrid.fillMissing` reads of it per row and column.
    public struct ReliefPatch: Sendable {
        public let width: Int
        public let height: Int
        /// Metres, row-major.
        public let heights: [UInt16]
        public let rowSamples: [Pair]
        public let colSamples: [Pair]
    }

    public static func relief(_ relief: WorldRelief, layout: GridLayout) -> ReliefPatch {
        let middle = Double(layout.width - 1) / 2, metresPerDegreeLon = 111_320 * cos(layout.center.latitude * .pi / 180)
        let ys = (0..<layout.height).map { row -> Double in
            let lat = layout.center.latitude + (middle - Double(row)) * layout.cellSize / 111_320
            return (90 - lat) / 180 * Double(relief.height) - 0.5
        }
        let xs = (0..<layout.width).map { col -> Double in
            let lon = layout.center.longitude + (Double(col) - middle) * layout.cellSize / metresPerDegreeLon
            return (lon + 180) / 360 * Double(relief.width) - 0.5
        }
        func row(_ r: Int) -> Int { min(max(r, 0), relief.height - 1) }
        let top = row(Int(ys[0].rounded(.down))), bottom = row(Int(ys[ys.count - 1].rounded(.down)) + 1)
        // Columns wrap around the Earth: copied in order, however far beyond the date line they count.
        let west = Int(xs[0].rounded(.down)), east = Int(xs[xs.count - 1].rounded(.down)) + 1
        let width = east - west + 1, height = bottom - top + 1
        var heights: [UInt16] = []
        heights.reserveCapacity(width * height)
        for r in top...bottom {
            for c in west...east { heights.append(relief.heights[r * relief.width + ((c % relief.width) + relief.width) % relief.width]) }
        }
        return ReliefPatch(
            width: width, height: height, heights: heights,
            rowSamples: ys.map { y in
                let y0 = Int(y.rounded(.down))
                return Pair(first: UInt32(row(y0) - top), second: UInt32(row(y0 + 1) - top), fraction: Float(y - Double(y0)))
            },
            colSamples: xs.map { x in
                let x0 = Int(x.rounded(.down))
                return Pair(first: UInt32(x0 - west), second: UInt32(x0 + 1 - west), fraction: Float(x - Double(x0)))
            })
    }
}
