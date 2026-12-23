import SwiftUI

/// Photos in the peak book's folder that no entry uses (I-5): look at them, pick, delete. Nothing is deleted without
/// being picked and confirmed here.
struct UnusedPhotosView: View {
    @Environment(AppModel.self) private var model
    @State private var photos: [PeakBook.UnusedPhoto] = []
    @State private var selected: Set<String> = []
    @State private var phase = Phase.loading
    @State private var confirmsDelete = false

    private enum Phase { case loading, loaded, blocked }

    var body: some View {
        ScrollView {
            if !photos.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("No peak book entry uses these photos. Photos added in the last 24 hours aren't listed.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: PhotoGrid.columns, spacing: PhotoGrid.spacing) {
                        ForEach(photos) { photo in cell(photo) }
                    }
                }
                .padding(16)
            }
        }
        // An empty scroll view is only as wide as nothing: the placeholder needs the whole page.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { placeholder }
        .navigationTitle("Unused photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !photos.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    let hasAll = selected.count == photos.count
                    Button {
                        selected = hasAll ? [] : Set(photos.map(\.path))
                    } label: {
                        hasAll ? Text("Deselect All") : Text("Select All")
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                        .labelStyle(.titleAndIcon)
                        .disabled(selected.isEmpty)
                }
            }
        }
        .alert("Delete \(selected.count) photos?", isPresented: $confirmsDelete) {
            Button("Delete", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They are removed from the peak book's folder. This can't be undone.")
        }
        .task { show(await model.peakBook.unusedPhotos()) }
    }

    @ViewBuilder
    private var placeholder: some View {
        switch phase {
        case .loading: ProgressView()
        case .loaded where photos.isEmpty:
            ContentUnavailableView("No unused photos", systemImage: "checkmark.circle")
        case .loaded: EmptyView()
        case .blocked:
            ContentUnavailableView("Can't check right now", systemImage: "exclamationmark.triangle",
                                   description: Text("Some entry files couldn't be read. They may use some of the photos."))
        }
    }

    private func cell(_ photo: PeakBook.UnusedPhoto) -> some View {
        let isSelected = selected.contains(photo.path)
        return Button {
            if isSelected { selected.remove(photo.path) } else { selected.insert(photo.path) }
        } label: {
            PhotoThumbnail(url: model.peakBook.photoURL(photo.path))
                .aspectRatio(1, contentMode: .fit)
                .opacity(isSelected ? 0.7 : 1)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isSelected ? Color.accentColor : .white)
                        .shadow(radius: 2)
                        .padding(6)
                }
                .clipShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel((photo.path as NSString).lastPathComponent)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func delete() {
        let paths = selected
        Task { show(await model.peakBook.deleteUnusedPhotos(paths)) }
    }

    private func show(_ found: [PeakBook.UnusedPhoto]?) {
        photos = found ?? []
        selected.formIntersection(photos.map(\.path))
        phase = found == nil ? .blocked : .loaded
    }
}

/// The grid of square photo thumbnails, here and in a peak's gallery.
enum PhotoGrid {
    static let spacing: CGFloat = 4
    static let columns = [GridItem(.adaptive(minimum: 100), spacing: spacing)]
}
