import Foundation
import Testing
@testable import PeakerKit

struct WorldReliefTests {
    static let shipped = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Peaker/Resources/WorldRelief.bin")

    @Test func shippedFileDecodes() throws {
        let relief = try WorldRelief(data: Data(contentsOf: Self.shipped))
        #expect(relief.width == 8192 && relief.height == 4096)
        // The Alps around Zermatt are high, the Atlantic is sea (0), the Po valley low.
        #expect(relief.height(latitude: 46.0, longitude: 7.75) > 1800)
        #expect(relief.height(latitude: 30, longitude: -40) == 0)
        #expect(relief.height(latitude: 45.1, longitude: 10.5) < 200)
    }

    @Test func interpolatesAndWraps() {
        // 4 × 2 cells: centres at longitudes -135, -45, 45, 135 and latitudes 45, -45.
        let relief = WorldRelief(width: 4, height: 2, heights: [100, 200, 300, 400, 0, 0, 0, 0])
        #expect(relief.height(latitude: 45, longitude: -135) == 100)
        #expect(relief.height(latitude: 45, longitude: -90) == 150)
        #expect(relief.height(latitude: 45, longitude: 180) == 250)  // between 135 and -135 across the date line
        #expect(relief.height(latitude: 0, longitude: -135) == 50)
    }

    @Test func unknownLandIsGrey() {
        let grid = HeightGrid(width: 3, height: 1, cellSize: 1000, center: GeoCoordinate(latitude: 46, longitude: 7),
                              heights: [1500, 1500, 0])
        let style = MapStyle.alpine
        var px = style.render(grid)
        let original = px
        style.grayOut(&px, grid: grid, known: [true, false, false])
        #expect(Array(px[0..<4]) == Array(original[0..<4]))  // downloaded: unchanged
        #expect(px[4] == px[5] && px[5] == px[6])  // not downloaded: grey
        #expect(Array(px[8..<12]) == Array(original[8..<12]))  // sea keeps its colour
    }
}
