import Foundation
import Testing
@testable import PeakerKit

struct MapGeometryTests {
    let center = GeoCoordinate(latitude: 46, longitude: 7.7)

    @Test func framePointsAndBack() {
        let frame = MapFrame(center: center, exaggeration: 2)
        let p = frame.point(GeoCoordinate(latitude: 46 + 1000 / 111_320.0, longitude: 7.7), height: 500)
        #expect(abs(p.x) < 1e-4 && abs(p.z + 1) < 1e-4 && abs(p.y - 1) < 1e-4)  // 1 km north = −z, 500 m × 2 = 1 km up
        let back = frame.coordinate(x: 2, z: -3)
        let again = frame.point(back, height: 0)
        #expect(abs(again.x - 2) < 1e-4 && abs(again.z + 3) < 1e-4)
    }

    @Test func curvedFrameLowersDistantGround() {
        let frame = MapFrame(center: center, exaggeration: 1, curvature: true)
        #expect(frame.point(center, height: 1000).y == 1)  // nothing at the centre
        // 100 km north: ~785 m of curvature, less refraction (~0.13): ~683 m, as the horizon engine reckons.
        let far = frame.point(Geo.destination(from: center, bearing: 0, distance: 100_000), height: 0)
        let expected = Float(Geo.curvatureDrop(distance: 100_000) / 1000)
        #expect(abs(far.y + expected) < 1e-3 && expected > 0.6 && expected < 0.8)
        // The mesh is lowered the same way, so terrain, peaks and markers line up.
        let grid = HeightGrid(width: 3, height: 3, cellSize: 50_000, center: center, heights: Array(repeating: 0, count: 9))
        let mesh = TerrainMesh(grid: grid, frame: frame)
        #expect(mesh.positions[4].y == 0)
        #expect(abs(mesh.positions[1].y - frame.point(grid.coordinate(row: 0, col: 1), height: 0).y) < 1e-4)
        // Ground heights too (halfway to the north edge: inside the grid however the rounding goes).
        let halfway = frame.point(grid.coordinate(row: 0.5, col: 1), height: 0)
        #expect(abs((grid.sceneHeight(x: halfway.x, z: halfway.z, frame: frame) ?? .nan) - halfway.y) < 1e-3)
        // Without curvature nothing changes.
        #expect(MapFrame(center: center, exaggeration: 1).drop(x: 100, z: 0) == 0)
    }

    /// The finder's terrain stands where its labels do: in the true direction and distance, however far.
    @Test func curvedFrameKeepsDirections() {
        for latitude in [46.0, -33, 68] {
            let center = GeoCoordinate(latitude: latitude, longitude: 179.5)
            let frame = MapFrame(center: center, exaggeration: 1, curvature: true)
            for bearing in stride(from: 0.0, to: 360, by: 30) {
                let place = Geo.destination(from: center, bearing: bearing, distance: 200_000)
                let p = frame.point(place, height: 0)
                let seen = atan2(Double(p.x), Double(-p.z)) * 180 / .pi
                #expect(abs((seen - bearing + 540).truncatingRemainder(dividingBy: 360) - 180) < 0.01)
                #expect(abs(Double((p.x * p.x + p.z * p.z).squareRoot()) - 200) < 0.01)
                #expect(Geo.distance(frame.coordinate(x: p.x, z: p.z), place) < 5)
            }
            // The mesh's corners too, and the hole for a finer layer lies within that layer.
            let grid = HeightGrid(width: 5, height: 5, cellSize: 30_000, center: center, heights: Array(repeating: 0, count: 25))
            let mesh = TerrainMesh(grid: grid, frame: frame)
            let corner = frame.point(grid.coordinate(row: 0, col: 4), height: 0)
            #expect(abs(mesh.positions[4].x - corner.x) < 1e-3 && abs(mesh.positions[4].z - corner.z) < 1e-3)
            let rect = grid.sceneRect(frame: frame, inset: 0.3)
            for (x, z) in [(rect.minX, rect.minZ), (rect.maxX, rect.minZ), (rect.minX, rect.maxZ), (rect.maxX, rect.maxZ),
                           ((rect.minX + rect.maxX) / 2, rect.minZ), ((rect.minX + rect.maxX) / 2, rect.maxZ)] {
                #expect(grid.sceneHeight(x: x, z: z, frame: frame) != nil)
            }
        }
    }

