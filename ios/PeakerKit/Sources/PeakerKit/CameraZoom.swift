import Foundation

/// Zoom steps of the back camera, counted from its main (wide) lens = 1×.
public struct CameraZoom: Sendable, Hashable {
    /// The steps offered as buttons: 1×, 2×, the telephoto lens and twice that (iPhone 17 Pro: 1, 2, 4, 8).
    public let steps: [Double]
    /// Closest zoom: a little digital zoom beyond the last step.
    public let maximum: Double

    /// - Parameters:
    ///   - telephoto: zoom at which the telephoto lens takes over; nil without one
    ///   - deviceMaximum: what the camera allows
    public init(telephoto: Double?, deviceMaximum: Double) {
        let limit = max(1, deviceMaximum)
        var wanted = [1.0, 2]
        if let telephoto, telephoto > 1 {
            // Sensors have enough pixels for twice the lens's own magnification.
            wanted += [telephoto, telephoto * 2]
        }
        let steps = Set(wanted).filter { $0 <= limit }.sorted()
        self.steps = steps
        maximum = min(limit, max(6, (steps.last ?? 1) * 1.5))
    }

    /// The step in use at a zoom factor: the last one reached.
    public func step(at factor: Double) -> Double {
        steps.last { $0 <= factor * 1.01 } ?? 1
    }

    /// Zoom factor that shows `fieldOfView` (degrees) with a lens that shows `base` at 1×, and the reverse.
    public static func factor(fieldOfView: Double, base: Double) -> Double {
        tan(radians(base) / 2) / tan(radians(fieldOfView) / 2)
    }

    public static func fieldOfView(factor: Double, base: Double) -> Double {
        degrees(2 * atan(tan(radians(base) / 2) / factor))
    }
}
