import Foundation

/// Map scene units: 1 unit = 1 km. x east, y up, z south, around the frame's centre. Heights are multiplied by
/// the exaggeration. All map layers, peaks and markers are placed through one frame, so they line up.
///
/// With `curvature` the ground falls away from the centre as the Earth's surface does, seen from there (less the
/// usual refraction, as in the horizon engine): the peak finder's terrain view, whose camera stands at the centre.
/// Every place then lies in its true direction and distance from there, as the horizon engine's peaks do. (Straight
/// lines of latitude, as on the map, put a peak 100 km east half a degree beside its label.)
public struct MapFrame: Sendable, Equatable {
    public var center: GeoCoordinate
    public var exaggeration: Float
    public var curvature: Bool

    public init(center: GeoCoordinate, exaggeration: Float, curvature: Bool = false) {
        self.center = center; self.exaggeration = exaggeration; self.curvature = curvature
    }

    static let metresPerDegreeLat = 111_320.0

    /// Scene position of a coordinate at a height (metres).
    public func point(_ c: GeoCoordinate, height: Double) -> SIMD3<Float> {
        if curvature {
            let p = around(sin(radians(c.latitude)), cos(radians(c.latitude)),
                           sin(radians(c.longitude - center.longitude)), cos(radians(c.longitude - center.longitude)),
                           sinCenter: sin(radians(center.latitude)), cosCenter: cos(radians(center.latitude)))
            return SIMD3(p.x, Float(height / 1000) * exaggeration - drop(x: p.x, z: p.y), p.y)
        }
        let east = (c.longitude - center.longitude) * Self.metresPerDegreeLat * cos(center.latitude * .pi / 180)
        let north = (c.latitude - center.latitude) * Self.metresPerDegreeLat
        let x = Float(east / 1000), z = Float(-north / 1000)
        return SIMD3(x, Float(height / 1000) * exaggeration - drop(x: x, z: z), z)
    }

    /// Scene position (x, z) in the true direction and distance from the centre, from sine and cosine of the latitude
    /// and of the longitude east of the centre.
    func around(_ sinLat: Double, _ cosLat: Double, _ sinLon: Double, _ cosLon: Double,
                sinCenter: Double, cosCenter: Double) -> SIMD2<Float> {
        let east = cosLat * sinLon, north = cosCenter * sinLat - sinCenter * cosLat * cosLon
        let across = (east * east + north * north).squareRoot()
        guard across > 0 else { return .zero }
        let angle = atan2(across, sinCenter * sinLat + cosCenter * cosLat * cosLon)
        let scale = Geo.earthRadius / 1000 * angle / across
        return SIMD2(Float(east * scale), Float(-north * scale))
    }

    /// How far (scene units) the Earth's curvature lowers the ground at a scene position (x, z); 0 without
    /// `curvature`.
    public func drop(x: Float, z: Float) -> Float {
        guard curvature else { return 0 }
        let metres = Double((x * x + z * z).squareRoot()) * 1000
        return Float(Geo.curvatureDrop(distance: metres) / 1000) * exaggeration
    }

    /// Coordinate under a scene position (x, z).
    public func coordinate(x: Float, z: Float) -> GeoCoordinate {
        let north = Double(-z) * 1000, east = Double(x) * 1000
        if curvature {
            var c = Geo.destination(from: center, bearing: degrees(atan2(east, north)),
                                    distance: (north * north + east * east).squareRoot())
            // On the centre's side of the date line, as grids count.
            if c.longitude - center.longitude > 180 { c.longitude -= 360 }
            if c.longitude - center.longitude < -180 { c.longitude += 360 }
            return c
        }
        return GeoCoordinate(latitude: center.latitude + north / Self.metresPerDegreeLat,
                             longitude: center.longitude + east / (Self.metresPerDegreeLat * cos(center.latitude * .pi / 180)))
    }
}

/// Vertex and index data of the terrain: one vertex per grid sample.
public struct TerrainMesh: Sendable {
    public var positions: [SIMD3<Float>]
    public var normals: [SIMD3<Float>]
    /// Texture coordinates: (0, 0) top-left (north-west), as the style texture is drawn.
    public var uvs: [SIMD2<Float>]
    public var indices: [UInt32]