    @Test func normalTextureFacesTheSlope() {
        // Rising to the north, 1 m per metre (45°): the slope faces south.
        let heights = (0..<9).map { i in Float(2 - i / 3) * 100 + 1000 }  // row 0 (north) highest
        let grid = HeightGrid(width: 3, height: 3, cellSize: 100, center: center, heights: heights)
        let (pixels, w, h) = grid.normalTexture()
        #expect(w == 3 && h == 3 && pixels.count == 36)
        let middle = 4 * 4
        #expect(pixels[middle] == 128)  // no east component
        #expect(abs(Int(pixels[middle + 1]) - 218) <= 1 && abs(Int(pixels[middle + 2]) - 218) <= 1)  // up, south: 0.71
        #expect(pixels[middle + 3] == 255)
        // Every second sample; missing heights are flat.
        let flat = HeightGrid(width: 2, height: 2, cellSize: 100, center: center, heights: [.nan, 0, 500, 500])
        let half = flat.normalTexture(step: 2)
        #expect(half.width == 1 && half.height == 1 && half.pixels == [128, 255, 128, 255])
    }

    /// A sharp summit 50 m ahead stands as high in the finder's 3D terrain as in the terrain itself and in the
    /// outlines, wherever it falls between the samples.
    @Test func focusedGridKeepsSummitsCloseBy() {
        let frame = MapFrame(center: center, exaggeration: 1, curvature: true)
        var settings = HorizonSettings()
        settings.maxDistance = 5000
        #expect(HorizonEngine.sampleDistances(settings).allSatisfy { $0 >= 25 })
        for step in 0..<6 {
            let distance = 50 + Double(step) * 5.3
            let summitLatitude = center.latitude + distance / 111_320
            let metresPerLon = 111_320 * cos(center.latitude * .pi / 180)
            let height = { (lat: Double, lon: Double) -> Float? in
                let north = (lat - summitLatitude) * 111_320, east = (lon - center.longitude) * metresPerLon
                return Float(max(1500, 2039 - (north * north + east * east).squareRoot()))
            }
            let grid = FocusedGrid.sample(center: center, size: 30_000, samples: 801, innerCell: 2.5, heightAt: height)
            let eye = 2039.0 - 24
            let expected = atan(24 / distance) * 180 / .pi
            let highest = TerrainMesh(grid: grid, frame: frame).positions.map { p -> Double in
                let across = Double((p.x * p.x + p.z * p.z).squareRoot()) * 1000
                return across < 10 ? -90 : atan((Double(p.y) * 1000 - eye) / across) * 180 / .pi
            }.max()!
            #expect(abs(highest - expected) < 1.5, "3D terrain, summit at \(distance) m")
            // Between the samples the ground is as high as the terrain, to a fraction of a metre.
            let ground = grid.sceneHeight(x: 0.011, z: 0.017, frame: frame)!
            let place = frame.coordinate(x: 0.011, z: 0.017)
            #expect(abs(ground * 1000 - height(place.latitude, place.longitude)!) < 0.5)
        }
        let grid = FocusedGrid.sample(center: center, size: 30_000, samples: 801, innerCell: 2.5) { _, _ in 0 }
        #expect(grid.offsets[400] == 0 && abs(grid.offsets[401] - 2.5) < 0.01)
        #expect(abs(grid.offsets[800] - 15_000) < 1e-6 && abs(grid.offsets[0] + 15_000) < 1e-6)
        #expect(grid.sceneHeight(x: 15.1, z: 0, frame: frame) == nil)
        let mesh = TerrainMesh(grid: grid, frame: frame)
        #expect(mesh.uvs[0] == SIMD2(0, 0) && mesh.uvs[400 * 801 + 400] == SIMD2(0.5, 0.5))
    }

