import CoreLocation
import Foundation
import PeakerKit
import Photos

/// The photo library as a source of past climbs (RV-12, H-16). Finding them reads each photo's place, date and height
/// from the library's index; pictures are only loaded for the small previews and for the climbs the user imports.
enum PhotoHistory {
    struct NoAccess: LocalizedError {
        var errorDescription: String? {
            String(localized: "Peaker may not see your photos: Settings › Apps › Peaker › Photos.")
        }
    }

    struct Result: Sendable {
        var outings: [SummitPhotos.Outing] = []
        /// Places with many photos taken there day and night, left out.
        var homes = 0
        /// Outings whose summits were all in an earlier review.
        var skipped = 0
        /// Photos in the library (those Peaker may see).
        var photos = 0
    }

    /// Photos attached to one entry, at most.
    static let photosPerEntry = 5

    /// Ask for access (the first time). True if the user shared only some photos.
    static func authorize() async throws -> Bool {
        switch await PHPhotoLibrary.requestAuthorization(for: .readWrite) {
        case .authorized: return false
        case .limited: return true
        default: throw NoAccess()
        }
    }

    /// The climbs the library tells of, oldest first.
    /// - Parameter skip: true for the keys (`SummitPhotos.Outing.keys`) of an earlier review.
    @concurrent
    static func scan(packs: PackSnapshot, skip: @Sendable (String) -> Bool) async throws -> Result {
        var result = Result()
        let shots = Self.shots(count: &result.photos)
        try Task.checkCancellation()
        let peaks = PeakDatabase.peaks(in: packs.peakDatabases, boxes: SummitPhotos.boxes(around: shots), includeWorld: true)
        try Task.checkCancellation()
        var matches = SummitPhotos.matches(shots, peaks: peaks)
        let own = ownPictures(among: matches.filter { $0.shot.altitude == nil }.map(\.shot.id))
        matches.removeAll { own.contains($0.shot.id) }
        try Task.checkCancellation()
        // A place to eat on the top (not a hut): most likely a lift or a road goes there. Known in downloaded
        // countries only.
        var seen = Set<String>(), withLift = Set<String>()
        for peak in matches.map(\.peak) where seen.insert(peak.id).inserted {
            if HutDatabase.huts(near: peak.coordinate, radius: 250, in: packs.peakDatabases)
                .contains(where: { $0.kind == .restaurant }) { withLift.insert(peak.id) }
        }
        let found = SummitPhotos.outings(matches, withLift: withLift)
        result.homes = found.homes
        result.outings = found.outings.filter { !$0.keys.allSatisfy(skip) }
        result.skipped = found.outings.count - result.outings.count
        return result
    }

    /// Every photo with a usable place and a date; no screenshots, no shared albums.
    private static func shots(count: inout Int) -> [SummitPhotos.Shot] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeiTunesSynced]
        let assets = PHAsset.fetchAssets(with: options)
        count = assets.count
        var out: [SummitPhotos.Shot] = []
        for i in 0..<assets.count {
            if i % 1000 == 0, Task.isCancelled { break }
            autoreleasepool {
                let asset = assets.object(at: i)
                guard !asset.mediaSubtypes.contains(.photoScreenshot), let date = asset.creationDate,
                      let place = asset.location, CLLocationCoordinate2DIsValid(place.coordinate),
                      place.horizontalAccuracy <= SummitPhotos.radius else { return }
                out.append(.init(id: asset.localIdentifier,
                                 coordinate: GeoCoordinate(latitude: place.coordinate.latitude,
                                                           longitude: place.coordinate.longitude),
                                 date: date,
                                 // A photo without a height reads as 0 m.
                                 altitude: place.altitude == 0 ? nil : place.altitude))
            }
        }
        return out
    }

    /// Pictures of the view saved by Peaker (`PictureSaver`): their place is the viewpoint's, which may only have been
    /// picked on the map.
    private static func ownPictures(among ids: [String]) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var out = Set<String>()
        for i in 0..<assets.count {
            let asset = assets.object(at: i)
            let names: [String?] = PHAssetResource.assetResources(for: asset).map(\.filename)
            if names.contains(where: { $0?.hasPrefix(PictureSaver.fileNamePrefix) == true }) {
                out.insert(asset.localIdentifier)
            }
        }
        return out
    }

    /// A photo's data as stored in the library (downloaded from iCloud where needed); nil if it is gone or can't be
    /// loaded.
    @concurrent
    static func imageData(id: String) async -> Data? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        return await imageData(asset)
    }

    /// Photos calls the handler on a thread of its own: `@Sendable`, so it isn't taken for the caller's code.
    nonisolated(nonsending) static func imageData(_ asset: PHAsset) async -> Data? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat  // exactly one result
            options.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { @Sendable data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
    }
}
