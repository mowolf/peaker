import Foundation
import Testing
@testable import PeakerKit

struct SlantedLabelsTests {
    private func at(_ id: String, _ x: Double, _ y: Double = 400, width: Double = 150, priority: Double = 1)
        -> LabelLayout.Candidate {
        .init(id: id, x: x, y: y, width: width, priority: priority)
    }

    @Test func moreFitThanLyingFlat() {
        // A dozen peaks 30 points apart, with names far longer than that.
        let peaks = (0..<12).map { at("\($0)", 20 + Double($0) * 30, priority: 1 - Double($0) / 100) }
        let slanted = SlantedLabels.place(peaks, baseline: 300, minY: 100, maxX: 390)
        let flat = LabelLayout.place(peaks, rowHeight: 26, rows: 5, gap: 18, minY: 100, maxX: 390)
        #expect(slanted.count >= 11)  // the last one would be cut in half by the edge
        #expect(flat.count < 8)
        // All start on one line, straight above their summits.
        #expect(slanted.allSatisfy { $0.y == 300 && $0.x == $0.summitX })
    }

    @Test func crowdedPeaksKeepTheMostImportant() {
        let placed = SlantedLabels.place([at("small", 100, priority: 0.2), at("big", 115, priority: 0.9)], baseline: 300)
        #expect(placed.map(\.id) == ["big"])
        // One shown in the last frame stays, unless the other matters much more.
        let close = [at("a", 100, priority: 0.5), at("b", 115, priority: 0.6)]
        #expect(SlantedLabels.place(close, baseline: 300).map(\.id) == ["b"])
        #expect(SlantedLabels.place(close, baseline: 300, previous: ["a"]).map(\.id) == ["a"])
    }

    @Test func highSummitsRaiseOnlyTheirOwnLabel() {
        let placed = SlantedLabels.place([at("high", 200, 250), at("low", 300)], baseline: 300, minY: 100)
        let y = Dictionary(uniqueKeysWithValues: placed.map { ($0.id, $0.y) })
        #expect(y["low"] == 300)
        #expect(y["high"]! < 250)
        // Its name would run over the high summit's leader line or the label itself: left out.
        #expect(SlantedLabels.place([at("high", 200, 250, priority: 2), at("left", 140)], baseline: 300).count == 1)
        // Too high for a label under the top edge.
        #expect(SlantedLabels.place([at("top", 200, 110)], baseline: 300, minY: 100).isEmpty)
    }

    /// Names cut by the right edge: only half visible at least, and never in the way of a complete one.
    @Test func rightEdge() {
        let cut = at("cut", 340, width: 100, priority: 0.9), full = at("full", 330, width: 60, priority: 0.1)
        #expect(SlantedLabels.place([cut], baseline: 300, maxX: 385).count == 1)
        #expect(SlantedLabels.place([cut, full], baseline: 300, maxX: 385).map(\.id) == ["full"])
        #expect(SlantedLabels.place([at("edge", 370, width: 100)], baseline: 300, maxX: 385).isEmpty)
    }

    @Test func labelsKnowWhereTheyAre() {
        let label = SlantedLabels.place([at("a", 100, width: 100)], baseline: 300)[0]
        #expect(label.contains(x: 100, y: 300))
        #expect(label.contains(x: 160, y: 240))   // 85 points up the slant
        #expect(!label.contains(x: 160, y: 300))  // straight right of its start
        #expect(!label.contains(x: 180, y: 220))  // past its end
        #expect(label.boxes.contains { $0.overlaps(.init(x: 155, y: 235, width: 10, height: 10)) })
        #expect(!label.boxes.contains { $0.overlaps(.init(x: 155, y: 290, width: 10, height: 10)) })
    }
}

struct AimTests {
    private func peak(_ id: String, _ az: Double, importance: Double = 0.5) -> VisiblePeak {
        VisiblePeak(peak: PeakInfo(id: id, name: id, coordinate: observer, elevation: 3000, importance: importance),
                    azimuth: az, altitude: 2, distance: 10_000)
    }

