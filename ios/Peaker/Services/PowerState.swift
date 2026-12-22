import Foundation
import Observation

/// Whether to save power: the phone is hot or in Low Power Mode. The peak finder then follows the phone at 30 Hz,
/// the 3D views render with fewer pixels and the map's start animation stands still.
@MainActor
@Observable
final class PowerState {
    private(set) var savesPower = PowerState.current

    init() {
        // Kept for the app's lifetime, like `AppModel`: never removed. Posted on any thread.
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
    }

    private func update() {
        if savesPower != Self.current { savesPower = Self.current }
    }

    private static var current: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }
}
