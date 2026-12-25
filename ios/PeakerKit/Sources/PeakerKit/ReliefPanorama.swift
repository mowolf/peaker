import Dispatch
import Foundation

/// The terrain all around the viewpoint, shaded like a pencil drawing, as one picture: the peak finder's outlines get
/// their depth from it. Columns are azimuths, rows altitudes (finer towards the horizon, see `row(altitude:)`). Drawing
/// it for a camera pose is a lookup per screen pixel: on the GPU by `reliefPanorama` in `ReliefPanorama.metal`, whose
/// mapping and colours `color(_:)` repeats here for saved pictures and tests.
///
/// The light comes from the upper left of wherever one looks, not from a fixed side: every slope reads the same way
/// round the whole panorama, as in drawn ones.
public struct ReliefPanorama: Sendable {
    public let width: Int
    public let height: Int
    /// RGBA, row by row from the top: R light (0 dark … 255), G haze with distance, B 255 where there is terrain and
    /// 0 in the sky, A 255.
    public let pixels: Data

    /// Half the degree range around the horizon that gets half of the rows.
    static let bend = 30.0

    /// Position (0 top … 1 bottom) of an altitude: about four times finer at the horizon than 30° off it.
    static func position(altitude: Double) -> Double {
        0.5 - 0.5 * altitude / (abs(altitude) + bend) * (90 + bend) / 90
    }

    static func altitude(position: Double) -> Double {
        let s = (0.5 - position) * 2 * 90 / (90 + bend)
        return bend * s / (1 - abs(s))
    }

    public static func compute(horizon: HorizonResult, terrain: TerrainModel, width: Int = 3600,
                               height: Int = 1024) -> ReliefPanorama {
        let r = Geo.earthRadius
        let refraction = horizon.settings.refraction
        let distances = horizon.distances
        let sinD = distances.map { sin($0 / r) }, cosD = distances.map { cos($0 / r) }
        let drop = distances.map { Geo.curvatureDrop(distance: $0, refraction: refraction) }
        let lat1 = radians(horizon.observer.latitude), lon1 = radians(horizon.observer.longitude)
        let sinLat1 = sin(lat1), cosLat1 = cos(lat1)
        let eye = horizon.observerHeight

        // One column after the other (in parallel), turned into rows at the end.
        let columns = Parallel.rows(width, width: height, initial: SIMD4<UInt8>(0, 0, 0, 255)) { range, out in
            var light = [Double](repeating: 0, count: height)
            var haze = [Double](repeating: 0, count: height)
            var cover = [Double](repeating: 0, count: height)
            for column in range {
                for y in 0..<height { light[y] = 0; haze[y] = 0; cover[y] = 0 }
                let theta = 2 * Double.pi * Double(column) / Double(width)
                let sinT = sin(theta), cosT = cos(theta)
                /// Lower edge of what isn't covered yet, in rows; from the bottom up.
                var edge = Double(height)
                var maxTan = -Double.infinity
                for i in distances.indices {
                    let sinLat2 = sinLat1 * cosD[i] + cosLat1 * sinD[i] * cosT
                    let lat = degrees(asin(sinLat2))
                    var lon = degrees(lon1 + atan2(sinT * sinD[i] * cosLat1, cosD[i] - sinLat1 * sinLat2))
                    if lon >= 180 { lon -= 360 } else if lon < -180 { lon += 360 }
                    guard let h = terrain.height(latitude: lat, longitude: lon) else { continue }
                    let d = distances[i]
                    let t = (Double(h) - drop[i] - eye) / d
                    guard t > maxTan else { continue }
                    maxTan = t
                    let top = max(0, position(altitude: degrees(atan(t))) * Double(height))
                    guard top < edge else { continue }
                    let shade = Self.shade(terrain, latitude: lat, longitude: lon, height: Double(h), distance: d,
                                           sinT: sinT, cosT: cosT, sight: t)
                    let far = 1 - exp(-d / 60_000)
                    // Each row gets the mean of all it shows: far slopes have many samples per row.
                    var y = min(height - 1, Int(edge))
                    while y >= 0, Double(y + 1) > top {
                        let part = min(edge, Double(y + 1)) - max(top, Double(y))
                        if part > 0 {
                            light[y] += shade * part
                            haze[y] += far * part
                            cover[y] += part
                        }
                        y -= 1
                    }
                    edge = top
                }
                let start = column * height
                var last = SIMD2<Double>(0.5, 1)
                // From the skyline's side the values run on into the sky, so interpolating at its edge stays clean.
                for y in stride(from: height - 1, through: 0, by: -1) {
                    let c = min(1, cover[y])
                    if c > 0.001 { last = SIMD2(light[y], haze[y]) / cover[y] }
                    func byte(_ v: Double) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
                    out[start + y] = SIMD4(byte(last.x), byte(last.y), byte(c), 255)
                }
            }
        }
        let pixels = Parallel.rows(height, width: width * 4, initial: UInt8(0)) { rows, out in
            for y in rows {
                for x in 0..<width {
                    let p = columns[x * height + y], o = (y * width + x) * 4
                    out[o] = p.x; out[o + 1] = p.y; out[o + 2] = p.z; out[o + 3] = p.w
                }
            }
        }
        return ReliefPanorama(width: width, height: height, pixels: Data(pixels))
    }

