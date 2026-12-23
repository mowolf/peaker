import PeakerKit
import SwiftUI

/// The photos of every entry about a peak (I-4). An entry with several peaks shows its photos on each of them: which
/// peak a photo shows isn't known.
struct PeakGallery {
    struct Album: Identifiable {
        var stored: StoredEntry
        var urls: [URL]
        /// Index of its first photo among all photos.
        var start: Int
        var id: String { stored.fileName }

        /// "14 Aug 2026", or the state without a date.
        @MainActor var title: String {
            stored.entry.date?.noon?.formatted(date: .abbreviated, time: .omitted) ?? stored.entry.status.title
        }
    }

    private(set) var albums: [Album] = []

    var urls: [URL] { albums.flatMap(\.urls) }
    @MainActor var captions: [String] { albums.flatMap { album in album.urls.map { _ in album.title } } }

    /// - Parameter entries: the peak's, in the order to show them (newest first).
    @MainActor
    init(entries: [StoredEntry], book: PeakBook) {
        var start = 0
        for stored in entries {
            let urls = EntryPhotos.paths(in: stored.entry.body).map(book.photoURL)
            guard !urls.isEmpty else { continue }
            albums.append(Album(stored: stored, urls: urls, start: start))
            start += urls.count
        }
    }
}

/// On a peak's page, above its entries: the newest photos of all of them in one row, and the way to the whole gallery.
/// Only with photos from more than one entry: a single entry shows its own right below.
struct PeakPhotosSection: View {
    let gallery: PeakGallery
    /// Open an entry's page.
    let onOpenEntry: (StoredEntry) -> Void
    @State private var showsAll = false
    @State private var viewed: PhotoIndex?

    private static let inRow = 12

    var body: some View {
        if gallery.albums.count > 1 {
            EntrySection(String(localized: "All photos")) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(Array(gallery.urls.prefix(Self.inRow).enumerated()), id: \.offset) { index, url in
                            GalleryCell(url: url, index: index, count: gallery.urls.count) { viewed = PhotoIndex(index: index) }
                                .frame(width: 96, height: 96)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 96)
                .scrollClipDisabled()
            } accessory: {
                Button("Show all") { showsAll = true }
                    .accessibilityIdentifier("peak.allPhotos")
            }
            .padding(.top, 28)
            .fullScreenCover(item: $viewed) { viewed in
                PhotoViewer(urls: gallery.urls, captions: gallery.captions, selection: viewed.index)
            }
            .sheet(isPresented: $showsAll) {
                PeakGalleryView(gallery: gallery) { stored in
                    showsAll = false
                    onOpenEntry(stored)
                }
            }
        }
    }
}

/// All photos of a peak by climb, newest first; the heading opens the entry.
private struct PeakGalleryView: View {
    @Environment(\.dismiss) private var dismiss
    let gallery: PeakGallery
    let onOpenEntry: (StoredEntry) -> Void
    @State private var viewed: PhotoIndex?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(gallery.albums) { album in
                        VStack(alignment: .leading, spacing: 8) {
                            Button { onOpenEntry(album.stored) } label: {
                                HStack(spacing: 4) {
                                    Text(album.title).font(.headline)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            LazyVGrid(columns: PhotoGrid.columns, spacing: PhotoGrid.spacing) {
                                ForEach(Array(album.urls.enumerated()), id: \.offset) { index, url in
                                    GalleryCell(url: url, index: album.start + index, count: gallery.urls.count) {
                                        viewed = PhotoIndex(index: album.start + index)
                                    }
                                    .aspectRatio(1, contentMode: .fit)
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .navigationTitle("Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark", role: .close) { dismiss() }
                }
            }
            .fullScreenCover(item: $viewed) { viewed in
                PhotoViewer(urls: gallery.urls, captions: gallery.captions, selection: viewed.index)
            }
        }
    }
}

private struct GalleryCell: View {
    let url: URL
    let index: Int
    let count: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            PhotoThumbnail(url: url).clipShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Photo \(index + 1) of \(count)")
    }
}
