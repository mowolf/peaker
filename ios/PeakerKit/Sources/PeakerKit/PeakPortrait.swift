import Foundation

/// A small 3D picture of a mountain from the elevation data, in the spirit of an emoji: a round slab of the
/// terrain around the summit, cut out like a diorama and seen from slightly above, with snow, rock, meadow and
/// forest in soft colours: from the land cover where downloaded, else guessed from height and slope. Used as the
/// peak book's icon for an entry.
///
/// Rendered on the CPU (a small z-buffered rasteriser over a polar mesh), so it needs nothing but heights.
public enum PeakPortrait {
    public struct Options: Sendable {
        /// Output size in pixels (square).
        public var size = 256
        /// Radius of the terrain disc around the summit, metres.
        public var radius = 2_200.0
        /// Direction the viewer looks in, degrees from north (the viewer stands on the opposite side).
        public var azimuth = 20.0
        /// How far above the horizon the viewer looks down, degrees.
        public var elevation = 24.0
        public init() {}
    }

    /// RGBA pixels, straight (not premultiplied) alpha, rows top to bottom.
    public struct Image: Sendable, Equatable {
        public var width: Int
        public var height: Int
        public var rgba: [UInt8]
    }

    /// - Parameters:
    ///   - cover: `LandCoverClass` raw value at a coordinate (0: unknown); nil to guess from height and slope.
    ///   - height: terrain height at a coordinate, nil where there is no data.
    /// - Returns: nil when the data around the summit is missing.
    public static func render(latitude: Double, longitude: Double, options: Options = Options(),
                              cover: ((Double, Double) -> UInt8)? = nil,
                              height: (Double, Double) -> Float?) -> Image? {
        let rings = 44, segments = 120
        let R = options.radius
        let metresPerLat = 111_320.0
        let metresPerLon = 111_320.0 * cos(latitude * .pi / 180)

        // Polar mesh: vertex 0 is the centre, then ring by ring.
        var xs: [Double] = [0], ys: [Double] = [0]
        for i in 1...rings {
            // Denser near the summit, where the shape is.
            let r = R * pow(Double(i) / Double(rings), 1.15)
            for j in 0..<segments {
                let a = Double(j) / Double(segments) * 2 * .pi
                xs.append(r * sin(a))
                ys.append(r * cos(a))
            }
        }
        var zs = [Double](repeating: 0, count: xs.count)
        for k in xs.indices {
            guard let h = height(latitude + ys[k] / metresPerLat, longitude + xs[k] / metresPerLon) else { return nil }
            zs[k] = Double(h)
        }
        let top = zs.max() ?? 0, low = zs.min() ?? 0
        let relief = max(top - low, 30)
        // Exaggerate low relief so a hill still reads as a mountain, but don't stretch the big ones.
        let exaggeration = min(3, max(1, 0.8 * R / relief))
        let base = low - 0.04 * relief
        let slab = 0.07 * R  // depth of the cut-out below the lowest point
        func index(_ ring: Int, _ seg: Int) -> Int { ring == 0 ? 0 : 1 + (ring - 1) * segments + (seg % segments) }

        // Surface normals (in metres, exaggerated) from the neighbouring vertices.
        // Towards the rim the terrain is pressed down, so the summit stands out like a little island.
        var scaledZ = [Double](repeating: 0, count: zs.count)
        for k in zs.indices {
            let t = min(1, max(0, ((xs[k] * xs[k] + ys[k] * ys[k]).squareRoot() / R - 0.4) / 0.6))
            let falloff = 1 - 0.6 * t * t * (3 - 2 * t)
            scaledZ[k] = (zs[k] - base) * exaggeration * falloff
        }
        func normal(_ ring: Int, _ seg: Int) -> (Double, Double, Double) {
            let r0 = max(ring - 1, 0), r1 = min(ring + 1, rings)
            let a = index(r1, seg), b = index(r0, seg)
            let c = index(max(ring, 1), seg + 1), d = index(max(ring, 1), seg + segments - 1)
            let u = (xs[a] - xs[b], ys[a] - ys[b], scaledZ[a] - scaledZ[b])
            let v = (xs[c] - xs[d], ys[c] - ys[d], scaledZ[c] - scaledZ[d])
            var n = (u.1 * v.2 - u.2 * v.1, u.2 * v.0 - u.0 * v.2, u.0 * v.1 - u.1 * v.0)
            if n.2 < 0 { n = (-n.0, -n.1, -n.2) }
            let l = max(1e-9, (n.0 * n.0 + n.1 * n.1 + n.2 * n.2).squareRoot())
            return (n.0 / l, n.1 / l, n.2 / l)
        }

        // Camera.
        let az = options.azimuth * .pi / 180, el = options.elevation * .pi / 180
        let fwd = (sin(az), cos(az)), right = (cos(az), -sin(az))
        func project(_ x: Double, _ y: Double, _ z: Double) -> (u: Double, v: Double, depth: Double) {
            let w = x * fwd.0 + y * fwd.1
            return (x * right.0 + y * right.1, z * cos(el) + w * sin(el), w * cos(el) - z * sin(el))
        }
        // Light from the upper left of the picture, a little towards the viewer.
        var light = (-0.55 * right.0 - 0.35 * fwd.0, -0.55 * right.1 - 0.35 * fwd.1, 0.75)
        let ll = (light.0 * light.0 + light.1 * light.1 + light.2 * light.2).squareRoot()
        light = (light.0 / ll, light.1 / ll, light.2 / ll)

        // Vertices: surface (with colour) and the slab's bottom ring.
        struct Vertex { var u, v, depth: Double; var r, g, b: Double }
        var surface: [Vertex] = []
        surface.reserveCapacity(xs.count)
        for k in xs.indices {
            let ring = k == 0 ? 0 : (k - 1) / segments + 1, seg = k == 0 ? 0 : (k - 1) % segments
            let n = normal(ring, seg)
            let slope = acos(min(1, n.2 / max(1e-9, (n.0 * n.0 + n.1 * n.1 + n.2 * n.2).squareRoot())))
            // Slope of the real (unexaggerated) terrain decides rock vs snow/grass.
            let realSlope = atan(tan(slope) / exaggeration) * 180 / .pi
            let kind = cover?(latitude + ys[k] / metresPerLat, longitude + xs[k] / metresPerLon) ?? 0
            let color = ground(kind, slope: realSlope) ?? ground(height: zs[k], slope: realSlope, top: top)
            let lambert = max(0, n.0 * light.0 + n.1 * light.1 + n.2 * light.2)
            let shade = 0.62 + 0.5 * lambert
            // Shadows lean blue, as on snow in the sun.
            let shadow = max(0, 0.7 - lambert) * 0.16
            let p = project(xs[k], ys[k], scaledZ[k])
            surface.append(Vertex(u: p.u, v: p.v, depth: p.depth,
                                  r: color.0 * shade - shadow * 0.4, g: color.1 * shade - shadow * 0.15,
                                  b: color.2 * shade + shadow * 0.5))
        }
        let edgeStart = index(rings, 0)
        var bottom: [Vertex] = []
        var rim: [Vertex] = []
        for j in 0..<segments {
            let k = edgeStart + j
            // Side walls: lit by how much they face the light; earth, darker towards the bottom.
            let a = Double(j) / Double(segments) * 2 * .pi
            let facing = max(0, sin(a) * light.0 + cos(a) * light.1) / max(1e-9, (light.0 * light.0 + light.1 * light.1).squareRoot())
            let shade = 0.62 + 0.38 * facing
            let soil = (0.62 * shade, 0.45 * shade, 0.33 * shade)
            let deep = (0.45 * shade, 0.31 * shade, 0.23 * shade)
            let t = project(xs[k], ys[k], scaledZ[k])
            rim.append(Vertex(u: t.u, v: t.v, depth: t.depth, r: soil.0, g: soil.1, b: soil.2))
            let p = project(xs[k], ys[k], -slab)
            bottom.append(Vertex(u: p.u, v: p.v, depth: p.depth, r: deep.0, g: deep.1, b: deep.2))
        }

        // Fit the picture into the frame, leaving room for the shadow below.
        let all = surface + bottom
        let minU = all.map(\.u).min()!, maxU = all.map(\.u).max()!
        let minV = all.map(\.v).min()!, maxV = all.map(\.v).max()!
        let ss = 2  // supersampling
        let size = options.size * ss
        let scale = min(Double(size) * 0.9 / (maxU - minU), Double(size) * 0.84 / (maxV - minV))
        let offU = Double(size) / 2 - (minU + maxU) / 2 * scale
        let offV = Double(size) * 0.47 + (minV + maxV) / 2 * scale
        func screen(_ v: Vertex) -> Vertex {
            var s = v
            s.u = v.u * scale + offU
            s.v = offV - v.v * scale
            return s
        }

        var color = [Float](repeating: 0, count: size * size * 4)
        var zbuf = [Double](repeating: .infinity, count: size * size)

        // Soft contact shadow, an ellipse under the slab.
        let shadowCenter = screen(Vertex(u: (minU + maxU) / 2, v: minV, depth: 0, r: 0, g: 0, b: 0))
        let rx = (maxU - minU) * scale * 0.46, ry = rx * 0.16
        for y in 0..<size {
            for x in 0..<size {
                let dx = (Double(x) - shadowCenter.u) / rx, dy = (Double(y) - shadowCenter.v + ry * 0.2) / ry
                let d = dx * dx + dy * dy
                guard d < 1 else { continue }
                let a = Float(0.22 * (1 - d) * (1 - d))
                let i = (y * size + x) * 4
                color[i + 3] = a  // black with alpha
            }
        }

        func triangle(_ a: Vertex, _ b: Vertex, _ c: Vertex) {
            let a = screen(a), b = screen(b), c = screen(c)
            let area = (b.u - a.u) * (c.v - a.v) - (c.u - a.u) * (b.v - a.v)
            guard abs(area) > 1e-9 else { return }
            let x0 = max(0, Int(floor(min(a.u, b.u, c.u)))), x1 = min(size - 1, Int(ceil(max(a.u, b.u, c.u))))
            let y0 = max(0, Int(floor(min(a.v, b.v, c.v)))), y1 = min(size - 1, Int(ceil(max(a.v, b.v, c.v))))
            guard x0 <= x1, y0 <= y1 else { return }
            for y in y0...y1 {
                let py = Double(y) + 0.5
                for x in x0...x1 {
                    let px = Double(x) + 0.5
                    let w0 = ((b.u - px) * (c.v - py) - (c.u - px) * (b.v - py)) / area
                    let w1 = ((c.u - px) * (a.v - py) - (a.u - px) * (c.v - py)) / area
                    let w2 = 1 - w0 - w1
                    guard w0 >= -1e-6, w1 >= -1e-6, w2 >= -1e-6 else { continue }
                    let z = w0 * a.depth + w1 * b.depth + w2 * c.depth
                    let i = y * size + x
                    guard z < zbuf[i] else { continue }
                    zbuf[i] = z
                    color[i * 4] = Float(w0 * a.r + w1 * b.r + w2 * c.r)
                    color[i * 4 + 1] = Float(w0 * a.g + w1 * b.g + w2 * c.g)
                    color[i * 4 + 2] = Float(w0 * a.b + w1 * b.b + w2 * c.b)
                    color[i * 4 + 3] = 1
                }
            }
        }

        // Surface.
        for j in 0..<segments {
            triangle(surface[0], surface[index(1, j)], surface[index(1, j + 1)])
        }
        for i in 1..<rings {
            for j in 0..<segments {
                let a = surface[index(i, j)], b = surface[index(i, j + 1)]
                let c = surface[index(i + 1, j)], d = surface[index(i + 1, j + 1)]
                triangle(a, c, d)
                triangle(a, d, b)
            }
        }
        // Walls and the bottom (hidden mostly, but closes the slab).
        for j in 0..<segments {
            let n = (j + 1) % segments
            triangle(rim[j], bottom[j], bottom[n])
            triangle(rim[j], bottom[n], rim[n])
        }

        // Downsample.
        let out = options.size
        var rgba = [UInt8](repeating: 0, count: out * out * 4)
        for y in 0..<out {
            for x in 0..<out {
                var r: Float = 0, g: Float = 0, b: Float = 0, a: Float = 0
                for sy in 0..<ss {
                    for sx in 0..<ss {
                        let i = ((y * ss + sy) * size + x * ss + sx) * 4
                        let alpha = color[i + 3]
                        r += color[i] * alpha; g += color[i + 1] * alpha; b += color[i + 2] * alpha; a += alpha
                    }
                }
                let o = (y * out + x) * 4
                let n = Float(ss * ss)
                if a > 0 {
                    rgba[o] = UInt8(max(0, min(255, (r / a * 255).rounded())))
                    rgba[o + 1] = UInt8(max(0, min(255, (g / a * 255).rounded())))
                    rgba[o + 2] = UInt8(max(0, min(255, (b / a * 255).rounded())))
                }
                rgba[o + 3] = UInt8(max(0, min(255, (a / n * 255).rounded())))
            }
        }
        return Image(width: out, height: out, rgba: rgba)
    }

