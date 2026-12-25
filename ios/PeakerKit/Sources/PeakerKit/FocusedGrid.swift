import Foundation

/// Heights on a square grid whose rows and columns lie closest together at the centre and spread out from there, so
/// the terrain around a viewer is drawn about equally fine in every distance as they see it. An even grid as large
/// steps over the tip of a summit close by, which then stands many degrees too low in the view.
public struct FocusedGrid: Sendable {
    public let center: GeoCoordinate
    /// Side of the square (metres).
    public let size: Double
    /// Metres from the centre of each column (west to east), and of each row from north to south.
    public let offsets: [Double]
    /// Row-major, row 0 in the north. NaN where there is no data.
    public let heights: [Float]

    public var samples: Int { offsets.count }

    /// Sample `heightAt` (called from several threads at once: it must only read shared state).
    /// - Parameters:
    ///   - samples: per side, odd: one lies on the centre.
    ///   - innerCell: metres between the samples at the centre (less than an even grid's).
    public static func sample(center: GeoCoordinate, size: Double, samples: Int, innerCell: Double,
                              heightAt: (Double, Double) -> Float?) -> FocusedGrid {
        precondition(samples >= 3 && samples % 2 == 1)
        let offsets = Self.offsets(size: size, samples: samples, innerCell: innerCell)
        let lats = offsets.map { center.latitude - $0 / MapFrame.metresPerDegreeLat }
        let perDegree = MapFrame.metresPerDegreeLat * cos(center.latitude * .pi / 180)
        let lons = offsets.map { center.longitude + $0 / perDegree }
        let heights = Parallel.rows(samples, width: samples, initial: Float.nan) { rows, out in
            for row in rows {
                for col in 0..<samples { out[row * samples + col] = heightAt(lats[row], lons[col]) ?? .nan }
            }
        }
        return FocusedGrid(center: center, size: size, offsets: offsets, heights: heights)
    }

    /// −size/2 … size/2, each step longer than the one before by the same factor.
    static func offsets(size: Double, samples: Int, innerCell: Double) -> [Double] {
        let steps = samples / 2, half = size / 2
        func reach(_ growth: Double) -> Double { innerCell * (pow(1 + growth, Double(steps)) - 1) / growth }
        var low = 1e-9, high = 1.0
        for _ in 0..<60 {
            let middle = (low + high) / 2
            if reach(middle) < half { low = middle } else { high = middle }
        }
        let growth = high
        var outward = (1...steps).map { innerCell * (pow(1 + growth, Double($0)) - 1) / growth }
        outward[steps - 1] = half  // exactly on the edge
        return outward.reversed().map { -$0 } + [0] + outward
    }

    public func coordinate(row: Int, col: Int) -> GeoCoordinate {
        GeoCoordinate(latitude: center.latitude - offsets[row] / MapFrame.metresPerDegreeLat,
                      longitude: center.longitude
                          + offsets[col] / (MapFrame.metresPerDegreeLat * cos(center.latitude * .pi / 180)))
    }

    /// Scene height (km, exaggerated) at a scene position (x, z) of a frame around the same centre, interpolated;
    /// nil outside the grid.
    public func sceneHeight(x: Float, z: Float, frame: MapFrame) -> Float? {
        let place = frame.coordinate(x: x, z: z)
        let metresPerLon = MapFrame.metresPerDegreeLat * cos(center.latitude * .pi / 180)
        guard let (c, fc) = cell((place.longitude - center.longitude) * metresPerLon),
              let (r, fr) = cell((center.latitude - place.latitude) * MapFrame.metresPerDegreeLat) else { return nil }
        let i = r * samples + c
        let north = heights[i] * (1 - fc) + heights[i + 1] * fc
        let south = heights[i + samples] * (1 - fc) + heights[i + samples + 1] * fc
        let v = north * (1 - fr) + south * fr
        return (v.isNaN ? 0 : v) / 1000 * frame.exaggeration - frame.drop(x: x, z: z)
    }

    /// The cell an offset lies in and how far across it (0…1).
    private func cell(_ offset: Double) -> (Int, Float)? {
        guard offset >= offsets[0], offset <= offsets[samples - 1] else { return nil }
        var low = 0, high = samples - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if offsets[middle] <= offset { low = middle } else { high = middle }
        }
        return (low, Float((offset - offsets[low]) / (offsets[high] - offsets[low])))
    }
}
