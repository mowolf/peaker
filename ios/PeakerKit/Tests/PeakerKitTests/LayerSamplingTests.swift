import Foundation
import Testing
@testable import PeakerKit

/// `LayerSampling` must read exactly what the CPU reads per pixel: here its rows and columns are put together again.
struct LayerSamplingTests {
    private func tile(_ lat: Int, _ lon: Int, _ n: Int) -> ElevationTile {
        ElevationTile(id: TileID(lat: lat, lon: lon), rows: n, cols: n,
                      heights: (0..<n * n).map { Int16(truncatingIfNeeded: ($0 &* 7919 &+ lat &* 31 &+ lon) % 4000) })
    }

    @Test(arguments: [GeoCoordinate(latitude: 47.02, longitude: 11.01), GeoCoordinate(latitude: -33.01, longitude: -70.02),
                      GeoCoordinate(latitude: 0.01, longitude: 0.01), GeoCoordinate(latitude: 52, longitude: 179.98)])
    func elevationAsTheCPU(center: GeoCoordinate) {
        // Fine and coarse tiles side by side, one missing.
        let la = Int(center.latitude.rounded(.down)), lo = Int(center.longitude.rounded(.down))
        var tiles: [TileID: ElevationTile] = [:]
        for (dy, dx, n) in [(0, 0, 361), (0, -1, 121), (-1, 0, 121), (0, 1, 121)] {
            let lon = lo + dx > 179 ? lo + dx - 360 : lo + dx
            let t = tile(la + dy, lon, n)
            tiles[t.id] = t
        }
        let table = TileTable(tiles), size = 90_000.0, n = 201
        let expected = table.withLookup { lookup in
            HeightGrid.sample(center: center, size: size, samples: n) { lat, lon in
                lookup.withTile(latitude: lat, longitude: lon) { $0.height(latitude: lat, longitude: lon) }
            }
        }
        var got = [Float](repeating: .nan, count: n * n)
        for w in LayerSampling.elevation(table, center: center, size: size, samples: n) {
            for (row, r) in zip(w.rows, w.rowSamples) {
                for (col, c) in zip(w.cols, w.colSamples) {
                    func h(_ a: UInt32, _ b: UInt32) -> Float {
                        Float(w.tile.heights[(w.tileRows.lowerBound + Int(a)) * w.tile.cols + w.tileCols.lowerBound + Int(b)])
                    }
                    let top = h(r.first, c.first) * (1 - c.fraction) + h(r.first, c.second) * c.fraction
                    let bottom = h(r.second, c.first) * (1 - c.fraction) + h(r.second, c.second) * c.fraction
                    got[row * n + col] = top * (1 - r.fraction) + bottom * r.fraction
                }
            }
        }
        #expect(zip(got, expected.heights).allSatisfy { $0 == $1 || ($0.isNaN && $1.isNaN) })
        #expect(got.contains { $0.isNaN } && got.contains { !$0.isNaN })
    }

    @Test func landCoverAsTheCPU() {
        let center = GeoCoordinate(latitude: 46.98, longitude: 10.99), size = 70_000.0, n = 180
        var tiles: [TileID: LandCoverTile] = [:]
        for (lat, lon, cells) in [(46, 10, 300), (47, 11, 120), (46, 11, 120)] {
            let id = TileID(lat: lat, lon: lon)
            tiles[id] = LandCoverTile(id: id, rows: cells, cols: cells, classes: (0..<cells * cells).map { UInt8($0 * 13 % 11 + 1) })
        }
        let table = TileTable(tiles)
        let expected = table.withLookup { lookup in
            HeightGrid.sampleClasses(center: center, size: size, samples: n) { lat, lon in
                lookup.withTile(latitude: lat, longitude: lon) { $0.value(latitude: lat, longitude: lon) } ?? 0
            }
        }
        var got = [UInt8](repeating: 0, count: n * n)
        for w in LayerSampling.landCover(table, center: center, size: size, samples: n) {
            for (row, r) in zip(w.rows, w.rowSamples) {
                for (col, c) in zip(w.cols, w.colSamples) {
                    got[row * n + col] = w.tile.classes[(w.tileRows.lowerBound + Int(r)) * w.tile.cols + w.tileCols.lowerBound + Int(c)]
                }
            }
        }
        #expect(got == expected)
    }

    @Test(arguments: [GeoCoordinate(latitude: 47, longitude: 11), GeoCoordinate(latitude: -17, longitude: 179.5),
                      GeoCoordinate(latitude: 84, longitude: -179.9)])
    func reliefAsTheCPU(center: GeoCoordinate) {
        let relief = WorldRelief(width: 720, height: 360, heights: (0..<720 * 360).map { UInt16($0 * 37 % 5000) })
        let n = 150
        var grid = HeightGrid(width: n, height: n, cellSize: 1_500_000 / Double(n - 1), center: center,
                              heights: Array(repeating: .nan, count: n * n))
        let layout = grid.layout
        _ = grid.fillMissing { relief.height(latitude: $0, longitude: $1) }
        let p = LayerSampling.relief(relief, layout: layout)
        var got: [Float] = []
        for r in p.rowSamples {
            for c in p.colSamples {
                func h(_ a: UInt32, _ b: UInt32) -> Float { Float(p.heights[Int(a) * p.width + Int(b)]) }
                let top = h(r.first, c.first) * (1 - c.fraction) + h(r.first, c.second) * c.fraction
                let bottom = h(r.second, c.first) * (1 - c.fraction) + h(r.second, c.second) * c.fraction
                got.append(top * (1 - r.fraction) + bottom * r.fraction)
            }
        }
        #expect(got == grid.heights)
    }
}
