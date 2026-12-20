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

    @Test func normalShadingMatchesSlopeAndAspect() {
        // Keep the original cartographic formula as an independent reference.
        for x in stride(from: Float(-4), through: 4, by: 0.125) {
            for y in stride(from: Float(-4), through: 4, by: 0.125) {
                let slope = atan(hypot(x, y)), aspect = atan2(-x, -y)
                let altitude: Float = 45 * .pi / 180, azimuth: Float = 315 * .pi / 180
                let expected = max(0, min(1, sin(altitude) * cos(slope)
                                         + cos(altitude) * sin(slope) * cos(azimuth - aspect)))
                #expect(abs(MapStyle.shade(dzdx: x, dzdy: y) - expected) < 1e-6)
            }
        }
    }

    @Test func rollingSmoothingMatchesFullImageReference() {
        for (w, h) in [(1, 1), (1, 9), (9, 1), (3, 4), (17, 19)] {
            let values: [Float] = (0..<(w * h)).map { i in
                i % 7 == 0 ? .nan : Float((i * 37) % 3000)
            }
            let actual = MapStyle.smoothed(values, width: w, height: h)
            // Direct 5×5 convolution verifies edges, missing samples and ring wraparound.
            let kernel: [Float] = [1, 4, 6, 4, 1]
            for r in 0..<h {
                for c in 0..<w {
                    var sum: Float = 0, weight: Float = 0
                    for y in 0..<5 {
                        for x in 0..<5 {
                            let rr = min(max(r + y - 2, 0), h - 1)
                            let cc = min(max(c + x - 2, 0), w - 1)
                            let v = values[rr * w + cc], k = kernel[y] * kernel[x]
                            if !v.isNaN { sum += v * k; weight += k }
                        }
                    }
                    if weight == 0 { #expect(actual[r * w + c].isNaN) }
                    else { #expect(abs(actual[r * w + c] - sum / weight) < 0.002) }
                }
            }
        }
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

    @Test func blurSoftensEdgesAndKeepsFlatAreas() {
        // 40×30, left half black, right half white (opaque).
        let w = 40, h = 30
        var pixels = [UInt8](repeating: 255, count: w * h * 4)
        for row in 0..<h { for col in 0..<(w / 2) { for c in 0..<3 { pixels[(row * w + col) * 4 + c] = 0 } } }
        let out = MapStyle.blurred(pixels, width: w, height: h, radius: 2)
        let at = { (row: Int, col: Int) in out[(row * w + col) * 4] }
        #expect(at(15, 0) == 0 && at(15, 39) == 255)  // far from the edge: unchanged
        #expect(at(15, 19) > 60 && at(15, 19) < 128 && at(15, 20) > 128 && at(15, 20) < 195)  // a soft ramp
        #expect(at(0, 19) == at(29, 19))  // the same in every row
        #expect(out[(15 * w + 19) * 4 + 3] == 255)  // alpha stays
        #expect(MapStyle.blurred(pixels, width: w, height: h, radius: 0) == pixels)
    }
}
