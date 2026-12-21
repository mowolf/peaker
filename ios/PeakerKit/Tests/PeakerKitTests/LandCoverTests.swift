import Foundation
import Testing
@testable import PeakerKit

struct LandCoverTests {
    /// A `.pkl` file whose payload is stored as is (decoded below with an identity "inflate").
    private func file(lat: Int16, lon: Int16, rows: UInt16, cols: UInt16, classes: [UInt8], codec: UInt8 = 1) -> Data {
        var d = Data("PKL1".utf8)
        for v in [UInt16(bitPattern: lat), UInt16(bitPattern: lon), rows, cols] {
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }
        d.append(contentsOf: [codec, 1, 0, 0])
        withUnsafeBytes(of: UInt32(classes.count).littleEndian) { d.append(contentsOf: $0) }
        d.append(contentsOf: classes)
        return d
    }

    private let identity: TileCodec.Inflate = { data, _ in data }

    @Test func decodesHeaderAndCells() throws {
        let tile = try LandCoverCodec.decode(file(lat: -34, lon: -71, rows: 2, cols: 3, classes: [1, 1, 6, 7, 7, 8]),
                                             inflate: identity)
        #expect(tile.id == TileID(lat: -34, lon: -71))
        #expect(tile.rows == 2 && tile.cols == 3)
        // Row 0 is the north half: lat -33.5…-33.
        #expect(tile.value(latitude: -33.2, longitude: -70.9) == LandCoverClass.tree.rawValue)
        #expect(tile.value(latitude: -33.2, longitude: -70.1) == LandCoverClass.bare.rawValue)
        #expect(tile.value(latitude: -33.8, longitude: -70.5) == LandCoverClass.snow.rawValue)
        // Edges and beyond are clamped.
        #expect(tile.value(latitude: -33, longitude: -71) == LandCoverClass.tree.rawValue)
        #expect(tile.value(latitude: -34, longitude: -70) == LandCoverClass.water.rawValue)
        #expect(tile.value(latitude: -40, longitude: -60) == LandCoverClass.water.rawValue)
    }