    @Test func nearestPeak() {
        let peaks = [peak("a", 100), peak("b", 101), peak("far", 110)]
        func aim(_ az: Double, _ current: String? = nil, _ all: [VisiblePeak]? = nil) -> String? {
            Aim.nearest(all ?? peaks, to: .direction(azimuth: az, altitude: 2), within: 1.5, current: current)?.id
        }
        #expect(aim(100.2) == "a")
        #expect(aim(100.9) == "b")
        #expect(aim(105) == nil)
        // Halfway, the peak aimed at stays; a famous one wins over a bump next to it.
        #expect(aim(100.55, "a") == "a" && aim(100.45, "b") == "b")
        #expect(aim(100.6, nil, [peak("bump", 100.8, importance: 0), peak("big", 100, importance: 1)]) == "big")
    }

    @Test func terrainInADirection() throws {
        var settings = HorizonSettings()
        settings.maxDistance = 60_000
        settings.azimuthStep = 0.5
        let horizon = HorizonEngine.compute(observer: observer, observerHeight: 502, terrain: coneTerrain(),
                                            settings: settings)
        // The cone's near slope at 2000 m: 2 km in front of its summit, 20 km away.
        let distance = Geo.distance(observer, GeoCoordinate(latitude: 45.48, longitude: 7.5)) - 2000
        let altitude = Geo.elevationAngle(observerHeight: 502, targetHeight: 2000, distance: distance)
        let hit = try #require(horizon.terrain(azimuth: 0, altitude: altitude))
        #expect(abs(hit.distance - distance) < 250)
        #expect(abs(hit.height - 2000) < 60)
        #expect(horizon.terrain(azimuth: 0, altitude: 20) == nil)
        // The plain two metres below, at one's feet.
        let ground = try #require(horizon.terrain(azimuth: 180, altitude: -1))
        #expect(abs(ground.distance - 115) < 15 && abs(ground.height - 500) < 1)
    }
}

struct ReliefPanoramaTests {
    @Test func rowsAndAltitudes() {
        #expect(close(ReliefPanorama.position(altitude: 0), 0.5))
        #expect(close(ReliefPanorama.position(altitude: 90), 0) && close(ReliefPanorama.position(altitude: -90), 1))
        for a in [-80.0, -12, -0.3, 0, 4, 33, 88] {
            #expect(close(ReliefPanorama.altitude(position: ReliefPanorama.position(altitude: a)), a, 1e-9))
        }
    }

    @Test func coneIsLitFromTheLeftUnderAClearSky() {
        var settings = HorizonSettings()
        settings.maxDistance = 60_000
        let terrain = coneTerrain()
        let horizon = HorizonEngine.compute(observer: observer, observerHeight: 502, terrain: terrain, settings: settings)
        let relief = ReliefPanorama.compute(horizon: horizon, terrain: terrain, width: 1800, height: 512)
        // Halfway up the cone, left and right of its middle; the light comes from the left.
        let left = relief.sample(azimuth: -3, altitude: 2), right = relief.sample(azimuth: 3, altitude: 2)
        #expect(left.x > right.x + 0.15)
        #expect(left.z > 0.99 && right.z > 0.99)
        // Sky above it, ground everywhere below the skyline down to the feet.
        #expect(relief.sample(azimuth: 0, altitude: 12).z == 0)
        for az in stride(from: 0.0, to: 360, by: 17) {
            #expect(relief.sample(azimuth: az, altitude: horizon.skylineAltitude(azimuth: az) + 0.5).z == 0)
            #expect(relief.sample(azimuth: az, altitude: horizon.skylineAltitude(azimuth: az) - 0.5).z == 1)
            #expect(relief.sample(azimuth: az, altitude: -60).z == 1)
        }
        // The picture of a pose agrees: sky at the top, ground at the bottom.
        let pose = CameraPose(yaw: 0, pitch: 0, focalLength: 100, centerX: 50, centerY: 50)
        let picture = relief.render(pose: pose, width: 100, height: 100)
        #expect(picture[(5 * 100 + 50) * 4 + 3] == 0 && picture[(95 * 100 + 50) * 4 + 3] == 255)
    }
}

struct SkylineMatcherTests {
    private static let horizon: HorizonResult = {
        var settings = HorizonSettings()
        settings.maxDistance = 60_000
        // Three cones of different height and spacing: only one direction fits.
        let terrain = coneTerrain(extra: [(GeoCoordinate(latitude: 45.45, longitude: 7.62), 2400),
                                          (GeoCoordinate(latitude: 45.5, longitude: 7.4), 2700)])
        return HorizonEngine.compute(observer: observer, observerHeight: 502, terrain: terrain, settings: settings)
    }()