    /// - Parameters:
    ///   - frame: the scene's frame; the grid may be centred elsewhere in it (map layers share one frame). Every
    ///     vertex goes through `frame.point`, like peaks and markers, so all layers line up.
    ///   - lowered: scene units to move the whole mesh down (a coarse layer under a detailed one).
    public init(grid: HeightGrid, frame: MapFrame, lowered: Float = 0) {
        let w = grid.width, h = grid.height
        self.init(longitudes: (0..<w).map { grid.coordinate(row: 0, col: Double($0)).longitude },
                  latitudes: (0..<h).map { grid.coordinate(row: Double($0), col: 0).latitude }, us: (0..<w).map { Float($0) / Float(w - 1) },
                  vs: (0..<h).map { Float($0) / Float(h - 1) }, heights: grid.heights, frame: frame, lowered: lowered)
    }

    /// The mesh of a grid that is finest in its middle.
    public init(grid: FocusedGrid, frame: MapFrame) {
        let n = grid.samples
        let us = grid.offsets.map { Float($0 / grid.size + 0.5) }
        self.init(longitudes: (0..<n).map { grid.coordinate(row: 0, col: $0).longitude },
                  latitudes: (0..<n).map { grid.coordinate(row: $0, col: 0).latitude }, us: us, vs: us, heights: grid.heights, frame: frame, lowered: 0)
    }

    /// - Parameters:
    ///   - longitudes, latitudes: of the columns (west to east) and rows (north to south).
    ///   - us, vs: their texture coordinates.
    private init(longitudes: [Double], latitudes: [Double], us: [Float], vs: [Float], heights: [Float], frame: MapFrame,
                 lowered: Float) {
        let w = longitudes.count, h = latitudes.count
        // Each column and row once, instead of whole coordinate transforms per vertex. On the map (no curvature) a
        // column has one x and a row one z.
        let xs = longitudes.map { frame.point(GeoCoordinate(latitude: frame.center.latitude, longitude: $0), height: 0).x }
        let zs = latitudes.map { frame.point(GeoCoordinate(latitude: $0, longitude: frame.center.longitude), height: 0).z }
        let lons = longitudes.map { radians($0 - frame.center.longitude) }
        let sinLons = lons.map { sin($0) }, cosLons = lons.map { cos($0) }
        let sinCenter = sin(radians(frame.center.latitude)), cosCenter = cos(radians(frame.center.latitude))
        positions = []
        uvs = []
        positions.reserveCapacity(w * h)
        uvs.reserveCapacity(w * h)
        for r in 0..<h {
            let sinLat = sin(radians(latitudes[r])), cosLat = cos(radians(latitudes[r]))
            for c in 0..<w {
                let height = heights[r * w + c]
                let p = frame.curvature
                    ? frame.around(sinLat, cosLat, sinLons[c], cosLons[c], sinCenter: sinCenter, cosCenter: cosCenter)
                    : SIMD2(xs[c], zs[r])
                let y = (height.isNaN ? 0 : height / 1000 * frame.exaggeration) - lowered - frame.drop(x: p.x, z: p.y)
                positions.append(SIMD3(p.x, y, p.y))
                uvs.append(SIMD2(us[c], vs[r]))
            }
        }
        // Normals from the neighbouring vertices (central differences, one-sided at the edges).
        normals = []
        normals.reserveCapacity(w * h)
        for r in 0..<h {
            for c in 0..<w {
                let east = positions[r * w + min(c + 1, w - 1)] - positions[r * w + max(c - 1, 0)]
                let south = positions[min(r + 1, h - 1) * w + c] - positions[max(r - 1, 0) * w + c]
                var n = SIMD3(south.y * east.z - south.z * east.y, south.z * east.x - south.x * east.z,
                              south.x * east.y - south.y * east.x)
                let length = (n * n).sum().squareRoot()
                n = length > 0 ? n / length : SIMD3(0, 1, 0)
                normals.append(n.y < 0 ? -n : n)
            }
        }
        indices = Self.indices(width: w, height: h)
    }

    /// Two upward-facing triangles per grid cell; cells for which `skip` (row, col of the cell's north-west
    /// corner) is true are left out.
    public static func indices(width w: Int, height h: Int, skip: ((Int, Int) -> Bool)? = nil) -> [UInt32] {
        var out: [UInt32] = []
        out.reserveCapacity((w - 1) * (h - 1) * 6)
        for r in 0..<(h - 1) {
            if Task.isCancelled { return out }
            for c in 0..<(w - 1) {
                if let skip, skip(r, c) { continue }
                let i = UInt32(r * w + c), right = i + 1, below = i + UInt32(w), diagonal = below + 1
                // Counter-clockwise seen from above (+y), so the faces point up.
                out.append(i); out.append(below); out.append(right)
                out.append(right); out.append(below); out.append(diagonal)
            }
        }
        return out
    }

