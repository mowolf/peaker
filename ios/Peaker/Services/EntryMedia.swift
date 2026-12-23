import CryptoKit
import Foundation
import ImageIO
import PeakerKit
import UIKit
import UniformTypeIdentifiers

/// Loads what an entry's page shows from its files: photo thumbnails, photos full size and track statistics.
///
/// On a few threads of its own at user-initiated priority, not on Swift's shared task pool: the map's terrain builds
/// fill that pool on all cores for seconds at a time, and the thumbnails and elevation profiles queued behind them
/// (at a lower priority) showed a spinner for as long as the map kept building. The newest request goes first (what
/// is on screen now), requests of views that went away are dropped, and results are cached: thumbnails in memory and
/// on disk (Caches), so a page seen before shows its photos at once, even after a relaunch; track statistics in
/// memory. Keys include the file's size and modification date, so a file replaced in the Files app is read again.
enum EntryMedia {
    private static let queue = WorkQueue(label: "Peaker.EntryMedia", width: 3)
    nonisolated(unsafe) private static let thumbnails: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 120 << 20  // bytes of decoded pixels
        return cache
    }()
    nonisolated(unsafe) private static let stats: NSCache<NSString, StatsBox> = {
        let cache = NSCache<NSString, StatsBox>()
        cache.countLimit = 100
        return cache
    }()

    private final class StatsBox {
        let stats: TrackStats
        init(_ stats: TrackStats) { self.stats = stats }
    }

    // MARK: Photos

    /// A thumbnail at most `maxPixels` on the long side; nil if the file is missing or not an image (or the photo
    /// library can't give the photo).
    static func thumbnail(of url: URL, maxPixels: Int) async -> UIImage? {
        if let photo = EntryPhotos.LibraryPhoto(url: url) { return await thumbnail(of: photo, maxPixels: maxPixels) }
        guard let key = key(url, extra: "\(maxPixels)") else { return nil }
        if let cached = thumbnails.object(forKey: key as NSString) { return cached }
        let image = await queue.perform { () -> UIImage? in
            let file = ThumbnailFiles.file(for: key)
            if let stored = ThumbnailFiles.read(file) { return UIImage(cgImage: stored) }
            guard let made = PhotoEncoder.thumbnail(of: url, maxPixels: maxPixels) else { return nil }
            ThumbnailFiles.write(made, to: file)
            return UIImage(cgImage: made)
        }
        if let image, let cg = image.cgImage {
            thumbnails.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
        }
        return image
    }

    /// The same for a photo in the photo library: once loaded it shows without a connection too.
    private static func thumbnail(of photo: EntryPhotos.LibraryPhoto, maxPixels: Int) async -> UIImage? {
        let key = "\(photo.path)|\(maxPixels)"
        if let cached = thumbnails.object(forKey: key as NSString) { return cached }
        let file = ThumbnailFiles.file(for: key)
        var image = await queue.perform { ThumbnailFiles.read(file).map { UIImage(cgImage: $0) } }
        if image == nil {
            let copy = OfflinePhotos.file(for: photo)
            image = await queue.perform { PhotoEncoder.thumbnail(of: copy, maxPixels: maxPixels).map { UIImage(cgImage: $0) } }
            if image == nil { image = await LibraryPhotos.image(photo, maxPixels: maxPixels) }
            // Without its orientation the pixels alone would come back turned.
            if let made = image?.cgImage, image?.imageOrientation == .up {
                _ = await queue.perform { () -> Bool? in
                    ThumbnailFiles.write(made, to: file)
                    return true
                }
            }
        }
        if let image, let cg = image.cgImage {
            thumbnails.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
        }
        return image
    }

    /// The photo at screen size, for the full-screen viewer (not cached: a few tens of MB each).
    static func photo(_ url: URL) async -> UIImage? {
        let photo = EntryPhotos.LibraryPhoto(url: url)
        let file = photo.map(OfflinePhotos.file(for:)) ?? url
        let image = await queue.perform {
            PhotoEncoder.thumbnail(of: file, maxPixels: PhotoEncoder.maxPixels).map { UIImage(cgImage: $0) }
        }
        guard image == nil, let photo else { return image }
        return await LibraryPhotos.image(photo, maxPixels: PhotoEncoder.maxPixels)
    }

    // MARK: Tracks

    /// Statistics and elevation profile of a track file; nil if it is missing or can't be read.
    static func trackStats(_ url: URL) async -> TrackStats? {
        guard let key = key(url, extra: "stats") else { return nil }
        if let cached = stats.object(forKey: key as NSString) { return cached.stats }
        let loaded = await queue.perform { () -> TrackStats? in
            guard let data = try? Data(contentsOf: url), let track = try? ActivityFile.parse(data) else { return nil }
            return TrackStats(track)
        }
        if let loaded { stats.setObject(StatsBox(loaded), forKey: key as NSString) }
        return loaded
    }

    // MARK: Keys

    /// "<path>|<size>|<modified>|<extra>"; nil when the file isn't there. The path relative to the home folder:
    /// the app's container path changes with every update, the disk cache shouldn't.
    private static func key(_ url: URL, extra: String) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize
        else { return nil }
        var path = url.standardizedFileURL.path
        let home = NSHomeDirectory()
        if path.hasPrefix(home) { path = "~" + path.dropFirst(home.count) }
        let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(path)|\(size)|\(modified)|\(extra)"
    }
}

/// Thumbnails on disk, in Caches (the system may clear it; they are made again then).
private enum ThumbnailFiles {
    static let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Thumbnails", isDirectory: true)

    static func file(for key: String) -> URL {
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash + ".jpg")
    }

    /// Decoded here, on the loader's thread, not when first drawn on the main thread.
    static func read(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    static func write(_ image: CGImage, to file: URL) {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? (data as Data).write(to: file, options: .atomic)
    }
}

/// Runs blocking work (file reads, decoding) on up to `width` threads of its own, newest request first. A request
/// whose task is cancelled before its turn is dropped (it returns nil).
final class WorkQueue: @unchecked Sendable {
    private final class Job: @unchecked Sendable {
        /// Set before the job is queued; called once, with whether it was dropped.
        var run: (@Sendable (_ dropped: Bool) -> Void)?
    }

    private let lock = NSLock()
    private var waiting: [Job] = []
    private var running = 0
    private let width: Int
    private let queue: DispatchQueue

    init(label: String, width: Int, qos: DispatchQoS = .userInitiated) {
        self.width = width
        queue = DispatchQueue(label: label, qos: qos, attributes: .concurrent)
    }

    func perform<T: Sendable>(_ work: @escaping @Sendable () -> T?) async -> T? {
        let job = Job()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
                job.run = { dropped in continuation.resume(returning: dropped ? nil : work()) }
                if Task.isCancelled {
                    job.run?(true)
                } else {
                    enqueue(job)
                }
            }
        } onCancel: {
            drop(job)
        }
    }

    private func enqueue(_ job: Job) {
        lock.withLock { waiting.append(job) }
        startWaiting()
    }

    /// Cancelled while waiting: out of the queue, answered at once.
    private func drop(_ job: Job) {
        let removed = lock.withLock { () -> Bool in
            guard let index = waiting.firstIndex(where: { $0 === job }) else { return false }
            waiting.remove(at: index)
            return true
        }
        if removed { job.run?(true) }
    }

    private func startWaiting() {
        while let job = lock.withLock({ () -> Job? in
            guard running < width, let job = waiting.popLast() else { return nil }
            running += 1
            return job
        }) {
            queue.async {
                job.run?(false)
                self.lock.withLock { self.running -= 1 }
                self.startWaiting()
            }
        }
    }
}
