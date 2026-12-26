import Foundation
import Testing
@testable import PeakerKit

struct MapLinesTests {
    /// Two countries side by side: A from 0° to 1° E, B from 1° to 2° E, both 0° to 1° N; 10 pixels per degree.
    private func twoCountries() -> (CountryOutlines, [UInt16], (Double, Double) -> (x: Double, y: Double)) {
        func square(_ w: Float) -> [SIMD2<Float>] { [SIMD2(w, 0), SIMD2(w + 1, 0), SIMD2(w + 1, 1), SIMD2(w, 1)] }
        let outlines = CountryOutlines(countries: [
            .init(code: "AA", rings: [square(0)], west: 0, south: 0, east: 1, north: 1),
            .init(code: "BB", rings: [square(1)], west: 1, south: 0, east: 2, north: 1),
        ])
        let pixel: (Double, Double) -> (x: Double, y: Double) = { lon, lat in (lon * 10, (1 - lat) * 10) }
        let mask = outlines.mask(width: 20, height: 10, bounds: (0, 0, 2, 1), pixel: pixel)
        return (outlines, mask, pixel)
    }

    @Test func borderDistanceToTheSharedEdgeOnly() {
        let (outlines, mask, pixel) = twoCountries()
        let d = outlines.borderDistance(width: 20, height: 10, bounds: (0, 0, 2, 1), mask: mask, limit: 12, pixel: pixel)
        #expect(abs(d[5 * 20 + 9] - 0.5) < 1e-4)  // next to the border at x = 10
        #expect(abs(d[5 * 20 + 10] - 0.5) < 1e-4)
        #expect(abs(d[0 * 20 + 5] - 4.5) < 1e-4)  // the coast at the top doesn't count
        #expect(d[5 * 20 + 0] == 9.5)
    }

    @Test func packedHeightsAndGround() {
        let grid = HeightGrid(width: 3, height: 1, cellSize: 30, center: GeoCoordinate(latitude: 46, longitude: 7),
                              heights: [1000, 1000, 0])
        let px = MapLines.texture(grid, known: [true, false, false], countries: nil, borderDistance: [0, 6, 12])
        func packed(_ i: Int) -> Int { Int(px[i * 4]) << 8 | Int(px[i * 4 + 1]) }
        #expect(packed(0) & 3 == 2)  // downloaded land
        #expect(packed(1) & 3 == 1)  // land from the world relief
        #expect(packed(2) & 3 == 0)  // sea
        #expect(packed(0) >> 2 > 500 + 500)  // smoothed with the sea next to it, still well above 500 m
        #expect(px[2] == 0 && px[6] == 128 && px[10] == 255)  // border distance
    }

    /// The GPU gets the distances alone (`MapLayer.metal`): the same bytes as in the CPU's texture.
    @Test(arguments: [true, false]) func distancesAloneAsInTheTexture(hasLines: Bool) {
        let n = 40
        let grid = HeightGrid(width: n, height: n, cellSize: 30, center: GeoCoordinate(latitude: 46, longitude: 7),
                              heights: Array(repeating: 500, count: n * n))
        let borders: [Float]? = hasLines ? (0..<n * n).map { Float($0 % 25) / 2 } : nil
        let water = hasLines ? (distance: (0..<n * n).map { Float($0 % 33) / 4 }, stream: (0..<n * n).map { $0 % 3 == 0 }) : nil
        let texture = MapLines.texture(grid, known: nil, countries: nil, borderDistance: borders, waterways: water)
        var bytes = [UInt8](repeating: 1, count: n * n * 2)
        bytes.withUnsafeMutableBufferPointer {
            MapLines.writeDistances(width: n, height: n, borderDistance: borders, waterways: water, into: $0)
        }
        #expect((0..<n * n).allSatisfy { bytes[$0 * 2] == texture[$0 * 4 + 2] && bytes[$0 * 2 + 1] == texture[$0 * 4 + 3] })
    }
}