    @Test func meshLayoutAndUpwardFaces() {
        // 3×3 grid, 1 km cells, a bump in the middle.
        let grid = HeightGrid(width: 3, height: 3, cellSize: 1000, center: center,
                              heights: [0, 0, 0, 0, 1000, 0, 0, 0, .nan])
        let mesh = TerrainMesh(grid: grid, frame: MapFrame(center: center, exaggeration: 1))
        #expect(mesh.positions.count == 9 && mesh.indices.count == 24)
        #expect(near(mesh.positions[0], SIMD3(-1, 0, -1)))  // north-west corner
        #expect(near(mesh.positions[4], SIMD3(0, 1, 0)))
        #expect(mesh.positions[8].y == 0)  // no data: flat
        #expect(mesh.uvs[8] == SIMD2(1, 1))
        #expect(near(mesh.normals[4], SIMD3(0, 1, 0)))  // top of the bump
        #expect(mesh.normals[3].x < 0)  // west of the bump: the slope faces west
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.positions[Int(mesh.indices[t])], b = mesh.positions[Int(mesh.indices[t + 1])],
                c = mesh.positions[Int(mesh.indices[t + 2])]
            let e1 = b - a, e2 = c - a
            let ny = e1.z * e2.x - e1.x * e2.z
            #expect(ny > 0)
        }
    }

    @Test func cameraLooksAndProjects() {
        let top = MapCamera(target: .zero, distance: 10, heading: 0, pitch: 90)
        #expect(abs(top.eye.y - 10) < 1e-4)
        // Straight down, north up: a point to the north is above the centre, east is to the right.
        let north = top.project(SIMD3(0, 0, -1), width: 400, height: 800)!
        let east = top.project(SIMD3(1, 0, 0), width: 400, height: 800)!
        #expect(north.y < 400 && abs(north.x - 200) < 1e-3)
        #expect(east.x > 200 && abs(east.y - 400) < 1e-3)
        // Heading 90: looking east; east is now at the top.
        let turned = MapCamera(target: .zero, distance: 10, heading: 90, pitch: 90)
        #expect(turned.project(SIMD3(1, 0, 0), width: 400, height: 800)!.y < 400)
        // Ground point under the centre is the target.
        let tilted = MapCamera(target: SIMD3(3, 0.5, -2), distance: 20, heading: 30, pitch: 40)
        let g = tilted.groundPoint(x: 200, y: 400, width: 400, height: 800, groundHeight: 0.5)!
        #expect(simd_distance(g, tilted.target) < 1e-3)
    }

    @Test func panMovesTheMapWithTheFinger() {
        let cam = MapCamera(target: .zero, distance: 10, heading: 0, pitch: 90)
        // Dragging the finger down shows what is north: the target moves north (−z).
        let moved = cam.panned(dx: 0, dy: 100, width: 400, height: 800)
        #expect(moved.target.z < 0 && abs(moved.target.x) < 1e-4)
        #expect(cam.clamped().pitch == 90 && MapCamera(target: .zero, distance: 500, heading: -30).clamped().heading == 330)
        // Far out, the view is steeper; close in, any tilt.
        #expect(MapCamera(target: .zero, distance: 300, pitch: 30).clamped().pitch == 80)
        #expect(MapCamera(target: .zero, distance: 10, pitch: 30).clamped().pitch == 30)
        // Broken values are repaired.
        let broken = MapCamera(target: SIMD3(.nan, 0, 1), distance: .infinity, heading: .nan, pitch: .nan).clamped()
        #expect(broken.target == .zero && broken.distance == 16)
        #expect(broken.heading == 0 && broken.pitch >= 25 && broken.project(SIMD3(0, 0, -1), width: 100, height: 100) != nil)
    }

    @Test func visibilityGridRayMatchesSceneRay() {
        let frame = MapFrame(center: center, exaggeration: 1.6)
        let grid = HeightGrid.sample(center: GeoCoordinate(latitude: 46.1, longitude: 7.8),
                                     size: 80_000, samples: 65) { lat, lon in
            Float(1200 + 1000 * sin(lat * 30) * cos(lon * 40))
        }
        for x in stride(from: Float(-40), through: 40, by: 10) {
            let eye = SIMD3<Float>(x, 3, 35), point = SIMD3<Float>(-x, 1.5, -30)
            let target = point + SIMD3<Float>(0, 0.03, 0)
            var expected = true
            for i in 1..<96 {
                let p = eye + (target - eye) * (Float(i) / 96)
                if let h = grid.sceneHeight(x: p.x, z: p.z, frame: frame), h > p.y {
                    expected = false
                    break
                }
            }
            #expect(grid.isVisible(point, from: eye, frame: frame) == expected)
        }
    }

    @Test func ridgesHidePeaksBehindThem() {
        // A west-east ridge (2 km high) across the middle of a 5×5 km grid.
        var heights = [Float](repeating: 0, count: 25)
        for c in 0..<5 { heights[2 * 5 + c] = 2000 }
        let grid = HeightGrid(width: 5, height: 5, cellSize: 1000, center: center, heights: heights)
        let frame = MapFrame(center: center, exaggeration: 1)
        let eye = SIMD3<Float>(0, 0.5, 2)  // south, low
        #expect(!grid.isVisible(SIMD3(0, 0.2, -2), from: eye, frame: frame))
        #expect(grid.isVisible(SIMD3(0, 2, 0), from: eye, frame: frame))  // the ridge itself
        #expect(grid.isVisible(SIMD3(0, 0.2, -2), from: SIMD3(0, 8, 2), frame: frame))  // from high above
    }
}

