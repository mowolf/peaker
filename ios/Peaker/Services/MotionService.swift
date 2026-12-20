import CoreMotion
import Foundation
import Observation
import PeakerKit

/// Device attitude relative to true north (Core Motion `xTrueNorthZVertical`), smoothed.
///
/// Updates arrive at 60 Hz on a background queue and are smoothed there. Only the newest value is handed to the
/// main actor, and only one hand-over is pending at a time: when a frame takes longer than an update interval
/// (the 3D terrain), older values are skipped instead of queueing up on the main queue, where the view would fall
/// further and further behind the phone. Observation notifies on every assignment, even of an equal value, so only
/// values that actually changed are assigned: otherwise every view reading `isCompassUncertain` would redraw 60
/// times a second.
@MainActor
@Observable
final class MotionService {
    @ObservationIgnored private let manager = CMMotionManager()
    @ObservationIgnored private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Motion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        return queue
    }()
    @ObservationIgnored private let relay = Relay()
    private(set) var attitude: Quaternion?
    /// Compass calibration quality; low values mean the heading may be off by 10°+.
    private(set) var isCompassUncertain = false
    private(set) var isRunning = false

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        let frame: CMAttitudeReferenceFrame = frames.contains(.xTrueNorthZVertical) ? .xTrueNorthZVertical
            : .xMagneticNorthZVertical
        manager.deviceMotionUpdateInterval = 1.0 / 60.0
        manager.showsDeviceMovementDisplay = true
        isRunning = true
        let handler = Self.handler(relay: relay) { [weak self] in self?.deliver() }
        manager.startDeviceMotionUpdates(using: frame, to: queue, withHandler: handler)
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        if isRunning { isRunning = false }
    }

    /// The newest smoothed value, on the main actor.
    private func deliver() {
        guard let value = relay.take() else { return }
        attitude = value.attitude
        if isCompassUncertain != value.uncertain { isCompassUncertain = value.uncertain }
    }

    /// The motion handler, made outside the main actor: it runs on the motion queue.
    nonisolated private static func handler(relay: Relay, deliver: @escaping @MainActor @Sendable () -> Void)
        -> CMDeviceMotionHandler {
        { motion, _ in
            guard let motion else { return }
            // Plain values out of the (non-Sendable) CMDeviceMotion.
            let q = motion.attitude.quaternion
            let attitude = Quaternion(x: q.x, y: q.y, z: q.z, w: q.w)
            let accuracy = motion.magneticField.accuracy
            let uncertain = accuracy == .uncalibrated || accuracy == .low
            if relay.put(attitude, uncertain: uncertain) {
                DispatchQueue.main.async { MainActor.assumeIsolated { deliver() } }
            }
        }
    }
}

/// Exponential smoothing on the quaternion (normalised lerp) to calm sensor jitter.
private func smooth(_ p: Quaternion?, _ q: Quaternion) -> Quaternion {
    guard let p else { return q }
    let alpha = 0.3
    // q and -q are the same rotation: interpolate towards the closer one.
    let sign: Double = (p.x * q.x + p.y * q.y + p.z * q.z + p.w * q.w) < 0 ? -1 : 1
    var r = Quaternion(x: p.x + alpha * (sign * q.x - p.x), y: p.y + alpha * (sign * q.y - p.y),
                       z: p.z + alpha * (sign * q.z - p.z), w: p.w + alpha * (sign * q.w - p.w))
    let n = (r.x * r.x + r.y * r.y + r.z * r.z + r.w * r.w).squareRoot()
    r = Quaternion(x: r.x / n, y: r.y / n, z: r.z / n, w: r.w / n)
    return r
}

/// Hands the newest smoothed attitude from the motion queue to the main actor.
private final class Relay: @unchecked Sendable {
    private let lock = NSLock()
    private var smoothed: Quaternion?
    private var latest: (attitude: Quaternion, uncertain: Bool)?
    private var scheduled = false

    /// Smooth and keep the value; true when a hand-over must be scheduled (none is pending).
    func put(_ q: Quaternion, uncertain: Bool) -> Bool {
        lock.withLock {
            let value = smooth(smoothed, q)
            smoothed = value
            latest = (value, uncertain)
            if scheduled { return false }
            scheduled = true
            return true
        }
    }

    func take() -> (attitude: Quaternion, uncertain: Bool)? {
        lock.withLock {
            scheduled = false
            defer { latest = nil }
            return latest
        }
    }
}
