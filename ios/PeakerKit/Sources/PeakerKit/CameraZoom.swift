import Foundation

/// Zoom of the back camera, counted from its main (wide) lens = 1× as in Apple's Camera, whatever the capture device
/// counts from: with an ultra-wide lens, its factor 1 is that lens (0.5×).
public struct CameraZoom: Sendable, Hashable {
    /// Field of view at 1×, across the sensor's long side (degrees).
    public let base: Double
    /// The steps offered as buttons: the ultra-wide lens, 1×, 2×, the telephoto lens and twice that (iPhone 17 Pro:
    /// 0.5, 1, 2, 4, 8).
    public let steps: [Double]
    /// Widest zoom: 1, or the ultra-wide lens's.
    public let minimum: Double
    /// Closest zoom: a little digital zoom beyond the last step.
    public let maximum: Double
    /// The capture device's factor at 1×.
    private let wideFactor: Double
    /// Below 1× the view widens a little more or less than the factor says, so that it is exact at both lenses: the
    /// ultra-wide's real angle rarely is exactly twice as wide.
    private let spread: Double

    /// - Parameters:
    ///   - base: field of view of the main lens
    ///   - ultraWide: field of view at the capture device's factor 1, if that is an ultra-wide lens
    ///   - wideFactor: the capture device's factor at which the main lens takes over from it (1 without one)
    ///   - telephoto: the capture device's factor at which the telephoto lens takes over; nil without one
    ///   - deviceMaximum: largest factor of the capture device
    public init(base: Double = 65, ultraWide: Double? = nil, wideFactor: Double = 1, telephoto: Double?,
                deviceMaximum: Double) {
        let wide = max(1, wideFactor)
        let limit = max(1, deviceMaximum / wide)
        var wanted = [1 / wide, 1, 2]
        if let telephoto, telephoto > wide {
            // Sensors have enough pixels for twice the lens's own magnification.
            wanted += [telephoto / wide, telephoto / wide * 2]
        }
        let steps = Set(wanted).filter { $0 <= limit }.sorted()
        self.base = base
        self.wideFactor = wide
        self.steps = steps
        minimum = 1 / wide
        maximum = min(limit, max(6, (steps.last ?? 1) * 1.5))
        if let ultraWide, wide > 1, ultraWide > base, ultraWide < 170 {
            spread = log(Self.tangent(ultraWide) / Self.tangent(base)) / log(wide)
        } else {
            spread = 1
        }
    }

    /// The step in use at a zoom factor: the last one reached.
    public func step(at factor: Double) -> Double {
        steps.last { $0 <= factor * 1.01 } ?? minimum
    }

    /// Zoom factor that shows `fieldOfView` (degrees across the long side), and the reverse.
    public func factor(fieldOfView: Double) -> Double {
        let ratio = Self.tangent(base) / Self.tangent(fieldOfView)
        return ratio >= 1 ? ratio : pow(ratio, 1 / spread)
    }

    public func fieldOfView(factor: Double) -> Double {
        let ratio = factor >= 1 ? factor : pow(factor, spread)
        return degrees(2 * atan(Self.tangent(base) / ratio))
    }

    /// What to set on the capture device for a zoom factor.
    public func deviceFactor(_ factor: Double) -> Double {
        max(1, min(max(factor, minimum), maximum) * wideFactor)
    }

    private static func tangent(_ fieldOfView: Double) -> Double { tan(radians(fieldOfView) / 2) }
}
