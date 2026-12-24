import Foundation

/// Rivers and streams from OpenStreetMap, drawn as blue lines on the map. The pack's peak database holds one blob
/// per 1° tile (table `waterways`, written by the pipeline's `peaks/waterways.py`, docs/pack-format.md): pieces of
/// lines, each as a kind byte, a varint point count and zigzag varint (lon, lat) steps in 1e-5° from the tile's
/// south-west corner.
public struct Waterway: Sendable, Equatable {
    public enum Kind: UInt8, Sendable { case river = 0, stream = 1 }
    public var kind: Kind
    /// (longitude, latitude).
    public var points: [SIMD2<Double>]

    public init(kind: Kind, points: [SIMD2<Double>]) {
        self.kind = kind
        self.points = points
    }

    /// The pieces of one tile's blob; with `kinds`, only those (the others are skipped without building them).
    /// A damaged blob yields the pieces before the damage.
    public static func decode(_ data: Data, tile: TileID, kinds: Set<Kind> = [.river, .stream]) -> [Waterway] {
        let bytes = [UInt8](data)
        var pos = 0
        func varint() -> UInt64? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while pos < bytes.count, shift < 64 {
                let b = bytes[pos]
                pos += 1
                v |= UInt64(b & 0x7F) << shift
                if b < 0x80 { return v }
                shift += 7
            }
            return nil
        }
        func signed() -> Int64? {
            guard let v = varint() else { return nil }
            return Int64(bitPattern: v >> 1) ^ -Int64(bitPattern: v & 1)
        }
        var out: [Waterway] = []
        let scale = 1e-5
        while pos < bytes.count {
            let rawKind = bytes[pos]
            pos += 1
            guard let n = varint(), n < 10_000_000 else { break }
            let kind = Kind(rawValue: rawKind)
            let keep = kind.map { kinds.contains($0) } ?? false
            var x = Int64(tile.lon) * 100_000, y = Int64(tile.lat) * 100_000
            var points: [SIMD2<Double>] = []
            // Each point takes at least two bytes: a damaged count can't reserve more than the blob holds.
            if keep { points.reserveCapacity(min(Int(n), (bytes.count - pos) / 2)) }
            var complete = true
            for _ in 0..<n {
                guard let dx = signed(), let dy = signed() else { complete = false; break }
                x &+= dx  // a damaged step must not overflow
                y &+= dy
                if keep { points.append(SIMD2(Double(x) * scale, Double(y) * scale)) }
            }
            guard complete else { break }
            if let kind, keep, points.count >= 2 { out.append(Waterway(kind: kind, points: points)) }
        }
        return out
    }

    /// Distance (pixels) from each pixel centre of a `width`×`height` image to the nearest line, up to `limit`,
    /// and whether that nearest line is a stream. `pixel` maps (longitude, latitude) to pixel coordinates (pixel
    /// centres at +0.5). Points closer than half a pixel to the one before are skipped, so large areas stay cheap.
    public static func distance(_ lines: [Waterway], width: Int, height: Int, limit: Float,
                                pixel: (Double, Double) -> (x: Double, y: Double)) -> (distance: [Float], stream: [Bool]) {
        var out = [Float](repeating: limit, count: width * height)
        var stream = [Bool](repeating: false, count: width * height)
        let lim = Double(limit)
        // The segments in pixels, once; then bands of rows in parallel, each drawing every segment's part in it
        // (in the same order, so ties resolve as they would one after the other).
        struct Segment { var a: (x: Double, y: Double), b: (x: Double, y: Double), stream: Bool, rows: ClosedRange<Int> }
        var segments: [Segment] = []
        for line in lines {
            if Task.isCancelled { return (out, stream) }
            guard line.points.count >= 2 else { continue }
            let isStream = line.kind == .stream
            var a = pixel(line.points[0].x, line.points[0].y)
            for (index, point) in line.points.enumerated().dropFirst() {
                let b = pixel(point.x, point.y)
                let dx = b.x - a.x, dy = b.y - a.y
                if dx * dx + dy * dy < 0.25, index < line.points.count - 1 { continue }
                defer { a = b }
                let minX = min(a.x, b.x) - lim, maxX = max(a.x, b.x) + lim
                let minY = min(a.y, b.y) - lim, maxY = max(a.y, b.y) + lim
                guard maxX >= 0, maxY >= 0, minX < Double(width), minY < Double(height) else { continue }
                let r0 = max(0, Int(minY.rounded(.down))), r1 = min(height - 1, Int(maxY.rounded(.up)))
                guard r0 <= r1 else { continue }
                segments.append(Segment(a: a, b: b, stream: isStream, rows: r0...r1))
            }
        }
        if Task.isCancelled { return (out, stream) }
        stream.withUnsafeMutableBufferPointer { stream in
            nonisolated(unsafe) let stream = stream
            Parallel.writeRows(&out, rows: height) { band, out in
                for segment in segments {
                    let r0 = max(band.lowerBound, segment.rows.lowerBound)
                    let r1 = min(band.upperBound - 1, segment.rows.upperBound)
                    guard r0 <= r1 else { continue }
                    let a = segment.a, b = segment.b, isStream = segment.stream
                    let dx = b.x - a.x, dy = b.y - a.y
                    let ll = dx * dx + dy * dy
                    let c0 = max(0, Int((min(a.x, b.x) - lim).rounded(.down)))
                    let c1 = min(width - 1, Int((max(a.x, b.x) + lim).rounded(.up)))
                    guard c0 <= c1 else { continue }
                    for r in r0...r1 {
                        let py = Double(r) + 0.5
                        // Only visit the segment's strip in this row, not its whole bounding rectangle.
                        // Any closest point within `limit` must also lie within py ± limit.
                        var left = c0, right = c1
                        if abs(dy) > 1e-12 {
                            let t0 = (py - lim - a.y) / dy, t1 = (py + lim - a.y) / dy
                            let lo = max(0, min(t0, t1)), hi = min(1, max(t0, t1))
                            if lo > hi { continue }
                            let x0 = a.x + lo * dx, x1 = a.x + hi * dx
                            left = max(c0, Int((min(x0, x1) - lim).rounded(.down)))
                            right = min(c1, Int((max(x0, x1) + lim).rounded(.up)))
                        }
                        guard left <= right else { continue }
                        for c in left...right {
                            let px = Double(c) + 0.5
                            let t = ll > 1e-12 ? min(1, max(0, ((px - a.x) * dx + (py - a.y) * dy) / ll)) : 0
                            let ex = a.x + t * dx - px, ey = a.y + t * dy - py
                            let d = Float((ex * ex + ey * ey).squareRoot())
                            let i = r * width + c
                            // A river wins over a stream at the same distance.
                            if d < out[i] || (d == out[i] && !isStream && stream[i]) {
                                out[i] = d
                                stream[i] = isStream
                            }
                        }
                    }
                }
            }
        }
        return (out, stream)
    }
}
