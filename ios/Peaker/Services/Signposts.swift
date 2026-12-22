import os

/// Timing and memory on a device (TODO.md, RV-6): intervals in Instruments' *Points of Interest* (subsystem
/// `com.moritzwolf.peaker`) for the expensive steps, and the memory left after the big builds in the console
/// (category `memory`).
enum Signposts {
    private static let subsystem = "com.moritzwolf.peaker"

    /// Begin an interval with `beginInterval(_:)`, end it with `endInterval(_:_:)` under the same name. (A cheap
    /// value made per use: the interval's state carries its ID.)
    static var signposter: OSSignposter { OSSignposter(subsystem: subsystem, category: .pointsOfInterest) }

    /// Log how much memory the app may still use before iOS ends it, after `moment`.
    static func logMemory(_ moment: String) {
        let megabytes = os_proc_available_memory() / 1_048_576
        Logger(subsystem: subsystem, category: "memory")
            .info("\(moment, privacy: .public): \(megabytes) MB left before iOS ends the app")
    }
}
