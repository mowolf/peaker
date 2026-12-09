import Foundation

/// A track's shape for drawing it on the map: the segments reduced to the points that matter at map scale
/// (Douglas–Peucker), so hundreds of tours stay cheap to draw every frame.
public struct TrackLine: Sendable, Equatable {
    public var segments: [[GeoCoordinate]]
    public var bounds: GeoBox

    public init(segments: [[GeoCoordinate]], bounds: GeoBox) {
        self.segments = segments; self.bounds = bounds
    }

    /// - Parameters:
    ///   - tolerance: metres a dropped point may lie off the line.
    ///   - maxPoints: at most this many points in all; the tolerance doubles until the line fits.
    public init?(_ track: Track, tolerance: Double = 10, maxPoints: Int = 600) {
        let track = track.withoutJumps()
        guard let bounds = track.bounds else { return nil }
        let raw = track.segments.map { $0.map(\.coordinate) }
        var t = tolerance
        var segments = raw.map { Self.simplify($0, tolerance: t) }
        while segments.reduce(0, { $0 + $1.count }) > maxPoints, t < 100_000 {
            t *= 2
            segments = raw.map { Self.simplify($0, tolerance: t) }
        }
        self.init(segments: segments.filter { $0.count >= 2 }, bounds: bounds)
        guard !self.segments.isEmpty else { return nil }
    }

    public var pointCount: Int { segments.reduce(0) { $0 + $1.count } }

    /// Douglas–Peucker on a local flat projection (metres; fine for one tour). Keeps the first and last point.
    public static func simplify(_ points: [GeoCoordinate], tolerance: Double) -> [GeoCoordinate] {
        guard points.count > 2 else { return points }
        let lat0 = points[0].latitude * .pi / 180
        let mx = 111_320 * cos(lat0), my = 111_320.0
        let xy = points.map { SIMD2(($0.longitude - points[0].longitude) * mx, ($0.latitude - points[0].latitude) * my) }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        let tol2 = tolerance * tolerance
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let p = xy[a], d = xy[b] - xy[a]
            let len2 = (d * d).sum()
            var worst = -1.0, index = a
            for i in (a + 1)..<b {
                let v = xy[i] - p
                let dist2: Double
                if len2 == 0 {
                    dist2 = (v * v).sum()
                } else {
                    let t = max(0, min(1, (v * d).sum() / len2))
                    let off = v - d * t
                    dist2 = (off * off).sum()
                }
                if dist2 > worst { worst = dist2; index = i }
            }
            if worst > tol2 {
                keep[index] = true
                stack.append((a, index))
                stack.append((index, b))
            }
        }
        return zip(points, keep).compactMap { $1 ? $0 : nil }
    }
}
