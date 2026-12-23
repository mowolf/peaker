import Foundation

/// How the peak book on this device and its copy in iCloud Drive are brought in line (B-14 to B-16), file by file: each
/// side is compared with what both held after the last sync, so a change, a new file and a deletion can be told apart.
///
/// Nothing is ever lost to a sync: when both sides changed a file, both versions are kept; a change wins over a
/// deletion; and many deletions at once stop the sync (`isMassDeletion`).
public enum CloudSync {
    /// Size and modification date: enough to see that a file wasn't touched, without reading it.
    public struct Stamp: Codable, Equatable, Sendable {
        public var size: Int
        /// Seconds since the reference date.
        public var modified: Double

        public init(size: Int, modified: Date) {
            self.size = size
            self.modified = modified.timeIntervalSinceReferenceDate
        }

        /// The same file: dates may lose their last digits on the way. A wrong "no" only costs reading the file.
        public func matches(_ other: Stamp) -> Bool {
            size == other.size && abs(modified - other.modified) < 0.001
        }
    }

    /// A file as both sides held it after the last sync.
    public struct Base: Codable, Equatable, Sendable {
        public var hash: String
        public var local: Stamp
        public var cloud: Stamp

        public init(hash: String, local: Stamp, cloud: Stamp) {
            self.hash = hash
            self.local = local
            self.cloud = cloud
        }
    }

    /// A file as it is now.
    public struct File: Equatable, Sendable {
        public var hash: String
        public var stamp: Stamp

        public init(hash: String, stamp: Stamp) {
            self.hash = hash
            self.stamp = stamp
        }
    }

    public enum CloudFile: Equatable, Sendable {
        case ready(File)
        /// New or changed in iCloud, but not downloaded yet: the file is left alone until it is.
        case pending
    }

    public enum Action: Equatable, Sendable {
        /// Copy this device's file to iCloud.
        case upload
        /// Copy iCloud's file to this device.
        case download
        case deleteLocal
        case deleteCloud
        /// Changed on both sides: the newer version keeps the name, the older one becomes a copy (`conflictName`).
        case conflict(localIsNewer: Bool)
        /// Both sides are the same: only the record of it is missing or old.
        case remember
        /// Gone on both sides.
        case forget
    }

    /// What to do with one file; nil: nothing.
    public static func action(local: File?, cloud: CloudFile?, base: Base?) -> Action? {
        let remote: File?
        switch cloud {
        case .pending: return nil
        case .ready(let file): remote = file
        case nil: remote = nil
        }
        switch (local, remote) {
        case (nil, nil):
            return base == nil ? nil : .forget
        case (let local?, nil):
            return local.hash == base?.hash ? .deleteLocal : .upload
        case (nil, let remote?):
            return remote.hash == base?.hash ? .deleteCloud : .download
        case (let local?, let remote?):
            if local.hash == remote.hash {
                let isKnown = base.map {
                    $0.hash == local.hash && $0.local.matches(local.stamp) && $0.cloud.matches(remote.stamp)
                } ?? false
                return isKnown ? nil : .remember
            }
            if local.hash == base?.hash { return .download }
            if remote.hash == base?.hash { return .upload }
            return .conflict(localIsNewer: local.stamp.modified >= remote.stamp.modified)
        }
    }

    /// So many entries gone at once (all, or more than half) that something else is wrong: iCloud Drive was emptied or
    /// isn't filled yet, or the app's folder was. Nothing is deleted then.
    public static func isMassDeletion(_ deleted: Int, of total: Int) -> Bool {
        (deleted >= 3 && deleted >= total) || (deleted > 10 && deleted * 2 > total)
    }

    // MARK: - Names

    /// Folders whose files sync; of the peak book folder itself only the entries do.
    public static let folders = ["Photos", "Tracks"]

    /// Whether a file (path relative to the peak book folder) belongs to the synced peak book.
    public static func isSynced(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let name = parts.last, !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") }) else { return false }
        return parts.count == 1 ? isEntry(path) : parts.count == 2 && folders.contains(String(parts[0])) && name.contains(".")
    }

    public static func isEntry(_ path: String) -> Bool {
        !path.contains("/") && path.lowercased().hasSuffix(".md")
    }

    /// Photos and tracks before the entries that link to them.
    public static func order(_ a: String, _ b: String) -> Bool {
        isEntry(a) == isEntry(b) ? a < b : isEntry(b)
    }

    private static let marker = " (conflict "

    /// Name for the older version of a file changed on two devices: "Rigi (conflict 2026-12-23 14.32.05).md". From the
    /// version's own date (UTC), so two devices that keep the same version give it the same name.
    public static func conflictName(for path: String, modified: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: modified)
        func two(_ value: Int?) -> String { (value ?? 0) < 10 ? "0\(value ?? 0)" : "\(value ?? 0)" }
        let date = "\(c.year ?? 0)-\(two(c.month))-\(two(c.day)) \(two(c.hour)).\(two(c.minute)).\(two(c.second))"
        let (stem, ext) = split(path)
        // Of a copy that conflicts again: one date is enough.
        return (original(of: path).map { split($0).stem } ?? stem) + marker + date + ")" + ext
    }

    /// The file a conflict copy belongs to; nil for any other file.
    public static func original(of path: String) -> String? {
        let (stem, ext) = split(path)
        guard stem.hasSuffix(")"), let range = stem.range(of: marker, options: .backwards) else { return nil }
        // "2026-12-23 14.32.05"
        let date = stem[range.upperBound...].dropLast()
        guard date.count == 19, date.allSatisfy({ $0.isNumber || "-. ".contains($0) }) else { return nil }
        return stem[..<range.lowerBound] + ext
    }

    /// "Tracks/Rigi.gpx" → "Tracks/Rigi", ".gpx".
    private static func split(_ path: String) -> (stem: String, ext: String) {
        let nameStart = path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex
        guard let dot = path[nameStart...].lastIndex(of: "."), dot > nameStart else { return (path, "") }
        return (String(path[..<dot]), String(path[dot...]))
    }
}
