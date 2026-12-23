import PeakerKit
import SwiftUI
import UIKit

// Photos of a peak book entry (TODO.md, milestone 14): thumbnails and a full-screen viewer. The files
// live in the peak book's Photos folder, or stay in the photo library, and are linked from the entry's Markdown
// (`EntryPhotos`).

/// Which photo of an entry is open full screen.
struct PhotoIndex: Identifiable {
    let index: Int
    var id: Int { index }
}

/// A thumbnail of a stored photo, filling its frame; loaded by `EntryMedia` (off the main thread, cached in memory
/// and on disk), so the rows don't decode the photos again while scrolling or when the page comes back.
struct PhotoThumbnail: View {
    let url: URL
    var maxPixels = 360
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Color(.secondarySystemFill)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if failed {
                    Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .clipped()
            .task(id: "\(maxPixels)|\(url.absoluteString)") {
                let loaded = await EntryMedia.thumbnail(of: url, maxPixels: maxPixels)
                guard !Task.isCancelled else { return }  // scrolled away: asked again when back
                image = loaded
                failed = loaded == nil
            }
    }
}

/// The entry's photos full screen, swiping between them.
struct PhotoViewer: View {
    @Environment(\.dismiss) private var dismiss
    let urls: [URL]
    /// A line per photo below it (a peak's gallery: which climb it is from).
    var captions: [String] = []
    @State var selection: Int

    var body: some View {
        TabView(selection: $selection) {
            ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                FullPhoto(url: url).tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: urls.count > 1 ? .always : .never))
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .topLeading) {
            if captions.indices.contains(selection) {
                Text(captions[selection])
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding()
                    .padding(.trailing, 60)  // clear of the close button
            }
        }
        .overlay(alignment: .topTrailing) {
            Button("Close", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly)
                .font(.title3.weight(.semibold))
                .padding(12)
                .background(.ultraThinMaterial, in: Circle())
                .padding()
        }
        .preferredColorScheme(.dark)
    }
}

private struct FullPhoto: View {
    let url: URL
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else if failed {
                ContentUnavailableView("The photo couldn't be loaded", systemImage: "photo.badge.exclamationmark")
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            let loaded = await EntryMedia.photo(url)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}
