import Foundation

/// Cast shadows for the peak finder's terrain: which ground the sun reaches, and which lies in the shadow of a
/// mountain between it and the sun (the light on the slopes themselves comes from their normals).
///
/// For each point a ray is marched towards the sun over the terrain, in growing steps out to `reach`: the point is
/// in shadow when the terrain somewhere along it rises above the sun's altitude, as seen from the point (with the
/// Earth's curvature). The edge is soft over about the sun's diameter.
public enum TerrainShadow {
    /// How far (metres) a mountain can cast a shadow: far enough for a sun a few degrees up.
    public static let reach = 60_000.0

    /// The shadow of `area` (one of `layers`) as RGBA bytes, `samples`×`samples` covering its square: R, G and B
    /// 255 in full sun, 0 in shadow; alpha 255.
    /// - Parameters:
    ///   - layers: height grids around the same centre, finest first; heights are read from the finest one that
    ///     covers a point.
    ///   - azimuth, altitude: the sun's position (degrees; azimuth clockwise from north).
    public static func mask(area: HeightGrid, samples: Int, layers: [HeightGrid], azimuth: Double,
                            altitude: Double) -> [UInt8] {
        guard samples > 1 else { return [] }
        let lookup = Lookup(layers)
        let size = area.cellSize * Double(area.width - 1)
        let cell = size / Double(samples - 1)
        let east = sin(azimuth * .pi / 180), north = cos(azimuth * .pi / 180)
        let sunTan = tan(altitude * .pi / 180)
        let softness = 0.6  // degrees: a little more than the sun's diameter
        return Parallel.rows(samples, width: samples * 4, initial: UInt8(255)) { rows, out in
            for row in rows {
                let y = size / 2 - Double(row) * cell
                for col in 0..<samples {
                    let x = Double(col) * cell - size / 2
                    var lit: Double = 1
                    if altitude <= -1 {
                        lit = 0
                    } else if let h0 = lookup.height(x: x, y: y) {
                        lit = light(from: (x, y, h0), east: east, north: north, sunTan: sunTan,
                                    altitude: altitude, softness: softness, lookup: lookup)
                    }
                    let v = UInt8(max(0, min(255, (lit * 255).rounded())))
                    let i = (row * samples + col) * 4
                    out[i] = v; out[i + 1] = v; out[i + 2] = v
                }
            }
        }
    }

    private static func light(from p: (x: Double, y: Double, h: Double), east: Double, north: Double,
                              sunTan: Double, altitude: Double, softness: Double, lookup: Lookup) -> Double {
        // Highest terrain angle (as a tangent) towards the sun.
        var best = -Double.infinity
        var d = max(30, lookup.cellSize(x: p.x, y: p.y) * 1.5)
        let shadowed = tan((altitude + softness) * .pi / 180)
        while d < reach {
            let x = p.x + east * d, y = p.y + north * d
            guard let h = lookup.height(x: x, y: y) else { break }
            let rise = h - Geo.curvatureDrop(distance: d) - p.h - 2
            best = max(best, rise / d)
            if best >= shadowed { return 0 }
            // Above the highest ground nothing can block the sun any more.
            if p.h + d * sunTan - lookup.maxHeight > 0 { break }
            // Half a cell at a time close by (a narrow ridge must not slip between two steps), then 5 % of the
            // distance: a ridge far away is wide compared with the step.
            d += max(0.5 * lookup.cellSize(x: x, y: y), 0.05 * d)
        }
        guard best > -Double.infinity else { return 1 }
        let blocked = atan(best) * 180 / .pi
        return min(1, max(0, (altitude - blocked) / (2 * softness) + 0.5))
    }

    /// Bilinear heights (metres) at local east/north positions (metres from the shared centre).
    struct Lookup: Sendable {
        let grids: [HeightGrid]
        let maxHeight: Double

        init(_ grids: [HeightGrid]) {
            self.grids = grids
            maxHeight = Double(grids.map { $0.heights.lazy.filter { !$0.isNaN }.max() ?? 0 }.max() ?? 0)
        }

        @inline(__always)
        func height(x: Double, y: Double) -> Double? {
            for grid in grids {
                let half = grid.cellSize * Double(grid.width - 1) / 2
                let col = (x + half) / grid.cellSize, row = (half - y) / grid.cellSize
                guard col >= 0, row >= 0, col <= Double(grid.width - 1), row <= Double(grid.height - 1) else { continue }
                let c = min(Int(col), grid.width - 2), r = min(Int(row), grid.height - 2)
                let fc = col - Double(c), fr = row - Double(r)
                let v = Double(grid[r, c]) * (1 - fr) * (1 - fc) + Double(grid[r, c + 1]) * (1 - fr) * fc
                    + Double(grid[r + 1, c]) * fr * (1 - fc) + Double(grid[r + 1, c + 1]) * fr * fc
                return v.isNaN ? 0 : v
            }
            return nil
        }

        /// Sample spacing of the finest grid at a position.
        func cellSize(x: Double, y: Double) -> Double {
            for grid in grids {
                let half = grid.cellSize * Double(grid.width - 1) / 2
                if abs(x) <= half && abs(y) <= half { return grid.cellSize }
            }
            return grids.last?.cellSize ?? 100
        }
    }
}
