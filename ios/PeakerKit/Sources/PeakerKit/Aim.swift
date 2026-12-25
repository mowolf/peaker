import Foundation

/// What the peak finder's loupe points at.
public enum Aim {
    /// The peak nearest to a direction, at most `limit` degrees away. More important peaks win over lesser ones
    /// almost as near, and `current` (the peak aimed at so far) over others, so it doesn't jump back and forth.
    public static func nearest(_ peaks: [VisiblePeak], to direction: Vec3, within limit: Double,
                               current: String? = nil) -> VisiblePeak? {
        let d = direction.normalized
        let cosLimit = cos(radians(limit))
        var best: (peak: VisiblePeak, score: Double)?
        for p in peaks {
            let c = Vec3.direction(azimuth: p.azimuth, altitude: p.altitude).dot(d)
            guard c >= cosLimit else { continue }
            var score = degrees(acos(min(1, c))) / limit - 0.3 * p.peak.importance
            if p.id == current { score -= 0.15 }
            if best == nil || score < best!.score { best = (p, score) }
        }
        return best?.peak
    }
}

extension HorizonResult {
    /// The terrain in a direction: how far away it is and its height above sea level (metres); nil for the sky.
    public func terrain(azimuth: Double, altitude: Double) -> (distance: Double, height: Double)? {
        guard altitude > -89, altitude < 89 else { return nil }
        let row = rayIndex(azimuth: azimuth) * distances.count
        let t = tan(radians(altitude))
        // The running maximum only rises: the first sample reaching the line of sight is what's seen.
        var lo = 0, hi = distances.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if Double(cumulativeMaxTan[row + mid]) >= t { hi = mid } else { lo = mid + 1 }
        }
        guard lo < distances.count else { return nil }
        var d = distances[lo]
        if lo > 0 {
            // Between the last hidden sample and this one.
            let a = Double(cumulativeMaxTan[row + lo - 1]), b = Double(cumulativeMaxTan[row + lo])
            if a.isFinite, b > a { d = distances[lo - 1] + (d - distances[lo - 1]) * (t - a) / (b - a) }
        }
        return (d, observerHeight + t * d + Geo.curvatureDrop(distance: d, refraction: settings.refraction))
    }
}