    /// Indices without the cells lying entirely inside a scene rectangle (x, z): the hole a detailed layer fills.
    public func indices(width: Int, height: Int, excluding rect: (minX: Float, minZ: Float, maxX: Float, maxZ: Float)) -> [UInt32] {
        Self.indices(width: width, height: height) { r, c in
            for (dr, dc) in [(0, 0), (0, 1), (1, 0), (1, 1)] {
                let p = positions[(r + dr) * width + c + dc]
                if p.x < rect.minX || p.x > rect.maxX || p.z < rect.minZ || p.z > rect.maxZ { return false }
            }
            return true
        }
    }
}

/// The map's camera: looks at a target on the ground from a distance, turned by `heading` (degrees clockwise
/// from north; 0 = north up) and tilted by `pitch` (degrees below the horizontal; 90 = straight down, the flat map).
public struct MapCamera: Sendable, Equatable {
    public var target: SIMD3<Float>
    /// Kilometres from the target.
    public var distance: Float
    public var heading: Float
    public var pitch: Float
    /// Vertical field of view (degrees).
    public var fieldOfView: Float

    public static let pitchRange: ClosedRange<Float> = 25...90
    /// Beyond the farthest distance the map becomes the globe.
    public static let distanceRange: ClosedRange<Float> = 1.5...800

    /// Flattest allowed view at a distance: zoomed far out the view looks down more, so it shows the country
    /// rather than the horizon beyond the loaded area.
    public static func minimumPitch(distance: Float) -> Float {
        min(80, pitchRange.lowerBound + max(0, distance - 20) / 2.5)
    }

    public init(target: SIMD3<Float>, distance: Float, heading: Float = 0, pitch: Float = 50, fieldOfView: Float = 50) {
        self.target = target; self.distance = distance; self.heading = heading; self.pitch = pitch
        self.fieldOfView = fieldOfView
    }

    /// Unit vector from the eye towards the target.
    public var forward: SIMD3<Float> {
        let h = heading * .pi / 180, p = pitch * .pi / 180
        // Heading 0 looks north (−z); pitch tilts it down.
        return SIMD3(sin(h) * cos(p), -sin(p), -cos(h) * cos(p))
    }

    public var eye: SIMD3<Float> { target - forward * distance }

    /// Screen "up" in the world; straight down still keeps north (rotated by heading) at the top.
    public var up: SIMD3<Float> {
        let h = heading * .pi / 180, p = pitch * .pi / 180
        return SIMD3(sin(h) * sin(p), cos(p), -cos(h) * sin(p))
    }

    public var right: SIMD3<Float> { cross(forward, up) }

    /// Screen position (points, origin top-left) of a scene point, and its distance along the view; nil behind
    /// the camera.
    public func project(_ p: SIMD3<Float>, width: Float, height: Float) -> (x: Float, y: Float, depth: Float)? {
        let v = p - eye
        let z = dot(v, forward)
        guard z > 0.01 else { return nil }
        let focal = height / 2 / tan(fieldOfView * .pi / 360)
        return (width / 2 + dot(v, right) / z * focal, height / 2 - dot(v, up) / z * focal, z)
    }

    /// Scene point on the ground plane y = `groundHeight` under a screen position, if the ray hits it.
    public func groundPoint(x: Float, y: Float, width: Float, height: Float, groundHeight: Float) -> SIMD3<Float>? {
        let focal = height / 2 / tan(fieldOfView * .pi / 360)
        let ray = forward + right * ((x - width / 2) / focal) + up * ((height / 2 - y) / focal)
        guard ray.y < -1e-4 else { return nil }
        let t = (groundHeight - eye.y) / ray.y
        return eye + ray * t
    }

    /// Move the target by a screen drag (points), keeping it on the ground plane at its height.
    public func panned(dx: Float, dy: Float, width: Float, height: Float) -> MapCamera {
        guard let a = groundPoint(x: width / 2, y: height / 2, width: width, height: height, groundHeight: target.y),
              let b = groundPoint(x: width / 2 - dx, y: height / 2 - dy, width: width, height: height, groundHeight: target.y)
        else { return self }
        var moved = self
        moved.target += SIMD3(b.x - a.x, 0, b.z - a.z)
        return moved
    }

