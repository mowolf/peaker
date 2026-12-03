import Foundation
import Testing
@testable import PeakerKit

struct MapStyleTests {
    @Test func tintsInterpolateAndClamp() {
        let style = MapStyle(tints: [.init(0, 0, 0, 0), .init(1000, 1, 0.5, 0)], water: (0, 0, 1), noData: (0.5, 0.5, 0.5),
                             shading: 0, contourInterval: 100, indexContourEvery: 5, contourColor: (0, 0, 0), contourOpacity: 0)
        #expect(style.tint(500) == (0.5, 0.25, 0))
        #expect(style.tint(-10) == (0, 0, 0))
        #expect(style.tint(9000) == (1, 0.5, 0))
    }

    @Test func slopesFacingTheLightAreBrighter() {
        // Light from the north-west: a slope rising to the south-east faces it.
        let lit = MapStyle.shade(dzdx: 0.5, dzdy: -0.5)  // rises east and south
        let dark = MapStyle.shade(dzdx: -0.5, dzdy: 0.5)
        let flat = MapStyle.shade(dzdx: 0, dzdy: 0)
        #expect(dark < flat)
        #expect(dark < lit)
    }

    @Test func renderMarksWaterNoDataAndContours() {
        // 9×1: sea, a gentle slope 170…230 m (10 m per pixel, a 200 m contour at the fifth pixel), no data.
        let grid = HeightGrid(width: 9, height: 1, cellSize: 30, center: GeoCoordinate(latitude: 46, longitude: 7.7),
                              heights: [0, 170, 180, 190, 200, 210, 220, 230, .nan])
        var style = MapStyle.alpine
        style.shading = 0
        let px = style.render(grid)
        #expect(px.count == 36)
        #expect(Array(px[0..<3]) == [153, 193, 224])  // water (0.60, 0.76, 0.88)
        #expect(Array(px[32..<35]) == [216, 216, 216])  // no data
        let plain = style.tint(200)
        #expect(Float(px[16]) < plain.r * 255 - 5)  // contour drawn darker over the 200 m sample
    }

    @Test func crowdedContoursFadeOut() {
        // 100 m per pixel: contours would be one pixel apart, so none are drawn.
        let grid = HeightGrid(width: 5, height: 1, cellSize: 30, center: GeoCoordinate(latitude: 46, longitude: 7.7),
                              heights: [1150, 1250, 1350, 1450, 1550])
        var style = MapStyle.alpine
        style.shading = 0
        style.indexContourEvery = 1000  // no index contour in this range
        var flat = style
        flat.contourOpacity = 0
        #expect(style.render(grid) == flat.render(grid))
    }

    @Test func gridPositions() {
        let c = GeoCoordinate(latitude: 46, longitude: 7.7)
        let grid = HeightGrid.sample(center: c, size: 10_000, samples: 11) { _, _ in 100 }
        #expect(grid.cellSize == 1000)
        let p = grid.position(of: c)
        #expect(abs(p.row - 5) < 1e-6 && abs(p.col - 5) < 1e-6)
        let north = grid.position(of: GeoCoordinate(latitude: 46 + 5000 / 111_320.0, longitude: 7.7))
        #expect(abs(north.row) < 1e-6)
    }
}
