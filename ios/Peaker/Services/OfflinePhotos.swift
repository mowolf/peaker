import CryptoKit
import Foundation
import Observation
import PeakerKit
import UIKit

/// Copies of the library photos that entries link to, with the setting "Load iCloud photos into Peaker": they show
/// without a connection, and stay when the photo is deleted from the library. The entries keep their links; a copy is
/// found by its link. Loaded one after another while Peaker is open. With the setting off the copies go again, except
/// where the photo is no longer in the library: that copy is the only one left.
@MainActor
@Observable
final class OfflinePhotos {
    /// Linked photos in all entries, and how many of them have a copy.
    private(set) var total = 0
    private(set) var stored = 0
    /// Not loaded in the last run: deleted, not shared with Peaker, or the connection failed.
    private(set) var failed = 0
    private(set) var isLoading = false
    /// Stopped: the iPhone is nearly full.
    private(set) var isFull = false

    @ObservationIgnored private var task: Task<Void, Never>?

    /// Leave this much of the iPhone's storage free.
    nonisolated private static let reserve: Int64 = 1_000_000_000

    nonisolated private static let folder = URL.applicationSupportDirectory
        .appendingPathComponent("LibraryPhotos", isDirectory: true)

    nonisolated static func file(for photo: EntryPhotos.LibraryPhoto) -> URL {
        let hash = SHA256.hash(data: Data(photo.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(hash + ".heic")
    }

    /// Bring the copies in line with the entries and the setting. Call when any of them, or the connection, changes:
    /// a run under way stops and the new one goes on where it was.
    /// - Parameter canLoad: the connection may be used for downloads.
    func update(book: PeakBook, keepsCopies: Bool, canLoad: Bool) {
        guard book.isLoaded else { return }
        let texts = book.entries.map(\.entry.body)
        // Only with every entry read is a copy without a link known to be unused.
        let isComplete = book.unreadable.isEmpty && !texts.isEmpty
        let previous = task
        previous?.cancel()
        task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let photos = await Self.linked(in: texts)
            if isComplete { await Self.removeUnused(keeping: photos) }
            if keepsCopies {
                await load(photos, canLoad: canLoad)
            } else {
                await Self.removeCopies(of: photos)
                (total, stored, failed, isFull) = (photos.count, 0, 0, false)
            }
        }
    }

    private func load(_ photos: [EntryPhotos.LibraryPhoto], canLoad: Bool) async {
        let missing = await Self.withoutCopy(photos)
        guard !Task.isCancelled else { return }
        (total, stored, failed, isFull) = (photos.count, photos.count - missing.count, 0, false)
        guard canLoad, !missing.isEmpty else { return }
        isLoading = true
        defer { isLoading = false }
        for photo in missing {
            guard await Self.hasRoom() else {
                isFull = true
                return
            }
            let done = await Self.store(photo)
            guard !Task.isCancelled else { return }
            if done { stored += 1 } else { failed += 1 }
        }
    }

    // MARK: - Files (off the main thread)

    @concurrent
    private static func linked(in texts: [String]) async -> [EntryPhotos.LibraryPhoto] {
        var seen = Set<EntryPhotos.LibraryPhoto>()
        return texts.flatMap(EntryPhotos.paths(in:)).compactMap { EntryPhotos.LibraryPhoto(path: $0) }
            .filter { seen.insert($0).inserted }
    }

    @concurrent
    private static func withoutCopy(_ photos: [EntryPhotos.LibraryPhoto]) async -> [EntryPhotos.LibraryPhoto] {
        photos.filter { !FileManager.default.fileExists(atPath: file(for: $0).path) }
    }

    @concurrent
    private static func hasRoom() async -> Bool {
        let values = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return (values?.volumeAvailableCapacityForImportantUsage ?? .max) > reserve
    }

    /// At the size of the photos copied into the peak book; without a place, as they are by default.
    @concurrent
    private static func store(_ photo: EntryPhotos.LibraryPhoto) async -> Bool {
        guard let image = await LibraryPhotos.image(photo, maxPixels: PhotoEncoder.maxPixels), !Task.isCancelled,
              let data = image.heicData() ?? image.jpegData(compressionQuality: PhotoEncoder.quality) else { return false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file(for: photo), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Remove the copies of photos that are still in the library.
    @concurrent
    private static func removeCopies(of photos: [EntryPhotos.LibraryPhoto]) async {
        let copied = photos.filter { FileManager.default.fileExists(atPath: file(for: $0).path) }
        guard !copied.isEmpty else { return }
        for photo in await LibraryPhotos.existing(copied) {
            guard !Task.isCancelled else { return }
            try? FileManager.default.removeItem(at: file(for: photo))
        }
    }

    /// Remove copies that no entry links to any more.
    @concurrent
    private static func removeUnused(keeping photos: [EntryPhotos.LibraryPhoto]) async {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path), !names.isEmpty else { return }
        let used = Set(photos.map { file(for: $0).lastPathComponent })
        for name in names where !used.contains(name) {
            guard !Task.isCancelled else { return }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
