import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Photos for peak book entries: scaled down and re-encoded, keeping when they were taken but not where
/// (an entry's files may be shared; the entry's peaks say where it was anyway).
enum PhotoEncoder {
    /// Longest side in pixels (12 MP photos are 4032 px): plenty for a phone screen, ~1 MB as HEIC.
    static let maxPixels = 2560
    static let quality = 0.8

    struct Encoded {
        var data: Data
        var fileExtension: String
    }

    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? { String(localized: "The photo couldn't be read.") }
    }

    /// HEIC (JPEG where HEIC can't be written, e.g. some simulators), upright, at most `maxPixels` on the long side,
    /// with the capture date and camera. The GPS position only with `keepsLocation`; other data that can name a place
    /// (IPTC, XMP) never.
    static func encode(_ data: Data, keepsLocation: Bool = false) throws -> Encoded {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            throw Failure.unreadable
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,  // applies the EXIF orientation
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Failure.unreadable
        }
        let original = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyOrientation: 1,
        ]
        if var exif = original[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            // Size and orientation are the new image's; the rest (date, exposure, lens) stays.
            exif[kCGImagePropertyExifPixelXDimension] = nil
            exif[kCGImagePropertyExifPixelYDimension] = nil
            properties[kCGImagePropertyExifDictionary] = exif
        }
        if var tiff = original[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        if keepsLocation, let gps = original[kCGImagePropertyGPSDictionary] {
            properties[kCGImagePropertyGPSDictionary] = gps
        }
        for (type, ext) in [(UTType.heic, "heic"), (UTType.jpeg, "jpg")] {
            let out = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else {
                continue
            }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            if CGImageDestinationFinalize(destination) { return Encoded(data: out as Data, fileExtension: ext) }
        }
        throw Failure.unreadable
    }

    /// A smaller version of a stored photo (for lists, and the viewer at screen size), decoded right away: on the
    /// caller's thread, not when first drawn on the main thread.
    static func thumbnail(of url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
