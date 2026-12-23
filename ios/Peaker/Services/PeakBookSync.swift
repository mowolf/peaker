import Foundation
import Observation
import PeakerKit
import UIKit

/// iCloud sync of the peak book (B-13 to B-16), with the setting "Sync with iCloud".
///
/// The peak book stays in the app's folder, where everything else reads and writes it, also without a connection. This
/// keeps a copy of it in iCloud Drive › Peaker in line with it, in both directions, by the rules of `CloudSync`; iCloud
/// brings that copy to the other devices. Before the first sync the peak book is backed up, and files deleted on
/// another device are kept for 30 days (`CloudFiles`).
@MainActor
@Observable
final class PeakBookSync {
    enum Status: Equatable {
        case off
        /// Asking iCloud what is there.
        case starting
        case syncing
        case upToDate
        /// Stopped, without deleting anything; off and on again merges both sides.
        case paused(Pause)
        /// No Apple Account, or iCloud Drive is off (for Peaker).
        case unavailable
        case failed(String)
    }

    enum Pause {
        /// Most entries are gone from iCloud Drive, or from this device.
        case missingInCloud, missingHere
        case otherAccount
    }

    private(set) var status = Status.off
    /// Files iCloud is still loading to this device, and still uploading.
    private(set) var downloading = 0
    private(set) var uploading = 0

    /// What both sides held after the last sync.
    private struct Record: Codable {
        /// The Apple Account (an opaque token).
        var account: Data
        var files: [String: CloudSync.Base] = [:]
    }

    @ObservationIgnored private var book: PeakBook?
    @ObservationIgnored private var record: Record?
    @ObservationIgnored private var documents: URL?
    @ObservationIgnored private var query: NSMetadataQuery?
    @ObservationIgnored private var hasGathered = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var starting: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var isWanted = false
    /// Passes in a row that found files changing under them.
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    // MARK: - On and off

    /// Switching off leaves both sides as they are. Switching on again merges them like the first time.
    func setOn(_ on: Bool, book: PeakBook) {
        guard on != (self.book != nil) else { return }
        if on {
            self.book = book
            start()
        } else {
            stop()
            self.book = nil
            status = .off
            try? FileManager.default.removeItem(at: Self.recordFile)
        }
    }

    private func start() {
        guard let book else { return }
        status = .starting
        observe(.NSUbiquityIdentityDidChange, of: nil) { sync in
            sync.stop()
            sync.start()
        }
        starting = Task {
            let documents = await CloudFiles.documents()
            guard !Task.isCancelled else { return }
            guard let documents, let token = FileManager.default.ubiquityIdentityToken,
                  let account = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
            else {
                status = .unavailable
                return
            }
            if let known = Self.loadRecord() {
                guard known.account == account else {
                    status = .paused(.otherAccount)
                    return
                }
                record = known
            } else {
                do {
                    try await CloudFiles.backUp(book.folder)
                } catch {
                    if !Task.isCancelled { status = .failed(error.localizedDescription) }
                    return
                }
                guard !Task.isCancelled else { return }
                record = Record(account: account)
            }
            self.documents = documents
            startQuery()
            await CloudFiles.removeOldDeleted(in: book.folder)
        }
    }

    private func stop() {
        starting?.cancel()
        running?.cancel()
        (starting, running) = (nil, nil)
        query?.stop()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        (query, observers, documents, record) = (nil, [], nil, nil)
        (hasGathered, isWanted, retries, downloading, uploading) = (false, false, 0, 0, 0)
        endBackgroundTask()
    }