    @Test func rejectsBadFiles() {
        #expect(throws: TileDecodingError.badMagic) {
            var d = file(lat: 0, lon: 0, rows: 1, cols: 1, classes: [1])
            d[3] = 0x32
            _ = try LandCoverCodec.decode(d, inflate: identity)
        }
        #expect(throws: TileDecodingError.unsupportedCodec(2)) {
            _ = try LandCoverCodec.decode(file(lat: 0, lon: 0, rows: 1, cols: 1, classes: [1], codec: 2), inflate: identity)
        }
        #expect(throws: TileDecodingError.sizeMismatch(expected: 4, got: 3)) {
            _ = try LandCoverCodec.decode(file(lat: 0, lon: 0, rows: 2, cols: 2, classes: [1, 2, 3]), inflate: identity)
        }
        #expect(throws: TileDecodingError.truncated) {
            _ = try LandCoverCodec.decode(file(lat: 0, lon: 0, rows: 1, cols: 1, classes: [1]).prefix(20), inflate: identity)
        }
    }

    @Test func downsamplingKeepsTheMostCommonClass() {
        let tile = LandCoverTile(id: TileID(lat: 46, lon: 7), rows: 3, cols: 4,
                                 classes: [1, 1, 6, 0,
                                           1, 7, 0, 0,
                                           0, 0, 8, 8])
        let small = tile.downsampled(step: 2)
        #expect(small.rows == 2 && small.cols == 2)
        #expect(small.classes == [1, 6, 0, 8])
        #expect(tile.downsampled(step: 1).classes == tile.classes)
    }

    @Test func coverChangesTheColourOnlyWhereItIsKnown() {
        let grid = HeightGrid(width: 3, height: 1, cellSize: 30, center: GeoCoordinate(latitude: 46, longitude: 7.7),
                              heights: [1200, 1200, 1200])
        var style = MapStyle.alpine
        style.shading = 0
        style.contourOpacity = 0
        let plain = style.render(grid)
        #expect(style.render(grid, cover: [0, 0, 0]) == plain)
        // Forest left, glacier right: darker green on the left, near white on the right.
        let px = style.render(grid, cover: [LandCoverClass.tree.rawValue, 0, LandCoverClass.snow.rawValue])
        #expect(px[1] < plain[1] && px[0] < plain[0])
        #expect(px[8] > 225 && px[9] > 225 && px[10] > 225)
        // The middle pixel borrows a little from both neighbours.
        #expect(px[4...6] != plain[4...6])
    }

    @Test func rockStaysGreyAboveTheSnowTints() {
        let grid = HeightGrid(width: 1, height: 1, cellSize: 30, center: GeoCoordinate(latitude: 46, longitude: 7.7),
                              heights: [4200])
        var style = MapStyle.alpine
        style.shading = 0
        style.contourOpacity = 0
        let snowTint = style.render(grid)
        let rock = style.render(grid, cover: [LandCoverClass.bare.rawValue])
        #expect(snowTint[0] > 245)
        #expect(rock[0] < 215 && rock[2] < 215)
    }

    @Test func waterOnASlopeIsIgnored() {
        // 30 m cells: flat (a lake) vs rising 15 m per cell (a north face in shadow).
        let flat = HeightGrid(width: 3, height: 1, cellSize: 30, center: GeoCoordinate(latitude: 46, longitude: 7.7),
                              heights: [1200, 1200, 1200])
        let steep = HeightGrid(width: 3, height: 1, cellSize: 30, center: GeoCoordinate(latitude: 46, longitude: 7.7),
                               heights: [1200, 1215, 1230])
        var style = MapStyle.alpine
        style.shading = 0
        style.contourOpacity = 0
        let water = [UInt8](repeating: LandCoverClass.water.rawValue, count: 3)
        #expect(style.render(flat, cover: water)[4...6] != style.render(flat)[4...6])
        #expect(style.render(steep, cover: water)[4...6] == style.render(steep)[4...6])
    }

    @Test func palettesCoverEveryClass() {
        for style in [MapStyle.alpine] {
            #expect(style.cover.count == LandCoverClass.allCases.count)
            #expect(style.cover[0].amount == 0)
            #expect(style.cover[Int(LandCoverClass.water.rawValue)].amount == 1)
        }
    }

    @Test func classSamplesLineUpWithHeightSamples() {
        let c = GeoCoordinate(latitude: 46.5, longitude: 7.5)
        let grid = HeightGrid.sample(center: c, size: 20_000, samples: 5) { lat, _ in Float(lat) }
        let classes = HeightGrid.sampleClasses(center: c, size: 20_000, samples: 5) { lat, _ in lat > 46.5 ? 7 : 1 }
        for (h, k) in zip(grid.heights, classes) { #expect((h > 46.5) == (k == 7)) }
    }

    @Test func manifestWithAndWithoutLandCover() throws {
        let base = """
        {"format_version": 1, "code": "CH", "name": "Switzerland", "built_at": "2026-12-01T00:00:00Z", "buffer_km": 50,
         "bbox": [5.9, 45.8, 10.5, 47.8], "tile_codec": "x", "tiles": {"90": [{"name": "N46E007", "bytes": 1, "sha256": "a"}]},
         "peaks": {"path": "p", "bytes": 1, "uncompressed_bytes": 2, "sha256": "b", "count": 3, "schema_version": 1}
        """
        let old = try PackManifest.decode(Data((base + "}").utf8))
        #expect(old.landcover == nil)
        let new = try PackManifest.decode(Data((base + """
        , "landcover": {"90": [{"name": "N46E007", "bytes": 5, "sha256": "c"}], "30": []}}
        """).utf8))
        #expect(new.landcover?["90"]?.first?.bytes == 5)
        #expect(new.landcover?["30"]?.isEmpty == true)
    }

    @Test func organicBordersWanderButKeepTheAreas() {
        // 40×40 cells: forest in the west half, meadow in the east half.
        let n = 40
        let classes = (0..<(n * n)).map { i in UInt8(i % n < n / 2 ? 1 : 3) }
        let tile = LandCoverTile(id: TileID(lat: 46, lon: 7), rows: n, cols: n, classes: classes)
        func at(row: Double, col: Double) -> UInt8 {
            tile.organicValue(latitude: 47 - (row + 0.5) / Double(n), longitude: 7 + (col + 0.5) / Double(n))
        }
        // Away from the border nothing changes; at most ~¾ cell moves.
        for row in 0..<n {
            #expect(at(row: Double(row), col: 5) == 1 && at(row: Double(row), col: 34) == 3)
            #expect(at(row: Double(row), col: 18) == 1 && at(row: Double(row), col: 21) == 3)
        }
        // Along the border the class changes from row to row (sampled at quarter cells): no straight edge.
        let border = (0..<(4 * n)).map { at(row: Double($0) / 4, col: 19.5) }
        #expect(Set(border) == [1, 3])
        // Deterministic, and the noise stays in range.
        #expect(at(row: 7.3, col: 19.6) == at(row: 7.3, col: 19.6))
        for k in 0..<200 {
            let v = LandCoverTile.noise(Double(k) * 0.37, Double(k) * 0.71, seed: 1)
            #expect(v >= -1 && v <= 1)
        }
    }
}