    /// A photo from `pose`: a sky brighter towards the horizon with faint clouds, dark ground, noise, and a tree.
    private func photo(_ pose: CameraPose, _ horizon: HorizonResult = horizon, contrast: Double = 60) -> GrayImage {
        var seed: UInt64 = 7
        func noise() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 40) / Double(1 << 24) - 0.5
        }
        var pixels: [UInt8] = []
        for y in 0..<480 {
            for x in 0..<270 {
                let d = pose.direction(x: Double(x) + 0.5, y: Double(y) + 0.5).azimuthAltitude
                var v = 150 + Double(y) / 10 + 10 * sin(Double(x) / 20) * sin(Double(y) / 15)
                if d.altitude < horizon.skylineAltitude(azimuth: d.azimuth) { v -= contrast }
                if (200..<215).contains(x), y > 160 { v = 40 }
                pixels.append(UInt8(max(0, min(255, v + 12 * noise()))))
            }
        }
        return GrayImage(width: 270, height: 480, pixels: pixels)
    }

    private func pose(yaw: Double, pitch: Double = 3, roll: Double = 0) -> CameraPose {
        CameraPose(yaw: yaw, pitch: pitch, roll: roll,
                   focalLength: CameraPose.focalLength(fieldOfView: 65, pixelsAcross: 480), centerX: 135, centerY: 240)
    }

    @Test(arguments: [(7.0, -0.8, 0.0), (-12, 0.6, 5), (0, 0, -8)])
    func findsTheTrueDirection(yaw: Double, pitch: Double, roll: Double) throws {
        let truth = pose(yaw: 0, roll: roll)
        let sensed = truth.rotatedYaw(by: -yaw).pitched(by: -pitch)
        let match = try #require(SkylineMatcher.match(photo(truth), pose: sensed, horizon: Self.horizon))
        #expect(abs(match.yaw - yaw) < 0.3 && abs(match.pitch - pitch) < 0.25)
    }

    /// Through the telephoto lens (8×), after the compass was corrected at 1×: only a little is off.
    @Test func finerZoomedIn() throws {
        func zoomed(_ yaw: Double) -> CameraPose {
            CameraPose(yaw: yaw, pitch: 6.5, focalLength: CameraPose.focalLength(fieldOfView: 9.1, pixelsAcross: 480),
                       centerX: 135, centerY: 240)
        }
        let sensed = zoomed(-0.5).pitched(by: 0.12)
        let match = try #require(SkylineMatcher.match(photo(zoomed(0)), pose: sensed, horizon: Self.horizon))
        #expect(abs(match.yaw - 0.5) < 0.08 && abs(match.pitch + 0.12) < 0.05)
    }

    @Test func staysOutOfItWhenThePictureDoesNotTell() {
        // Fog: no skyline in the picture.
        #expect(SkylineMatcher.match(photo(pose(yaw: 0), contrast: 0), pose: pose(yaw: 0), horizon: Self.horizon) == nil)
        // The flat plain to the south looks the same in every direction.
        #expect(SkylineMatcher.match(photo(pose(yaw: 180)), pose: pose(yaw: 183), horizon: Self.horizon) == nil)
        // The mountains are in the picture, but the phone points somewhere else entirely.
        #expect(SkylineMatcher.match(photo(pose(yaw: 0)), pose: pose(yaw: 150), horizon: Self.horizon) == nil)
    }

    @Test func lumaIsScaledAndTurnedUpright() {
        // 4×2 with a padded row; each 2×2 block becomes a pixel: 10, 20.
        let luma: [UInt8] = [10, 10, 20, 20, 99, 10, 10, 20, 20, 99]
        func turned(_ rotation: Int) -> GrayImage {
            GrayImage(luma: luma, width: 4, height: 2, bytesPerRow: 5, rotation: rotation, maxSide: 2)
        }
        #expect(turned(0).width == 2 && turned(0).pixels == [10, 20])
        #expect(turned(90).width == 1 && turned(90).height == 2 && turned(90).pixels == [10, 20])
        #expect(turned(180).pixels == [20, 10])
        #expect(turned(270).pixels == [20, 10])
    }
}

