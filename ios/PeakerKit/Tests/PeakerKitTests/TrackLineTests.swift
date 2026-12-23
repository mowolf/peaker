import Foundation
import Testing
@testable import PeakerKit

struct TrackLineTests {
    @Test func straightLineKeepsEnds() {
        let points = (0...100).map { GeoCoordinate(latitude: 47, longitude: 11 + Double($0) * 0.0001) }
        let simplified = TrackLine.simplify(points, tolerance: 5)
        #expect(simplified == [points.first!, points.last!])
    }

    @Test func cornerIsKept() {
        let east = (0...50).map { GeoCoordinate(latitude: 47, longitude: 11 + Double($0) * 0.0001) }
        let north = (1...50).map { GeoCoordinate(latitude: 47 + Double($0) * 0.0001, longitude: 11.005) }
        let simplified = TrackLine.simplify(east + north, tolerance: 5)
        #expect(simplified.count == 3)
        #expect(simplified[1] == east.last!)
    }

    @Test func fitsMaxPoints() {
        // A zigzag with 2,000 points, 50 m wide: needs a large tolerance to fit 100 points.
        let points = (0..<2000).map { i in
            Track.Point(coordinate: GeoCoordinate(latitude: 47 + Double(i) * 0.00005,
                                                  longitude: 11 + (i % 2 == 0 ? 0 : 0.0007)))
        }
        let line = TrackLine(Track(segments: [points]), maxPoints: 100)
        #expect(line != nil)
        #expect(line!.pointCount <= 100)
        #expect(line!.segments[0].first == points.first!.coordinate)
        #expect(line!.segments[0].last == points.last!.coordinate)
    }

    @Test func emptyTrack() {
        #expect(TrackLine(Track(segments: [])) == nil)
    }

    @Test func ribbonFacesTheEyeAndWidensWithDistance() {
        // A line across the view, 5 km north of the eye, over flat ground at 100 m.
        var ribbon = TrackRibbon()
        let eye = SIMD3<Float>(0, 0.1, 0)
        ribbon.add([SIMD3(-1, 0, -5), SIMD3(1, 0, -5)], eye: eye, dashed: false) { _, _ in 0.1 }
        #expect(ribbon.positions.count >= 4 && ribbon.positions.count % 2 == 0)
        #expect(ribbon.indices.count == (ribbon.positions.count / 2 - 1) * 12)
        let a = ribbon.positions[0], b = ribbon.positions[1]
        let width = ((a - b) * (a - b)).sum().squareRoot()
        #expect(abs(width - 2 * TrackRibbon.halfWidth * 5.0) < 0.002)  // ~22 m wide at 5 km
        #expect(abs(a.x - b.x) < 1e-4)  // turned across the line, towards the eye: not along x
        #expect(min(a.y, b.y) > 0.1)  // above the ground
        #expect(ribbon.uvs.allSatisfy { $0.x > 0.05 && $0.x < 0.08 })  // little haze at 5 km
        // Where there is no ground the line breaks; dashed routes come in pieces.
        var broken = TrackRibbon()
        broken.add([SIMD3(-1, 0, -5), SIMD3(1, 0, -5)], eye: eye, dashed: false) { x, _ in abs(x) < 0.2 ? nil : 0.1 }
        var dashed = TrackRibbon()
        dashed.add([SIMD3(-1, 0, -5), SIMD3(1, 0, -5)], eye: eye, dashed: true) { _, _ in 0.1 }
        let strips = { (r: TrackRibbon) in r.positions.count / 2 - r.indices.count / 12 }
        #expect(strips(ribbon) == 1 && strips(broken) == 2)
        #expect(strips(dashed) > 5)  // 2 km at 5 km: ~0.4 rad, dashes of 0.021 rad
    }
}
