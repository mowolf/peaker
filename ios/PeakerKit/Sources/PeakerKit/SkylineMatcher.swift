import Foundation

/// A small grey picture, upright as on screen.
public struct GrayImage: Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height)
        self.width = width; self.height = height; self.pixels = pixels
    }

    /// From a camera's luma plane, scaled down (each pixel the mean of a block) and turned clockwise by `rotation`
    /// degrees (0, 90, 180, 270) so it is upright. Its long side gets at most `maxSide` pixels.
    public init(luma: UnsafePointer<UInt8>, width w: Int, height h: Int, bytesPerRow: Int, rotation: Int,
                maxSide: Int) {
        let step = max(1, Int((Double(max(w, h)) / Double(maxSide)).rounded(.up)))
        let sw = w / step, sh = h / step
        let turned = rotation == 90 || rotation == 270
        let width = turned ? sh : sw, height = turned ? sw : sh
        var out = [UInt8](repeating: 0, count: width * height)
        for sy in 0..<sh {
            for sx in 0..<sw {
                var sum = 0
                for y in 0..<step {
                    let row = luma + (sy * step + y) * bytesPerRow + sx * step
                    for x in 0..<step { sum += Int(row[x]) }
                }
                let value = UInt8(sum / (step * step))
                switch rotation {
                case 90: out[sx * width + (width - 1 - sy)] = value
                case 180: out[(height - 1 - sy) * width + (width - 1 - sx)] = value
                case 270: out[(height - 1 - sx) * width + sy] = value
                default: out[sy * width + sx] = value
                }
            }
        }
        self.init(width: width, height: height, pixels: out)
    }
}

/// Lines the computed skyline up with the one in a camera picture. The gyroscope and gravity know the phone's tilt
/// well, but the compass is often several degrees off, which puts every name on the wrong mountain; the shape of the
/// skyline tells the true direction.
public enum SkylineMatcher {
    public struct Match: Sendable, Hashable {
        /// Correction to add to the pose, degrees: clockwise, and up.
        public var yaw: Double
        public var pitch: Double
        /// Share of the skyline found in the picture (0…1), roughly.
        public var score: Double
        /// How much better this is than the best other direction.
        public var margin: Double
    }

    /// Below these the picture doesn't tell: fog, a flat horizon, trees or a house in front.
    static let minScore = 0.42
    static let minMargin = 0.07

    /// How far off the sensors may be (degrees): the compass a lot, gravity hardly.
    public static let maxYaw = 20.0, maxPitch = 3.0

    /// - Parameters:
    ///   - pose: the camera as the sensors have it, projecting onto the picture's pixels
    ///   - maxYaw, maxPitch: how far off the sensors may be (degrees)
    /// - Returns: nil unless one direction clearly fits best.
    public static func match(_ image: GrayImage, pose: CameraPose, horizon: HorizonResult,
                             maxYaw: Double = Self.maxYaw, maxPitch: Double = Self.maxPitch) -> Match? {
        let scale = Self.scale(image, pose)
        guard let best = search(image, pose: pose, horizon: horizon, maxYaw: maxYaw, maxPitch: maxPitch),
              best.score >= minScore, best.margin >= minMargin,
              // At the end of the range the true direction may lie beyond it.
              abs(best.yaw) < (maxYaw - 0.5) * scale, abs(best.pitch) < (maxPitch - 0.15) * scale else { return nil }
        return best
    }

    /// Zoomed in, a pixel is a smaller angle: search in finer steps, and less far (a narrow view of the skyline fits
    /// in too many places; the compass is best corrected at 1×). 1 for a view 65° long, at least a tenth.
    public static func scale(fieldOfView: Double) -> Double { max(0.1, min(1, fieldOfView / 65)) }

    private static func scale(_ image: GrayImage, _ pose: CameraPose) -> Double {
        scale(fieldOfView: degrees(2 * atan(Double(max(image.width, image.height)) / 2 / pose.focalLength)))
    }