    /// Light on the ground (0…1) as seen from the viewpoint. `sinT`/`cosT`: direction looked in; `sight`: tangent of
    /// the line of sight.
    private static func shade(_ terrain: TerrainModel, latitude: Double, longitude: Double, height: Double,
                              distance: Double, sinT: Double, cosT: Double, sight: Double) -> Double {
        // Slopes over about what a pixel covers there: finer detail far away would only flicker.
        let reach = max(50, distance * 0.0012)
        let dLat = degrees(reach / Geo.earthRadius)
        let dLon = dLat / max(0.05, cos(radians(latitude)))
        func at(_ north: Double, _ east: Double) -> Double {
            var lon = longitude + east * dLon
            if lon >= 180 { lon -= 360 } else if lon < -180 { lon += 360 }
            return terrain.height(latitude: latitude + north * dLat, longitude: lon).map { Double($0) } ?? height
        }
        let north = (at(1, 0) - at(-1, 0)) / (2 * reach), east = (at(0, 1) - at(0, -1)) / (2 * reach)
        // Slope away from the viewer and to the right.
        let away = north * cosT + east * sinT, right = east * cosT - north * sinT
        let length = (1 + away * away + right * right).squareRoot()
        // The light: from the left, above and a little behind the viewer.
        let lit = max(0, (0.62 * right + 0.42 * away + 0.66) / length)
        // Ground seen edge-on (ribs, shoulders) darkens towards its outline, like pencil hatching.
        let facing = max(0, (away - sight) / length / (1 + sight * sight).squareRoot())
        let contour = min(1, facing / 0.22)
        return lit * (0.72 + 0.28 * contour)
    }

    // MARK: - Drawing

    /// Colour and coverage (alpha) of a sample (all 0…1). The same as in `ReliefPanorama.metal`.
    static func color(_ s: SIMD4<Double>) -> SIMD4<Double> {
        func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
            let t = max(0, min(1, (x - a) / (b - a)))
            return t * t * (3 - 2 * t)
        }
        let dark = SIMD3(0.045, 0.06, 0.10), bright = SIMD3(0.46, 0.55, 0.68), air = SIMD3(0.36, 0.45, 0.59)
        let near = dark + (bright - dark) * smoothstep(0.15, 1, s.x)
        // The ground at one's feet stays dark, so labels and controls stand out on it.
        let depth = 0.5 + 0.5 * smoothstep(0, 0.07, s.y)
        let c = near * depth + (air - near * depth) * (0.62 * s.y)
        return SIMD4(c.x, c.y, c.z, smoothstep(0.25, 0.75, s.z))
    }

    func sample(azimuth: Double, altitude: Double) -> SIMD4<Double> {
        let x = Geo.normalizedDegrees(azimuth) / 360 * Double(width)
        let y = max(0, min(Double(height - 1), Self.position(altitude: altitude) * Double(height) - 0.5))
        let x0 = Int(x) % width, x1 = (x0 + 1) % width, y0 = Int(y), y1 = min(height - 1, y0 + 1)
        let fx = x - floor(x), fy = y - floor(y)
        return pixels.withUnsafeBytes { p in
            func at(_ x: Int, _ y: Int) -> SIMD4<Double> {
                let o = (y * width + x) * 4
                return SIMD4(Double(p[o]), Double(p[o + 1]), Double(p[o + 2]), Double(p[o + 3])) / 255
            }
            let top = at(x0, y0) * (1 - fx) + at(x1, y0) * fx
            let bottom = at(x0, y1) * (1 - fx) + at(x1, y1) * fx
            return top * (1 - fy) + bottom * fy
        }
    }

    /// What `pose` sees, as premultiplied RGBA with a clear sky. `scale`: pixels per point of the pose.
    public func render(pose: CameraPose, width w: Int, height h: Int, scale: Double = 1) -> [UInt8] {
        Parallel.rows(h, width: w * 4, initial: UInt8(0)) { rows, out in
            for y in rows {
                for x in 0..<w {
                    let d = pose.direction(x: (Double(x) + 0.5) / scale, y: (Double(y) + 0.5) / scale).azimuthAltitude
                    let c = Self.color(sample(azimuth: d.azimuth, altitude: d.altitude))
                    let o = (y * w + x) * 4
                    for k in 0..<3 { out[o + k] = UInt8((c[k] * c.w * 255).rounded()) }
                    out[o + 3] = UInt8((c.w * 255).rounded())
                }
            }
        }
    }
}