    private func startQuery() {
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)
        query.notificationBatchingInterval = 1
        observe(.NSMetadataQueryDidFinishGathering, of: query) { sync in
            sync.hasGathered = true
            sync.request()
        }
        observe(.NSMetadataQueryDidUpdate, of: query) { $0.request() }
        self.query = query
        query.start()
    }

    private func observe(_ name: Notification.Name, of object: Any?, _ action: @escaping @MainActor (PeakBookSync) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        })
    }

    // MARK: - Syncing

    /// Sync soon: the peak book or iCloud Drive changed, or the app came to the front.
    func request() {
        guard hasGathered else { return }
        if case .paused = status { return }
        isWanted = true
        guard running == nil else { return }
        // Goes on for a moment when the app is left right after a change.
        beginBackgroundTask()
        running = Task {
            while isWanted, !Task.isCancelled {
                isWanted = false
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                await pass()
            }
            // Stopped meanwhile: a new run may have begun.
            guard !Task.isCancelled else { return }
            running = nil
            endBackgroundTask()
        }
    }

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Peak book sync") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// One comparison of both sides, and what follows from it.
    private func pass() async {
        guard let book, let documents, let bases = record?.files else { return }
        let folder = book.folder
        let listing = listed(in: documents)
        do {
            var changedHere = try await CloudFiles.keepConflictVersions(of: listing.files, documents: documents, folder: folder)
            let scan = try await CloudFiles.scan(folder: folder, documents: documents, bases: bases, listed: listing.files)
            guard !Task.isCancelled else { return }
            let steps = Self.steps(scan, bases: bases)
            if let pause = Self.reasonToPause(steps, bases: bases) {
                status = .paused(pause)
                return
            }
            if steps.contains(where: { $0.action != .remember && $0.action != .forget }) { status = .syncing }

            var failure: (any Error)?
            var skipped = false
            for (index, step) in steps.enumerated() {
                do {
                    let done = try await perform(step, folder: folder, documents: documents)
                    guard !Task.isCancelled else { return }
                    if done.changedHere { changedHere = true }
                    if done.skipped { skipped = true }
                } catch {
                    guard !Task.isCancelled else { return }
                    failure = error
                }
                if index % 25 == 24 { saveRecord() }
            }
            if !steps.isEmpty { saveRecord() }
            if changedHere { await book.reloadAfterSync() }
            guard !Task.isCancelled else { return }

            downloading = scan.waiting
            uploading = listing.uploading
            if let message = failure?.localizedDescription ?? listing.failure {
                status = .failed(message)
            } else {
                status = .upToDate
            }
            retries = skipped ? retries + 1 : 0
            if skipped, retries < 5 { isWanted = true }
        } catch {
            if !Task.isCancelled { status = .failed(error.localizedDescription) }
        }
    }

    private struct Step {
        var path: String
        var action: CloudSync.Action
        var local: CloudSync.File?
        var cloud: CloudSync.File?
    }

    private static func steps(_ scan: CloudFiles.Scan, bases: [String: CloudSync.Base]) -> [Step] {
        Set(scan.local.keys).union(scan.cloud.keys).union(bases.keys)
            .subtracting(scan.blocked)
            .sorted(by: CloudSync.order)
            .compactMap { path in
                let local = scan.local[path], cloud = scan.cloud[path]
                guard let action = CloudSync.action(local: local, cloud: cloud, base: bases[path]) else { return nil }
                var remote: CloudSync.File?
                if case .ready(let file) = cloud { remote = file }
                return Step(path: path, action: action, local: local, cloud: remote)
            }
    }

    private static func reasonToPause(_ steps: [Step], bases: [String: CloudSync.Base]) -> Pause? {
        let total = bases.keys.count(where: CloudSync.isEntry)
        func isMass(_ action: CloudSync.Action) -> Bool {
            CloudSync.isMassDeletion(steps.count(where: { $0.action == action && CloudSync.isEntry($0.path) }), of: total)
        }
        if isMass(.deleteLocal) { return .missingInCloud }
        if isMass(.deleteCloud) { return .missingHere }
        return nil
    }

    /// Files of the peak book are only written here on the main thread, like all its changes: nothing can get between
    /// the check that a file is as scanned and replacing it.
    private func perform(_ step: Step, folder: URL, documents: URL) async throws -> (changedHere: Bool, skipped: Bool) {
        let path = step.path
        switch (step.action, step.local, step.cloud) {
        case (.upload, let local?, let cloud):
            return (false, !(try await upload(path, local, replacing: cloud, folder: folder, documents: documents)))

        case (.download, let local, let cloud?):
            guard let data = try await CloudFiles.contents(path, in: documents, expected: cloud), !Task.isCancelled,
                  try replace(path, with: data, cloud, expected: local, in: folder) else { return (false, true) }
            return (true, false)

        case (.deleteLocal, let local?, _):
            guard isUnchanged(path, local, in: folder) else { return (false, true) }
            try CloudFiles.moveToDeleted(path, in: folder)
            record?.files[path] = nil
            return (true, false)

        case (.deleteCloud, _, let cloud?):
            // Put back meanwhile: the next pass uploads it.
            guard isUnchanged(path, nil, in: folder),
                  try await CloudFiles.delete(path, in: documents, expected: cloud) else { return (false, true) }
            guard !Task.isCancelled else { return (false, false) }
            record?.files[path] = nil
            return (false, false)

        case (.conflict(let localIsNewer), let local?, let cloud?):
            guard let data = try await CloudFiles.contents(path, in: documents, expected: cloud), !Task.isCancelled,
                  isUnchanged(path, local, in: folder) else { return (false, true) }
            if localIsNewer {
                try CloudFiles.writeConflictCopy(data, of: path, modified: cloud.stamp, in: folder)
                _ = try await upload(path, local, replacing: cloud, folder: folder, documents: documents)
            } else {
                let mine = try Data(contentsOf: folder.appendingPathComponent(path))
                try CloudFiles.writeConflictCopy(mine, of: path, modified: local.stamp, in: folder)
                _ = try replace(path, with: data, cloud, expected: local, in: folder)
            }
            return (true, true)  // once more, for the copy

        case (.remember, let local?, let cloud?):
            record?.files[path] = .init(hash: local.hash, local: local.stamp, cloud: cloud.stamp)
            return (false, false)

        default:
            record?.files[path] = nil
            return (false, false)
        }
    }

    private func upload(_ path: String, _ local: CloudSync.File, replacing cloud: CloudSync.File?, folder: URL,
                        documents: URL) async throws -> Bool {
        guard let base = try await CloudFiles.upload(path, from: folder, to: documents, local: local, replacing: cloud),
              !Task.isCancelled else { return false }
        record?.files[path] = base
        return true
    }

    /// Write iCloud's version into the peak book folder, if the file there is still `expected`.
    private func replace(_ path: String, with data: Data, _ cloud: CloudSync.File, expected: CloudSync.File?,
                         in folder: URL) throws -> Bool {
        guard isUnchanged(path, expected, in: folder) else { return false }
        let url = folder.appendingPathComponent(path)
        try CloudFiles.write(data, to: url, modified: cloud.stamp)
        guard let stamp = CloudFiles.stamp(url) else { return false }
        record?.files[path] = .init(hash: cloud.hash, local: stamp, cloud: cloud.stamp)
        return true
    }

    private func isUnchanged(_ path: String, _ file: CloudSync.File?, in folder: URL) -> Bool {
        let now = CloudFiles.stamp(folder.appendingPathComponent(path))
        guard let now, let file else { return now == nil && file == nil }
        return now.matches(file.stamp)
    }

    // MARK: - iCloud's index

    private func listed(in documents: URL) -> (files: [CloudFiles.Listed], uploading: Int, failure: String?) {
        guard let query else { return ([], 0, nil) }
        query.disableUpdates()
        defer { query.enableUpdates() }
        var files: [CloudFiles.Listed] = []
        var uploading = 0
        var failure: String?
        for case let item as NSMetadataItem in query.results {
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  let path = CloudFiles.relativePath(of: url, in: documents), CloudSync.isSynced(path) else { continue }
            var stamp: CloudSync.Stamp?
            if let size = item.value(forAttribute: NSMetadataItemFSSizeKey) as? Int,
               let modified = item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date {
                stamp = .init(size: size, modified: modified)
            }
            let hasConflicts = item.value(forAttribute: NSMetadataUbiquitousItemHasUnresolvedConflictsKey) as? Bool ?? false
            files.append(.init(path: path, stamp: stamp, hasConflicts: hasConflicts))
            if item.value(forAttribute: NSMetadataUbiquitousItemIsUploadedKey) as? Bool == false { uploading += 1 }
            // iCloud storage is full, for example.
            if let error = item.value(forAttribute: NSMetadataUbiquitousItemUploadingErrorKey) as? NSError {
                failure = error.localizedDescription
            }
        }
        return (files, uploading, failure)
    }

    // MARK: - Record

    private static let recordFile = URL.applicationSupportDirectory.appendingPathComponent("PeakBookSync.json")

    private static func loadRecord() -> Record? {
        guard let data = try? Data(contentsOf: recordFile) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    /// Not in device backups: on a restored iPhone, with iCloud Drive not filled yet, an old record would make files look
    /// deleted. Without one both sides are merged.
    private func saveRecord() {
        guard let record, let data = try? JSONEncoder().encode(record) else { return }
        var url = Self.recordFile
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
