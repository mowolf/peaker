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
}