    /// The same picture with the target on the ground in the middle of the screen (`ground`: scene height at x, z). Panning
    /// keeps the target's height, so after a way over mountains and valleys it lies above or below the ground: zooming in
    /// then led into a mountain, or stopped high above a valley.
    public func settled(ground: (Float, Float) -> Float?) -> MapCamera {
        var c = self
        let eye = self.eye, step = distance / 100
        func isBelow(_ t: Float) -> Bool? {
            let p = eye + forward * t
            return ground(p.x, p.z).map { p.y < $0 }
        }
        if isBelow(0) == true {
            // In a mountain already: look at the ground from the same distance.
            c.target.y = ground(target.x, target.z) ?? target.y
        } else {
            guard var high = (1...300).lazy.map({ Float($0) * step }).first(where: { isBelow($0) == true }) else { return self }
            var low = high - step
            for _ in 0..<12 {
                let middle = (low + high) / 2
                if isBelow(middle) == true { high = middle } else { low = middle }
            }
            c.target = eye + forward * high
            c.distance = high
        }
        c = c.clamped()
        // The nearest distance may lie behind the slope in front.
        for _ in 0..<20 {
            guard let h = ground(c.eye.x, c.eye.z), c.eye.y < h + 0.05 else { break }
            c.distance *= 1.15
        }
        return c.clamped()
    }

    /// Keeps the camera usable: limits distance and tilt, and repairs values that are not finite numbers (a
    /// single NaN would otherwise stay forever, since every gesture starts from the current camera).
    public func clamped() -> MapCamera {
        var c = self
        if !(c.target.x.isFinite && c.target.y.isFinite && c.target.z.isFinite) { c.target = .zero }
        if !c.distance.isFinite { c.distance = 16 }
        if !c.heading.isFinite { c.heading = 0 }
        if !c.pitch.isFinite { c.pitch = 55 }
        if !c.fieldOfView.isFinite || c.fieldOfView < 10 || c.fieldOfView > 120 { c.fieldOfView = 50 }
        c.distance = min(max(c.distance, Self.distanceRange.lowerBound), Self.distanceRange.upperBound)
        c.pitch = min(max(c.pitch, Self.minimumPitch(distance: c.distance)), Self.pitchRange.upperBound)
        c.heading = c.heading.truncatingRemainder(dividingBy: 360)
        if c.heading < 0 { c.heading += 360 }
        return c
    }
}

private func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

private func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { (a * b).sum() }

public extension HeightGrid {
    /// The largest scene rectangle (x, z) the grid covers in a frame, `inset` smaller on each side. In a curved frame the
    /// grid's edges are bent: what lies inside all of them.
    func sceneRect(frame: MapFrame, inset: Float) -> (minX: Float, minZ: Float, maxX: Float, maxZ: Float) {
        let right = Double(width - 1), bottom = Double(height - 1)
        func edge(_ place: (Double) -> (row: Double, col: Double)) -> [SIMD3<Float>] {
            (0...16).map { step in
                let p = place(Double(step) / 16)
                return frame.point(coordinate(row: p.row, col: p.col), height: 0)
            }
        }
        let west = edge { ($0 * bottom, 0) }, east = edge { ($0 * bottom, right) }
        let north = edge { (0, $0 * right) }, south = edge { (bottom, $0 * right) }
        return (west.map(\.x).max()! + inset, north.map(\.z).max()! + inset,
                east.map(\.x).min()! - inset, south.map(\.z).min()! - inset)
    }

    /// Coordinate of a (fractional) sample position: the inverse of `position(of:)`, as `sample` lays it out.
    func coordinate(row: Double, col: Double) -> GeoCoordinate {
        let half = Double(width - 1) * cellSize / 2
        let north = half - row * cellSize, east = col * cellSize - half
        return GeoCoordinate(latitude: center.latitude + north / 111_320,
                             longitude: center.longitude + east / (111_320 * cos(center.latitude * .pi / 180)))
    }

