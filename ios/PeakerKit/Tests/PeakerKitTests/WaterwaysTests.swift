import Foundation
import Testing
@testable import PeakerKit

struct WaterwaysTests {
    /// Blob written like the pipeline's `encode_tile` (tests/test_waterways.py).
    private func blob(_ pieces: [(UInt8, [(Int64, Int64)])], tile: TileID) -> Data {
        var out: [UInt8] = []
        func varint(_ v: UInt64) {
            var v = v
            while v >= 0x80 { out.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
            out.append(UInt8(v))
        }
        func zigzag(_ v: Int64) -> UInt64 { v < 0 ? UInt64(-v) * 2 - 1 : UInt64(v) * 2 }
        for (kind, points) in pieces {
            out.append(kind)
            varint(UInt64(points.count))
            var px = Int64(tile.lon) * 100_000, py = Int64(tile.lat) * 100_000
            for (x, y) in points {
                varint(zigzag(x - px)); varint(zigzag(y - py))
                px = x; py = y
            }
        }
        return Data(out)
    }

    @Test func decodesPiecesAndKinds() {
        let tile = TileID(lat: -34, lon: -71)
        let data = blob([(0, [(-7_100_005, -3_399_997), (-6_999_993, -3_300_001)]),
                         (1, [(-7_050_000, -3_350_000), (-7_050_123, -3_350_456)])], tile: tile)
        let all = Waterway.decode(data, tile: tile)
        #expect(all.count == 2)
        #expect(all[0].kind == .river && all[1].kind == .stream)
        #expect(abs(all[0].points[0].x - -71.00005) < 1e-9 && abs(all[0].points[0].y - -33.99997) < 1e-9)
        #expect(abs(all[1].points[1].x - -70.50123) < 1e-9 && abs(all[1].points[1].y - -33.50456) < 1e-9)
        let rivers = Waterway.decode(data, tile: tile, kinds: [.river])
        #expect(rivers.count == 1 && rivers[0].kind == .river)
        // Cut off in the middle: the complete pieces before.
        #expect(Waterway.decode(data.prefix(data.count - 2), tile: tile).count == 1)
    }

    @Test func distanceToTheNearestLine() {
        // 10 pixels per degree; a river along y = 5 and a stream along x = 15.
        let pixel: (Double, Double) -> (x: Double, y: Double) = { lon, lat in (lon * 10, (1 - lat) * 10) }
        let river = Waterway(kind: .river, points: [SIMD2(0, 0.5), SIMD2(1, 0.5)])
        let stream = Waterway(kind: .stream, points: [SIMD2(1.5, 0), SIMD2(1.5, 1)])
        let (d, isStream) = Waterway.distance([river, stream], width: 20, height: 10, limit: 8, pixel: pixel)
        #expect(abs(d[4 * 20 + 3] - 0.5) < 1e-5 && !isStream[4 * 20 + 3])
        #expect(abs(d[2 * 20 + 14] - 0.5) < 1e-5 && isStream[2 * 20 + 14])
        #expect(d[0 * 20 + 19] == 4.5)  // the stream, 4.5 pixels away
        #expect(abs(d[0 * 20 + 3] - 4.5) < 1e-5)  // the river, 4.5 pixels below
    }

    @Test func diagonalStripMatchesAnalyticDistance() {
        // Long diagonals, both directions, crossing the image from outside it.
        for endY in [100.0, -30.0] {
            let a = SIMD2<Double>(-20, 5), b = SIMD2<Double>(120, endY)
            let result = Waterway.distance([Waterway(kind: .river, points: [a, b])],
                                          width: 96, height: 80, limit: 8) { ($0, $1) }
            let delta = b - a, ll = (delta * delta).sum()
            for row in 0..<80 {
                for col in 0..<96 {
                    let p = SIMD2<Double>(Double(col) + 0.5, Double(row) + 0.5)
                    let t = min(1, max(0, ((p - a) * delta).sum() / ll))
                    let e = a + t * delta - p
                    let expected = min(8, Float((e * e).sum().squareRoot()))
                    #expect(abs(result.distance[row * 96 + col] - expected) < 1e-5)
                }
            }
        }
    }

    @Test func packedInTheAlphaChannel() {
        let grid = HeightGrid(width: 3, height: 1, cellSize: 30, center: GeoCoordinate(latitude: 46, longitude: 7),
                              heights: [1000, 1000, 1000])
        let px = MapLines.texture(grid, known: nil, countries: nil, borderDistance: nil,
                                  waterways: ([0, 4, 8], [false, true, false]))
        #expect(px[3] == 0 && px[7] == 0x80 | 64 && px[11] == 127)
        // Without waterways: as far away as can be.
        #expect(MapLines.texture(grid, known: nil, countries: nil, borderDistance: nil)[3] == 255)
    }
}
