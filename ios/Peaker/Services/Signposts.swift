import os

/// Timing and memory on a device (TODO.md, RV-6): intervals in Instruments' *Points of Interest* (subsystem
/// `com.moritzwolf.peaker`) for the expensive steps, and the memory left after the big builds in the console
/// (category `memory`).
enum Signposts {
    private static let subsystem = "com.moritzwolf.peaker"

    /// Begin an interval with `beginInterval(_:)`, end it with `endInterval(_:_:)` under the same name. (A cheap
    /// value made per use: the interval's state carries its ID.)
    static var signposter: OSSignposter { OSSignposter(subsystem: subsystem, category: .pointsOfInterest) }

    /// Measure `body` as an interval with an ID of its own: intervals of the same name may overlap (the map's layers
    /// load and draw at the same time).
    static func measure<T>(_ name: StaticString, isolation: isolated (any Actor)? = #isolation,
                           _ body: () async throws -> T) async rethrows -> T {
        let interval = begin(name)
        defer { interval.end() }
        return try await body()
    }

    /// An interval that ends with `Interval.end()`, also with an ID of its own.
    static func begin(_ name: StaticString) -> Interval {
        let signposter = signposter
        return Interval(name: name, state: signposter.beginInterval(name, id: signposter.makeSignpostID()))
    }

    struct Interval {
        fileprivate let name: StaticString
        fileprivate let state: OSSignpostIntervalState

        func end() { signposter.endInterval(name, state) }
    }

    static func log(_ message: String) {
        Logger(subsystem: subsystem, category: "map").error("\(message, privacy: .public)")
    }

    /// Log how much memory the app may still use before iOS ends it, after `moment`.
    static func logMemory(_ moment: String) {
        let megabytes = os_proc_available_memory() / 1_048_576
        Logger(subsystem: subsystem, category: "memory")
            .info("\(moment, privacy: .public): \(megabytes) MB left before iOS ends the app")
    }
}