struct CameraZoomTests {
    @Test func lensSteps() {
        #expect(CameraZoom(telephoto: 4, deviceMaximum: 100).steps == [1, 2, 4, 8])   // iPhone 17 Pro
        #expect(CameraZoom(telephoto: 4, deviceMaximum: 100).maximum == 12)
        #expect(CameraZoom(telephoto: 2, deviceMaximum: 16).steps == [1, 2, 4])
        #expect(CameraZoom(telephoto: nil, deviceMaximum: 100).steps == [1, 2])
        #expect(CameraZoom(telephoto: nil, deviceMaximum: 100).maximum == 6)
        #expect(CameraZoom(telephoto: nil, deviceMaximum: 1).steps == [1])
        let zoom = CameraZoom(telephoto: 4, deviceMaximum: 100)
        #expect(zoom.step(at: 1) == 1 && zoom.step(at: 3.9) == 2 && zoom.step(at: 7.999) == 8 && zoom.step(at: 11) == 8)
    }

    /// iPhone 17 Pro with all lenses: the device's own factor 1 is the ultra-wide.
    @Test func ultraWideSteps() {
        let zoom = CameraZoom(base: 69, ultraWide: 108, wideFactor: 2, telephoto: 8, deviceMaximum: 200)
        #expect(zoom.steps == [0.5, 1, 2, 4, 8] && zoom.minimum == 0.5 && zoom.maximum == 12)
        #expect(zoom.deviceFactor(0.5) == 1 && zoom.deviceFactor(0.1) == 1 && zoom.deviceFactor(1) == 2)
        #expect(zoom.deviceFactor(8) == 16 && zoom.deviceFactor(99) == 24)
        #expect(zoom.step(at: 0.5) == 0.5 && zoom.step(at: 0.9) == 0.5 && zoom.step(at: 1) == 1)
        #expect(close(zoom.fieldOfView(factor: 0.5), 108, 1e-9) && close(zoom.fieldOfView(factor: 1), 69, 1e-9))
        for factor in [0.5, 0.7, 1, 3, 12] {
            #expect(close(zoom.factor(fieldOfView: zoom.fieldOfView(factor: factor)), factor, 1e-9))
        }
        // Two lenses (iPhone 17): no telephoto.
        #expect(CameraZoom(ultraWide: 106, wideFactor: 2, telephoto: nil, deviceMaximum: 100).steps == [0.5, 1, 2])
    }

    @Test func fieldOfViewAndBack() {
        let zoom = CameraZoom(base: 65, telephoto: 4, deviceMaximum: 100)
        let narrow = zoom.fieldOfView(factor: 8)
        #expect(abs(narrow - 9.1) < 0.1)
        #expect(close(zoom.factor(fieldOfView: narrow), 8, 1e-9))
        #expect(zoom.deviceFactor(8) == 8 && zoom.deviceFactor(0.5) == 1)
    }
}

struct MapCameraSettleTests {
    /// Panned from a valley to a mountain: the target goes onto the ground, the picture stays.
    @Test func onTheGround() {
        let camera = MapCamera(target: SIMD3(0, 0, 0), distance: 30, pitch: 50)
        let settled = camera.settled { _, _ in 5 }
        #expect(abs(settled.target.y - 5) < 0.02)
        #expect((settled.eye - camera.eye).max() < 0.02 && (camera.eye - settled.eye).max() < 0.02)
        #expect(settled.distance < 30)
        // And down into a valley.
        let high = MapCamera(target: SIMD3(0, 4, 0), distance: 10, pitch: 50).settled { _, _ in 0 }
        #expect(abs(high.target.y) < 0.02 && high.distance > 10)
    }

    @Test func outOfTheMountain() {
        let inside = MapCamera(target: SIMD3(0, 0, 0), distance: 2, pitch: 50).settled { _, _ in 6 }
        #expect(inside.eye.y > 6)
        // Nothing known about the ground: unchanged.
        let camera = MapCamera(target: SIMD3(0, 1, 0), distance: 9)
        #expect(camera.settled { _, _ in nil } == camera)
    }
}