    static func search(_ image: GrayImage, pose: CameraPose, horizon: HorizonResult, maxYaw: Double,
                       maxPitch: Double) -> Match? {
        let w = image.width, h = image.height
        guard w >= 32, h >= 32 else { return nil }
        let map = scoreMap(image), sharp = scoreMap(image, isSharp: true)
        let scale = Self.scale(image, pose)
        let maxYaw = maxYaw * scale, maxPitch = maxPitch * scale
        let half = pose.maxVisibleAngle(width: Double(w), height: Double(h))
        let step = 0.4 * scale
        let count = Int((min(170, half + maxYaw) / step).rounded(.up))
        // The skyline as directions, once.
        let center = pose.azimuth
        let line: [Vec3] = (-count...count).map { i in
            let az = Geo.normalizedDegrees(center + Double(i) * step)
            return .direction(azimuth: az, altitude: horizon.skylineAltitude(azimuth: az))
        }

        func score(_ map: [Float], yaw: Double, pitch: Double) -> Double? {
            let p = pose.rotatedYaw(by: yaw).pitched(by: pitch)
            var sum = 0.0
            var inside = 0, across = 0
            for v in line {
                guard let s = p.project(v), s.x >= 0, s.x < Double(w) else { continue }
                across += 1
                guard s.y >= 0, s.y < Double(h) else { continue }
                inside += 1
                sum += Double(map[Int(s.y) * w + Int(s.x)])
            }
            // Most of the skyline must be in the picture.
            guard inside >= 25, inside * 10 >= across * 7 else { return nil }
            return sum / Double(inside)
        }

        // The best tilt for every direction, coarsely; then finer around the best.
        let yawStep = 0.3 * scale, pitchStep = 0.2 * scale
        /// Leans towards the sensors.
        func bias(_ yaw: Double, _ pitch: Double) -> Double { (0.002 * abs(yaw) + 0.01 * abs(pitch)) / scale }
        let yaws = Int((maxYaw / yawStep).rounded()), pitches = Int((maxPitch / pitchStep).rounded())
        var perYaw: [(yaw: Double, pitch: Double, score: Double)] = []
        for i in -yaws...yaws {
            let yaw = Double(i) * yawStep
            var top: (Double, Double)?
            for j in -pitches...pitches {
                let pitch = Double(j) * pitchStep
                // Of two equal fits, the one closer to the sensors.
                guard let s = score(map, yaw: yaw, pitch: pitch).map({ $0 - bias(yaw, pitch) }) else {
                    continue
                }
                if top == nil || s > top!.1 { top = (pitch, s) }
            }
            if let top { perYaw.append((yaw, top.0, top.1)) }
        }
        guard let coarse = perYaw.max(by: { $0.score < $1.score }) else { return nil }
        let rival = perYaw.filter { abs($0.yaw - coarse.yaw) > 1.5 * scale }.map(\.score).max() ?? 0
        var best = (yaw: coarse.yaw, pitch: coarse.pitch, score: -Double.infinity)
        for i in -8...8 {
            for j in -8...8 {
                let yaw = coarse.yaw + Double(i) * 0.05 * scale, pitch = coarse.pitch + Double(j) * 0.05 * scale
                if let s = score(sharp, yaw: yaw, pitch: pitch), s > best.score { best = (yaw, pitch, s) }
            }
        }
        guard best.score.isFinite else { return nil }
        return Match(yaw: best.yaw, pitch: best.pitch, score: coarse.score, margin: coarse.score - rival)
    }

    /// For every pixel, how well a skyline through it fits: an edge there, brighter above, and a sky without edges
    /// over it (edges further down are ridges, trees and rocks). `isSharp`: only right on the edge, to place the
    /// line exactly; otherwise near it too, to find it.
    static func scoreMap(_ image: GrayImage, isSharp: Bool = false) -> [Float] {
        let w = image.width, h = image.height
        let p = image.pixels
        let reach = max(2, h / 160)  // rows compared on each side
        var edge = [Float](repeating: 0, count: w * h)
        // Brightness above minus below each row boundary, over a few pixels each way.
        for x in 0..<w {
            let x0 = max(0, x - 1), x1 = min(w - 1, x + 1)
            var sums = [Float](repeating: 0, count: h + 1)
            for y in 0..<h {
                let row = y * w
                sums[y + 1] = sums[y] + (Float(p[row + x0]) + Float(p[row + x]) + Float(p[row + x1])) / 3
            }
            for y in reach..<(h - reach) {
                let step = (2 * sums[y] - sums[y - reach] - sums[y + reach]) / Float(reach)
                edge[y * w + x] = step > 0 ? step : -0.6 * step  // snow against a dark blue sky counts too
            }
        }
        // What a clear edge is depends on the light and haze.
        let sorted = stride(from: 0, to: edge.count, by: 7).map { edge[$0] }.sorted()
        let strong = max(10, min(40, sorted[sorted.count * 95 / 100]))
        var out = [Float](repeating: 0, count: w * h)
        let clearance = reach * 2
        for x in 0..<w {
            var above: Float = 0
            for y in 0..<h {
                if y >= clearance { above += min(1, max(0, edge[(y - clearance) * w + x] / strong - 0.3)) }
                var e: Float = 0
                if isSharp {
                    e = min(2, edge[y * w + x] / strong)
                } else {
                    // The best edge within a pixel or two: DEM and photo never agree exactly.
                    for k in max(0, y - 2)...min(h - 1, y + 2) {
                        e = max(e, min(1, edge[k * w + x] / strong) * (abs(k - y) == 2 ? 0.7 : 1))
                    }
                }
                out[y * w + x] = e - 0.6 * min(1, above / Float(4 * reach))
            }
        }
        return out
    }
}
