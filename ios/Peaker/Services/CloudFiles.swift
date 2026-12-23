import CryptoKit
import Foundation
import PeakerKit

/// File access for the peak book's sync (`PeakBookSync`), off the main thread: the peak book folder is read directly,
/// iCloud Drive's through `NSFileCoordinator`.
nonisolated enum CloudFiles {
    static let container = "iCloud.com.moritzwolf.peaker"

    /// iCloud Drive › Peaker; nil when iCloud Drive is off for Peaker or no account is signed in. (May block.)
    @concurrent
    static func documents() async -> URL? {
        guard let url = FileManager.default.url(forUbiquityContainerIdentifier: container)?
            .appendingPathComponent("Documents", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A file as iCloud's own index lists it, also before anything of it is on this device.
    struct Listed: Sendable {
        var path: String
        var stamp: CloudSync.Stamp?
        var hasConflicts: Bool
    }

    struct Scan: Sendable {
        var local: [String: CloudSync.File] = [:]
        var cloud: [String: CloudSync.CloudFile] = [:]
        /// Couldn't be read just now: left alone.
        var blocked: Set<String> = []
        /// Being downloaded by iCloud.
        var waiting = 0
    }

    // MARK: - Looking

    /// Both sides as they are. Files with the stamps of the last sync aren't read. New or changed ones in iCloud that
    /// aren't on this device yet are requested. Throws when a folder can't be listed: that must not look like
    /// deleted files.
    @concurrent
    static func scan(folder: URL, documents: URL, bases: [String: CloudSync.Base], listed: [Listed]) async throws -> Scan {
        var scan = Scan()
        for path in try paths(in: folder) {
            let url = folder.appendingPathComponent(path)
            guard let stamp = stamp(url) else {
                scan.blocked.insert(path)
                continue
            }
            if let base = bases[path], base.local.matches(stamp) {
                scan.local[path] = .init(hash: base.hash, stamp: stamp)
            } else if let data = try? Data(contentsOf: url) {
                scan.local[path] = .init(hash: hash(data), stamp: stamp)
            } else {
                scan.blocked.insert(path)
            }
        }

        func request(_ path: String) {
            scan.cloud[path] = .pending
            scan.waiting += 1
            try? FileManager.default.startDownloadingUbiquitousItem(at: documents.appendingPathComponent(path))
        }
        for path in try paths(in: documents) {
            let url = documents.appendingPathComponent(path)
            guard let stamp = stamp(url) else {
                scan.blocked.insert(path)
                continue
            }
            let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
            if status == .downloaded {
                request(path)  // there is a newer version
            } else if let base = bases[path], base.cloud.matches(stamp) {
                scan.cloud[path] = .ready(.init(hash: base.hash, stamp: stamp))
            } else if status == .notDownloaded {
                request(path)
            } else if let file = try? read(url) {
                scan.cloud[path] = .ready(.init(hash: hash(file.data), stamp: file.stamp))
            } else {
                scan.blocked.insert(path)
            }
        }
        for item in listed where scan.cloud[item.path] == nil && !scan.blocked.contains(item.path) {
            if let base = bases[item.path], let stamp = item.stamp, base.cloud.matches(stamp) {
                scan.cloud[item.path] = .ready(.init(hash: base.hash, stamp: stamp))
            } else {
                request(item.path)
            }
        }
        return scan
    }

    /// The synced files in a folder, relative to it. A missing subfolder is an empty one; the folder itself must be there.
    private static func paths(in folder: URL) throws -> [String] {
        let fm = FileManager.default
        var paths = try fm.contentsOfDirectory(atPath: folder.path)
        for name in CloudSync.folders {
            let sub = folder.appendingPathComponent(name, isDirectory: true)
            guard paths.contains(name) else { continue }
            paths += try fm.contentsOfDirectory(atPath: sub.path).map { "\(name)/\($0)" }
        }
        return paths.filter(CloudSync.isSynced)
    }

    static func stamp(_ url: URL) -> CloudSync.Stamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? Int, let modified = attributes[.modificationDate] as? Date else { return nil }
        return .init(size: size, modified: modified)
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Path relative to the folder ("/private/var" and "/var" are the same place).
    static func relativePath(of url: URL, in folder: URL) -> String? {
        func plain(_ url: URL) -> String {
            let path = url.standardizedFileURL.path
            return path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        }
        let path = plain(url), base = plain(folder) + "/"
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }

    // MARK: - Copying

    /// Copy a file of the peak book to iCloud. Nil when either file isn't as scanned any more (the next pass sees it).
    @concurrent
    static func upload(_ path: String, from folder: URL, to documents: URL, local: CloudSync.File,
                       replacing old: CloudSync.File?) async throws -> CloudSync.Base? {
        let source = folder.appendingPathComponent(path)
        let data = try Data(contentsOf: source)
        guard hash(data) == local.hash else { return nil }
        return try coordinate(writing: documents.appendingPathComponent(path), options: .forReplacing) { target in
            guard isUnchanged(target, old) else { return nil }
            try write(data, to: target, modified: local.stamp)
            guard let stamp = stamp(target) else { return nil }
            return .init(hash: local.hash, local: local.stamp, cloud: stamp)
        }
    }

    /// A file's contents from iCloud; nil when it isn't as scanned any more.
    @concurrent
    static func contents(_ path: String, in documents: URL, expected: CloudSync.File) async throws -> Data? {
        let file = try read(documents.appendingPathComponent(path))
        return hash(file.data) == expected.hash ? file.data : nil
    }

    /// Delete a file from iCloud; false when it isn't as scanned any more.
    @concurrent
    static func delete(_ path: String, in documents: URL, expected: CloudSync.File) async throws -> Bool {
        try coordinate(writing: documents.appendingPathComponent(path), options: .forDeleting) { url in
            guard isUnchanged(url, expected) else { return false }
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return true
        }
    }

    static func write(_ data: Data, to url: URL, modified: CloudSync.Stamp) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        // The date of the change, not of the sync: the peak book sorts by it.
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceReferenceDate: modified.modified)],
                              ofItemAtPath: url.path)
    }

    /// Still as scanned, or not on this device at all (iCloud listed it, but it was never downloaded).
    private static func isUnchanged(_ url: URL, _ file: CloudSync.File?) -> Bool {
        guard let now = stamp(url) else { return true }
        return file?.stamp.matches(now) ?? false
    }

    /// Store a version of `path` under its conflict name, unless it is there already.
    static func writeConflictCopy(_ data: Data, of path: String, modified: CloudSync.Stamp, in folder: URL) throws {
        var modified = modified
        while true {
            let date = Date(timeIntervalSinceReferenceDate: modified.modified)
            let url = folder.appendingPathComponent(CloudSync.conflictName(for: path, modified: date))
            guard FileManager.default.fileExists(atPath: url.path) else {
                return try write(data, to: url, modified: modified)
            }
            if (try? Data(contentsOf: url)) == data { return }
            modified.modified += 1
        }
    }

    /// Versions that iCloud itself found in conflict (two devices uploaded the same file): each becomes a copy in the
    /// peak book folder. Returns whether there were any.
    @concurrent
    static func keepConflictVersions(of listed: [Listed], documents: URL, folder: URL) async throws -> Bool {
        var found = false
        for item in listed where item.hasConflicts {
            let url = documents.appendingPathComponent(item.path)
            guard let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url), !versions.isEmpty,
                  let current = try? read(url) else { continue }
            for version in versions {
                let data = try read(version.url).data
                if data != current.data {
                    let modified = CloudSync.Stamp(size: data.count, modified: version.modificationDate ?? Date())
                    try writeConflictCopy(data, of: item.path, modified: modified, in: folder)
                    found = true
                }
                version.isResolved = true
            }
            try NSFileVersion.removeOtherVersionsOfItem(at: url)
        }
        return found
    }

    // MARK: - Backups

    /// Kept in the peak book folder (Files › On My iPhone › Peaker › Backups), never synced.
    private static let backups = "Backups"

    /// A copy of the whole peak book before its first sync. (Copies on the same volume take no extra space.)
    @concurrent
    static func backUp(_ folder: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let names = try fm.contentsOfDirectory(atPath: folder.path)
            .filter { CloudSync.isEntry($0) || CloudSync.folders.contains($0) }
        guard names.contains(where: CloudSync.isEntry) else { return }
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let target = folder.appendingPathComponent(backups, isDirectory: true)
            .appendingPathComponent("Before iCloud \(time.string(from: Date()))", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        for name in names {
            try fm.copyItem(at: folder.appendingPathComponent(name), to: target.appendingPathComponent(name))
        }
    }

    /// Where files go that were deleted on another device, for 30 days.
    private static func deletedFolder(in folder: URL) -> URL {
        folder.appendingPathComponent(backups, isDirectory: true)
            .appendingPathComponent("Deleted on another device", isDirectory: true)
    }

    static func moveToDeleted(_ path: String, in folder: URL) throws {
        let fm = FileManager.default
        let deleted = deletedFolder(in: folder)
        try fm.createDirectory(at: deleted, withIntermediateDirectories: true)
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let target = deleted.appendingPathComponent(name)
        // The same name deleted before: the later one stays.
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: folder.appendingPathComponent(path), to: target)
    }

    @concurrent
    static func removeOldDeleted(in folder: URL) async {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: deletedFolder(in: folder),
                                                includingPropertiesForKeys: [.addedToDirectoryDateKey])) ?? []
        let limit = Date(timeIntervalSinceNow: -30 * 24 * 3600)
        for url in urls {
            guard let added = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate,
                  added < limit else { continue }
            try? fm.removeItem(at: url)
        }
    }

    // MARK: - Coordination

    private static func read(_ url: URL) throws -> (data: Data, stamp: CloudSync.Stamp) {
        var failure: NSError?
        var result: Result<(data: Data, stamp: CloudSync.Stamp), any Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &failure) { url in
            result = Result {
                let data = try Data(contentsOf: url)
                guard let stamp = stamp(url) else { throw CocoaError(.fileReadUnknown) }
                return (data, stamp)
            }
        }
        if let failure { throw failure }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    private static func coordinate<T>(writing url: URL, options: NSFileCoordinator.WritingOptions,
                                      _ body: (URL) throws -> T) throws -> T {
        var failure: NSError?
        var result: Result<T, any Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &failure) { url in
            result = Result { try body(url) }
        }
        if let failure { throw failure }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }
}
