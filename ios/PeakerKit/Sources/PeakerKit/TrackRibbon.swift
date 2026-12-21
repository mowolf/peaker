import simd

/// A track on the peak finder's 3D terrain: a ribbon along the ground, turned to face the viewpoint and widening
/// with distance, so it looks like a line of about constant width on screen. As real geometry the terrain's depth
/// hides it behind ridges. Texture coordinates: u along the line (unused), v across it (0 one edge, 1 the other),
/// for a texture that draws the line with a light halo.
public struct TrackRibbon: Sendable {
    public var positions: [SIMD3<Float>] = []
    public var uvs: [SIMD2<Float>] = []
    public var indices: [UInt32] = []

    public init() {}

    /// Half the ribbon's width per km of distance (radians): ~2 points on a phone's default framing.
    public static let halfWidth: Float = 0.0022
    /// Dashes and gaps along a planned route, as angles seen from the eye (radians).
    public static let dash: Float = 0.012, gap: Float = 0.009

    /// Add one track segment.
    /// - Parameters:
    ///   - points: the segment on the ground (scene km); `y` is replaced by `height`.
    ///   - eye: the viewpoint (scene km); the ribbon faces it.
    ///   - dashed: in dashes (a planned route).
    ///   - height: the ground's scene height at (x, z), nil where there is no terrain (the line breaks there).
    public mutating func add(_ points: [SIMD3<Float>], eye: SIMD3<Float>, dashed: Bool,
                             height: (Float, Float) -> Float?) {
        // Densify, so the ribbon follows the ground between the track's points: closer samples near the eye.
        var dense: [SIMD3<Float>?] = []
        for (a, b) in zip(points, points.dropFirst()) {
            let d = simd_distance(SIMD2(a.x, a.z), SIMD2(b.x, b.z))
            let range = max(0.05, simd_distance(SIMD2(a.x, a.z), SIMD2(eye.x, eye.z)))
            let spacing = max(0.025, 0.008 * range)
            let n = max(1, min(400, Int((d / spacing).rounded(.up))))
            for i in 0..<n {
                let p = a + (b - a) * (Float(i) / Float(n))
                dense.append(height(p.x, p.z).map { SIMD3(p.x, $0, p.z) })
            }
        }
        if let last = points.last { dense.append(height(last.x, last.z).map { SIMD3(last.x, $0, last.z) }) }

        // Runs of points with ground under them, cut into dashes if wanted.
        var run: [SIMD3<Float>] = []
        var along: Float = 0, inDash = true
        func flush() {
            if run.count >= 2 { strip(run, eye: eye) }
            run = []
        }
        for (i, p) in dense.enumerated() {
            guard let p else { flush(); continue }
            if dashed, i > 0, let q = dense[i - 1] {
                // Angle the step covers seen from the eye.
                let step = simd_distance(p, q) / max(0.05, simd_distance(p, eye))
                guard step > 1e-9, step.isFinite else {
                    if inDash { run.append(p) }
                    continue
                }
                along += step
                let limit = inDash ? Self.dash : Self.gap
                if along >= limit {
                    // Split at the dash's end.
                    let t = 1 - (along - limit) / step
                    let cut = q + (p - q) * t
                    if inDash { run.append(cut); flush() } else { run = [cut] }
                    inDash.toggle()
                    along = min(along - limit, inDash ? Self.dash : Self.gap)
                }
            }
            if !dashed || inDash { run.append(p) }
        }
        flush()
    }

    private mutating func strip(_ run: [SIMD3<Float>], eye: SIMD3<Float>) {
        guard run.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return }
        let base = UInt32(positions.count)
        for (i, p) in run.enumerated() {
            let prev = run[max(0, i - 1)], next = run[min(run.count - 1, i + 1)]
            let tangent = next - prev
            let toEye = eye - p
            let range = max(0.05, simd_length(toEye))
            var side = simd_cross(tangent, toEye)
            let length = simd_length(side)
            side = length > 1e-9 ? side / length : SIMD3(1, 0, 0)
            // Lifted off the ground (a little more far away, where the terrain is coarser), never under it.
            let lifted = p + SIMD3(0, 0.002 + 0.0025 * range, 0)
            let half = max(0.0008, Self.halfWidth * range)
            positions.append(lifted - side * half)
            positions.append(lifted + side * half)
            uvs.append(SIMD2(Float(i), 0))
            uvs.append(SIMD2(Float(i), 1))
        }
        for i in 0..<UInt32(run.count - 1) {
            let a = base + 2 * i
            // Both windings: seen from either side (the ribbon turns as the line bends).
            indices += [a, a + 1, a + 2, a + 1, a + 3, a + 2, a, a + 2, a + 1, a + 1, a + 2, a + 3]
        }
    }
}
