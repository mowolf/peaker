import Foundation
import Testing
@testable import PeakerKit

/// The map's per-pixel passes run in bands of rows on several threads: results must match one pass over all rows.
struct ParallelTests {
    @Test func everyIndexOnce() {
        for count in [0, 1, 15, 16, 17, 1000, 4097] {
            let seen = Parallel.rows(count, width: 1, initial: 0) { range, out in
                for i in range { out[i] += 1 }
            }
            #expect(seen == [Int](repeating: 1, count: count))
        }
    }

    /// `smoothed` in bands with their own rolling buffers equals the 5×5 kernel applied directly.
    @Test func smoothedMatchesDirectKernel() {
        let w = 53, h = 211
        var heights = (0..<(w * h)).map { i in Float((i * 7919) % 1000) }
        for i in stride(from: 0, to: heights.count, by: 13) { heights[i] = .nan }
        let weights: [Float] = [1, 4, 6, 4, 1]
        var expected = [Float](repeating: .nan, count: w * h)
        for row in 0..<h {
            for col in 0..<w {
                var sv: Float = 0, sw: Float = 0
                for dy in 0..<5 {
                    // Rows first (as `smoothed`): the per-row sums, then the column of sums.
                    let r = min(max(row + dy - 2, 0), h - 1)
                    var rv: Float = 0, rw: Float = 0
                    for dx in 0..<5 {
                        let v = heights[r * w + min(max(col + dx - 2, 0), w - 1)]
                        if !v.isNaN { rv += v * weights[dx]; rw += weights[dx] }
                    }
                    sv += rv * weights[dy]; sw += rw * weights[dy]
                }
                if sw > 0 { expected[row * w + col] = sv / sw }
            }
        }
        let got = MapStyle.smoothed(heights, width: w, height: h)
        #expect(zip(got, expected).allSatisfy { $0 == $1 || ($0.isNaN && $1.isNaN) })
    }

    @Test func tileTableFindsTheTileLikeTileID() {
        let ids = [TileID(lat: 46, lon: 7), TileID(lat: -1, lon: 179), TileID(lat: -1, lon: -180)]
        let table = TileTable(Dictionary(uniqueKeysWithValues: ids.map { ($0, $0) }))
        let points: [(Double, Double)] = [(46.5, 7.5), (46.0, 7.0), (-0.5, 179.9), (-0.5, -179.9), (-0.5, 180.1),
                                          (45.9, 7.5), (10, 10)]
        table.withLookup { lookup in
            for (lat, lon) in points {
                let expected = TileID.containing(latitude: lat, longitude: lon)
                let found = lookup.withTile(latitude: lat, longitude: lon) { $0 }
                #expect(found == (ids.contains(expected) ? expected : nil))
            }
        }
    }
}