    /// Surface normals for lighting on the GPU (the peak finder's terrain, lit by the real sun), every `step`-th
    /// sample: RGBA, the unit normal's east, up and south components (scene axes) each mapped from −1…1 to 0…255,
    /// alpha 255. True to scale. Water and missing heights are flat.
    func normalTexture(step: Int = 1) -> (pixels: [UInt8], width: Int, height: Int) {
        let step = max(1, step)
        let w = (width + step - 1) / step, h = (height + step - 1) / step
        var out = [UInt8](repeating: 255, count: w * h * 4)
        guard w > 0, h > 0 else { return (out, w, h) }
        var sampled = [Float](repeating: .nan, count: w * h)
        for row in 0..<h {
            for col in 0..<w { sampled[row * w + col] = heights[row * step * width + col * step] }
        }
        let water = sampled.map { !$0.isNaN && $0 <= 0.5 }
        let span = 2 * Float(step) * Float(cellSize)
        sampled.withUnsafeBufferPointer { heights in water.withUnsafeBufferPointer { water in
            nonisolated(unsafe) let heights = heights
            nonisolated(unsafe) let water = water
            @inline(__always) func at(_ r: Int, _ c: Int, else fallback: Float) -> Float {
                let v = heights[min(max(r, 0), h - 1) * w + min(max(c, 0), w - 1)]
                return v.isNaN ? fallback : v
            }
            @inline(__always) func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 0.5 + 0.5) * 255 + 0.5))) }
            Parallel.writeRows(&out, rows: h) { rows, out in
                for row in rows {
                    for col in 0..<w {
                        let here = heights[row * w + col]
                        var east: Float = 0, up: Float = 1, south: Float = 0
                        if !here.isNaN && !water[row * w + col] {
                            let dzdx = (at(row, col + 1, else: here) - at(row, col - 1, else: here)) / span
                            let dzdy = (at(row - 1, col, else: here) - at(row + 1, col, else: here)) / span  // north
                            let length = (dzdx * dzdx + dzdy * dzdy + 1).squareRoot()
                            east = -dzdx / length
                            up = 1 / length
                            south = dzdy / length
                        }
                        let i = (row * w + col) * 4
                        out[i] = byte(east)
                        out[i + 1] = byte(up)
                        out[i + 2] = byte(south)
                    }
                }
            }
        } }
        return (out, w, h)
    }

    /// Scene height (km, exaggerated) at a scene position (x, z), interpolated; nil outside the grid.
    func sceneHeight(x: Float, z: Float, frame: MapFrame) -> Float? {
        let p = position(of: frame.coordinate(x: x, z: z))
        return interpolatedHeight(row: p.row, col: p.col).map { $0 / 1000 * frame.exaggeration - frame.drop(x: x, z: z) }
    }

    private func interpolatedHeight(row: Double, col: Double) -> Float? {
        guard col >= 0, row >= 0, col <= Double(width - 1), row <= Double(height - 1) else { return nil }
        let c = min(Int(col), width - 2), r = min(Int(row), height - 2)
        let fc = Float(col - Double(c)), fr = Float(row - Double(r))
        let v = self[r, c] * (1 - fr) * (1 - fc) + self[r, c + 1] * (1 - fr) * fc
            + self[r + 1, c] * fr * (1 - fc) + self[r + 1, c + 1] * fr * fc
        return v.isNaN ? 0 : v
    }

    /// True if nothing on the terrain blocks the straight line from `eye` to `point` (scene units). Aims a
    /// little above the summit (`clearance`) so the peak's own slope doesn't hide it.
    func isVisible(_ point: SIMD3<Float>, from eye: SIMD3<Float>, frame: MapFrame,
                   clearance: Float = 0.03, steps: Int = 96) -> Bool {
        let target = point + SIMD3(0, clearance, 0)
        let start = position(of: frame.coordinate(x: eye.x, z: eye.z))
        let end = position(of: frame.coordinate(x: target.x, z: target.z))
        for i in 1..<steps {
            let t = Double(i) / Double(steps)
            let row = start.row + (end.row - start.row) * t
            let col = start.col + (end.col - start.col) * t
            if let height = interpolatedHeight(row: row, col: col) {
                let ground = height / 1000 * frame.exaggeration
                    - frame.drop(x: eye.x + (target.x - eye.x) * Float(t), z: eye.z + (target.z - eye.z) * Float(t))
                if ground > eye.y + (target.y - eye.y) * Float(t) { return false }
            }
        }
        return true
    }
}