private func simd_distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { ((a - b) * (a - b)).sum().squareRoot() }

private func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool { simd_distance(a, b) < 1e-3 }

struct MapLayerTests {
    @Test func farLayersLineUpWithPeaks() {
        // A layer 300 km north of the frame centre: its vertices land where frame.point puts the same places.
        let frame = MapFrame(center: GeoCoordinate(latitude: 46, longitude: 7), exaggeration: 1)
        let north = GeoCoordinate(latitude: 46 + 300_000 / 111_320.0, longitude: 7)
        let grid = HeightGrid.sample(center: north, size: 100_000, samples: 11) { _, _ in 500 }
        let mesh = TerrainMesh(grid: grid, frame: frame)
        let corner = grid.coordinate(row: 0, col: 10)
        let expected = frame.point(corner, height: 500)
        #expect(simd_distance(mesh.positions[10], expected) < 1e-3)
        let inside = frame.point(grid.coordinate(row: 3.5, col: 6.25), height: 0)
        #expect(abs((grid.sceneHeight(x: inside.x, z: inside.z, frame: frame) ?? 0) - 0.5) < 1e-4)
    }

    @Test func holeForTheDetailedLayer() {
        let frame = MapFrame(center: GeoCoordinate(latitude: 46, longitude: 7), exaggeration: 1)
        let grid = HeightGrid(width: 5, height: 5, cellSize: 1000, center: frame.center, heights: [Float](repeating: 0, count: 25))
        let mesh = TerrainMesh(grid: grid, frame: frame)
        #expect(mesh.indices.count == 16 * 6)
        // The middle 2×2 km: the 4 cells inside go.
        let holed = mesh.indices(width: 5, height: 5, excluding: (-1.01, -1.01, 1.01, 1.01))
        #expect(holed.count == 12 * 6)
    }
}
