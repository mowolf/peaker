import CoreLocation
import Foundation
import PeakerKit
import Photos

/// Saves the finder's pictures (R-6) to the photo library: add-only access, the viewpoint as the photo's place.
enum PictureSaver {
    enum Failure: LocalizedError {
        case notAllowed
        var errorDescription: String? {
            String(localized: "Peaker may not add pictures to Photos: Settings › Apps › Peaker › Photos.")
        }
    }

    static func save(_ jpeg: Data, place: GeoCoordinate?) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Failure.notAllowed }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: jpeg, options: nil)
            request.creationDate = Date()
            request.location = place.map { CLLocation(latitude: $0.latitude, longitude: $0.longitude) }
        }
    }
}