    /// Ground colour of a land cover class (`LandCoverClass` raw value), in the same palette as `ground(height:…)`;
    /// cliffs show rock whatever the class. nil for no data.
    static func ground(_ kind: UInt8, slope: Double) -> (Double, Double, Double)? {
        guard let kind = LandCoverClass(rawValue: kind), kind != .none else { return nil }
        let snow = (0.95, 0.97, 1.0), rock = (0.62, 0.58, 0.56), meadow = (0.55, 0.76, 0.38)
        let forest = (0.27, 0.55, 0.30), scree = (0.72, 0.68, 0.62)
        func mix(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ t: Double) -> (Double, Double, Double) {
            let t = min(1, max(0, t))
            return (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
        }
        let steep = min(1, max(0, (slope - 38) / 14))
        let c: (Double, Double, Double)
        switch kind {
        case .none: return nil
        case .tree, .mangrove: c = forest
        case .shrub: c = mix(forest, meadow, 0.5)
        case .grass: c = meadow
        case .crop: c = (0.76, 0.78, 0.46)
        case .built: c = (0.74, 0.64, 0.61)
        case .bare: return mix(scree, rock, max(0.3, steep))
        case .snow: return mix(snow, rock, (slope - 50) / 12)  // steep faces don't hold ice
        // Lakes are flat: "water" on a slope is the satellite mistaking deep shadow (north faces) for water.
        case .water: return slope < 6 ? (0.42, 0.64, 0.84) : nil
        case .wetland: c = (0.46, 0.66, 0.52)
        case .moss: c = (0.66, 0.70, 0.52)
        }
        return mix(c, rock, steep * 0.8)
    }

    /// Ground colour by height (alpine zones) and slope: snow above the snow line, grey rock where steep or
    /// high, meadow, forest in the valleys.
    static func ground(height: Double, slope: Double, top: Double) -> (Double, Double, Double) {
        let snow = (0.95, 0.97, 1.0), rock = (0.62, 0.58, 0.56), meadow = (0.55, 0.76, 0.38)
        let forest = (0.27, 0.55, 0.30), scree = (0.72, 0.68, 0.62)
        func mix(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ t: Double) -> (Double, Double, Double) {
            let t = min(1, max(0, t))
            return (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
        }
        // Alpine summits below the real snow line keep a little snow on their very top, which reads as
        // "mountain"; hills don't.
        let snowLine = top > 2_000 ? min(2_900, top - 150) : .infinity
        let steep = min(1, max(0, (slope - 32) / 14))
        var c: (Double, Double, Double)
        if height > snowLine {
            c = mix(snow, rock, max(steep, (slope - 40) / 10))
        } else if height > 2_300 {
            c = mix(mix(scree, rock, 0.5), rock, steep)
        } else if height > 1_750 {
            c = mix(mix(meadow, scree, (height - 1_750) / 550), rock, steep)
        } else {
            c = mix(mix(forest, meadow, (height - 1_350) / 400), rock, steep * 0.8)
        }
        return c
    }
}
