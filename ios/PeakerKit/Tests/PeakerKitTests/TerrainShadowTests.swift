import Foundation
import Testing
@testable import PeakerKit

struct TerrainShadowTests {
    private let center = GeoCoordinate(latitude: 47, longitude: 11)

    @Test func wallCastsShadowAwayFromTheSun() {
        // 20 km square, 100 m cells: flat at 500 m with a 1 km high wall running north-south through the middle.
        let n = 201
        let heights = (0..<(n * n)).map { (i: Int) -> Float in abs(i % n - 100) <= 1 ? 1500 : 500 }
        let grid = HeightGrid(width: n, height: n, cellSize: 100, center: center, heights: heights)
        // Sun in the west, 20° up: the wall's shadow falls east, 1000 / tan 20° ≈ 2.7 km long.
        let samples = 101  // 200 m
        let mask = TerrainShadow.mask(area: grid, samples: samples, layers: [grid], azimuth: 270, altitude: 20)
        let at = { (eastKm: Double) -> UInt8 in
            let col = Int((eastKm + 10) * 5)
            return mask[(50 * samples + col) * 4]
        }
        #expect(at(-3) == 255)  // west of the wall, facing the sun
        #expect(at(1) == 0 && at(2) == 0)  // in the shadow
        #expect(at(4) == 255 && at(8) == 255)  // beyond it
        #expect(mask[3] == 255)  // alpha
        // Sun from the east: the shadow switches sides.
        let morning = TerrainShadow.mask(area: grid, samples: samples, layers: [grid], azimuth: 90, altitude: 20)
        #expect(morning[(50 * samples + Int(8 * 5)) * 4] == 0 && morning[(50 * samples + Int(18 * 5)) * 4] == 255)
        // Below the horizon: all dark.
        let night = TerrainShadow.mask(area: grid, samples: 11, layers: [grid], azimuth: 270, altitude: -10)
        #expect(night.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 })
    }

    @Test func coarserLayerShadowsFinerOne() {
        // A fine flat 4 km grid inside a coarse 40 km one with a high ridge 8 km to the south.
        let fine = HeightGrid(width: 41, height: 41, cellSize: 100, center: center,
                              heights: [Float](repeating: 500, count: 41 * 41))
        let n = 41  // 1 km cells
        let coarse = HeightGrid(width: n, height: n, cellSize: 1000, center: center,
                                heights: (0..<(n * n)).map { (i: Int) -> Float in i / n == 28 ? 3000 : 500 })
        // Low sun in the south (10°): the 2.5 km ridge 8 km away shades the fine grid; high sun (40°) doesn't.
        let low = TerrainShadow.mask(area: fine, samples: 5, layers: [fine, coarse], azimuth: 180, altitude: 10)
        let high = TerrainShadow.mask(area: fine, samples: 5, layers: [fine, coarse], azimuth: 180, altitude: 40)
        #expect(low[(2 * 5 + 2) * 4] == 0)
        #expect(high[(2 * 5 + 2) * 4] == 255)
    }
}
