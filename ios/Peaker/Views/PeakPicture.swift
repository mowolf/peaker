import PeakerKit
import SwiftUI

/// The square picture of an entry or a peak in the peak book: its first photo (with the setting on), else the peak in
/// 3D (`PeakPortraits`), else a grey mountain, where there is no elevation data or it isn't loaded yet.
struct PeakPicture: View {
    @Environment(AppModel.self) private var model
    /// The peak to show in 3D.
    let subject: GeoCoordinate?
    var photo: URL?
    let size: CGFloat
    @State private var loaded: (url: URL, image: UIImage)?
    /// Missing, or not to be had from the photo library: the peak is shown instead.
    @State private var failed: URL?

    /// Nothing to show: no photo and no peak (a tour without a summit).
    static func isEmpty(subject: GeoCoordinate?, photo: URL?, settings: AppSettings) -> Bool {
        subject == nil && (photo == nil || !settings.showsFirstPhoto)
    }

    private var shownPhoto: URL? {
        guard model.settings.showsFirstPhoto, let photo, photo != failed else { return nil }
        return photo
    }

    var body: some View {
        let shownPhoto = shownPhoto
        Group {
            if let shownPhoto {
                // The 3D pictures have an empty margin: a little smaller, the photo looks the same size.
                let side = size * 0.9
                Color(.tertiarySystemFill)
                    .overlay {
                        if let loaded, loaded.url == shownPhoto {
                            Image(uiImage: loaded.image).resizable().scaledToFill()
                        }
                    }
                    .frame(width: side, height: side)
                    .clipShape(.rect(cornerRadius: side * 0.18))
            } else if let subject, let image = model.portraits.image(for: subject) {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                PeakPlaceholder()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: shownPhoto) {
            guard let shownPhoto, loaded?.url != shownPhoto else { return }
            // The size of the photo rows: loaded once for both.
            let image = await EntryMedia.thumbnail(of: shownPhoto, maxPixels: 360)
            guard !Task.isCancelled else { return }  // scrolled away: asked again when back
            if let image { loaded = (shownPhoto, image) } else { failed = shownPhoto }
        }
        .task(id: "\(subject.map(PeakPortraits.key) ?? "")-\(model.packs.version)-\(shownPhoto == nil)") {
            if let subject, shownPhoto == nil { model.portraits.request(subject) }
        }
    }
}

/// A plain grey mountain in the shape of the 3D pictures.
private struct PeakPlaceholder: View {
    var body: some View {
        Canvas { context, size in
            func path(_ points: [(Double, Double)]) -> Path {
                Path { path in
                    path.addLines(points.map { CGPoint(x: $0.0 * size.width, y: $0.1 * size.height) })
                    path.closeSubpath()
                }
            }
            // The lower summit behind, then the main one: a lit and a shaded side, with snow on top.
            context.fill(path([(0.52, 0.80), (0.74, 0.40), (0.94, 0.80)]), with: .color(Color(white: 0.36)))
            context.fill(path([(0.06, 0.80), (0.44, 0.18), (0.50, 0.46), (0.45, 0.80)]), with: .color(Color(white: 0.58)))
            context.fill(path([(0.44, 0.18), (0.82, 0.80), (0.45, 0.80), (0.50, 0.46)]), with: .color(Color(white: 0.44)))
            context.fill(path([(0.44, 0.18), (0.31, 0.39), (0.38, 0.36), (0.42, 0.42), (0.485, 0.39)]),
                         with: .color(Color(white: 0.84)))
            context.fill(path([(0.44, 0.18), (0.485, 0.39), (0.52, 0.37), (0.575, 0.40)]), with: .color(Color(white: 0.68)))
        }
        .opacity(0.75)
    }
}

extension PeakBook {
    /// The first photo of an entry.
    func firstPhoto(of entry: PeakEntry) -> URL? {
        EntryPhotos.paths(in: entry.body).first.map(photoURL)
    }
}
