import Foundation
import os
import PeakerKit
import Photos
import UIKit

/// Photos that entries link to in the photo library instead of holding a copy (`EntryPhotos.LibraryPhoto`): nothing is
/// stored twice, and one that is only in iCloud is loaded, at the size needed, when it is looked at.
enum LibraryPhotos {
    /// Link paths for photos by their identifiers on this device. By iCloud identifier where there is one: it leads to
    /// the photo on the user's other devices too.
    @concurrent
    static func paths(for ids: [String]) async -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        let cloud = PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: ids)
        var paths: [String: String] = [:]
        for id in ids {
            if case .success(let found)? = cloud[id], !found.stringValue.isEmpty {
                paths[id] = EntryPhotos.LibraryPhoto.cloud(found.stringValue).path
            } else {
                paths[id] = EntryPhotos.LibraryPhoto.local(id).path
            }
        }
        return paths
    }

    /// The photo, at most `maxPixels` on the long side; nil if it was deleted, Peaker may not see it, or it is in
    /// iCloud and there is no connection. Cancelling the task stops the download.
    @concurrent
    static func image(_ photo: EntryPhotos.LibraryPhoto, maxPixels: Int) async -> UIImage? {
        guard await isAllowed(), !Task.isCancelled, let id = localIdentifier(of: photo) else { return nil }
        let request = ImageRequest()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { request.start(id: id, maxPixels: maxPixels, continuation: $0) }
        } onCancel: {
            request.cancel()
        }
    }

    /// Those of `photos` that are in the library, as far as Peaker may see it. Doesn't ask for access.
    @concurrent
    static func existing(_ photos: [EntryPhotos.LibraryPhoto]) async -> [EntryPhotos.LibraryPhoto] {
        let ids = photos.map { localIdentifier(of: $0) }
        let there = await visible(ids.compactMap(\.self))
        return zip(photos, ids).filter { _, id in id.map(there.contains) ?? false }.map(\.0)
    }

    /// Those of the identifiers (on this device) whose photos Peaker may see. Doesn't ask for access.
    @concurrent
    static func visible(_ ids: [String]) async -> Set<String> {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard !ids.isEmpty, status == .authorized || status == .limited else { return [] }
        var found = Set<String>()
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
            found.insert(asset.localIdentifier)
        }
        return found
    }

    /// Asks the first time: the entries may come from another device.
    private static func isAllowed() async -> Bool {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        return status == .authorized || status == .limited
    }

    /// Identifiers on this device by iCloud identifier, once looked up.
    private static let known = OSAllocatedUnfairLock(initialState: [String: String]())

    private static func localIdentifier(of photo: EntryPhotos.LibraryPhoto) -> String? {
        switch photo {
        case .local(let id): return id
        case .cloud(let id):
            if let found = known.withLock({ $0[id] }) { return found }
            let cloud = PHCloudIdentifier(stringValue: id)
            guard case .success(let found)? = PHPhotoLibrary.shared().localIdentifierMappings(for: [cloud])[cloud] else {
                return nil
            }
            known.withLock { $0[id] = found }
            return found
        }
    }
}

/// One request to the photo library that can be cancelled; its continuation is resumed exactly once.
private final class ImageRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UIImage?, Never>?
    private var requestID: PHImageRequestID?
    private var isCancelled = false

    func start(id: String, maxPixels: Int, continuation: CheckedContinuation<UIImage?, Never>) {
        let starts = lock.withLock { () -> Bool in
            if !isCancelled { self.continuation = continuation }
            return !isCancelled
        }
        guard starts else {
            continuation.resume(returning: nil)
            return
        }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            finish(nil)
            return
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat  // exactly one result
        options.resizeMode = .fast
        let request = PHImageManager.default().requestImage(
            for: asset, targetSize: CGSize(width: maxPixels, height: maxPixels), contentMode: .aspectFit,
            options: options) { @Sendable [self] image, _ in finish(image) }
        let wasCancelled = lock.withLock { () -> Bool in
            requestID = request
            return isCancelled
        }
        if wasCancelled { PHImageManager.default().cancelImageRequest(request) }
    }

    func cancel() {
        let request = lock.withLock { () -> PHImageRequestID? in
            isCancelled = true
            return requestID
        }
        if let request { PHImageManager.default().cancelImageRequest(request) }
        finish(nil)  // a cancelled request may not answer
    }

    private func finish(_ image: UIImage?) {
        let waiting = lock.withLock { () -> CheckedContinuation<UIImage?, Never>? in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: image)
    }
}
