import Photos
import PeakerKit
import SwiftUI
import UIKit

/// "Add photos" for an entry with a date: the photos of that day from the library, to tick and add. Apple's photo
/// picker can't open at a date (nor filter by one), so this reads the library itself (PhotoKit, with the user's
/// permission); "All Photos…" opens the system picker for anything else.
struct DayPhotosPicker: View {
    let day: DayDate
    /// The chosen photos' data (as stored in the library), in the order they were taken.
    let onPick: ([Data]) -> Void
    /// The system picker instead: the caller opens it once this sheet is gone.
    let onAllPhotos: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var assets: [PHAsset]?
    @State private var selected: Set<String> = []
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if isLoading {
                            ProgressView()
                        } else {
                            Button(selected.isEmpty ? String(localized: "Add") : String(localized: "Add \(selected.count)"), action: add)
                                .disabled(selected.isEmpty)
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    Button {
                        onAllPhotos()
                        dismiss()
                    } label: {
                        Label("All Photos…", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                }
        }
        .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if status == .denied || status == .restricted {
            ContentUnavailableView {
                Label("No access to your photos", systemImage: "photo.badge.exclamationmark")
            } description: {
                Text("To see the photos of \(title) here, allow Peaker to access your photos in Settings. You can still pick photos with All Photos.")
            } actions: {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open Settings", destination: url)
                }
            }
        } else if let assets {
            if assets.isEmpty {
                ContentUnavailableView("No photos from \(title)", systemImage: "photo",
                                       description: Text(status == .limited
                                           ? "Peaker can only see the photos you shared with it. Pick others with All Photos."
                                           : "Pick photos from other days with All Photos."))
            } else {
                grid(assets)
            }
        } else {
            ProgressView()
        }
    }

    private func grid(_ assets: [PHAsset]) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 2)], spacing: 2) {
                ForEach(assets, id: \.localIdentifier) { asset in
                    let isSelected = selected.contains(asset.localIdentifier)
                    Button {
                        if isSelected {
                            selected.remove(asset.localIdentifier)
                        } else {
                            selected.insert(asset.localIdentifier)
                        }
                    } label: {
                        AssetThumbnail(asset: asset)
                            .aspectRatio(1, contentMode: .fill)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, isSelected ? Color.accentColor : .black.opacity(0.25))
                                    .padding(6)
                            }
                            .overlay { if isSelected { Color.white.opacity(0.15) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(asset.creationDate?.formatted(date: .omitted, time: .shortened) ?? String(localized: "Photo"))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private var title: String {
        var parts = DateComponents()
        parts.year = day.year; parts.month = day.month; parts.day = day.day; parts.hour = 12
        return Calendar.current.date(from: parts)?.formatted(date: .long, time: .omitted) ?? day.description
    }

    /// Ask for access (the first time), then the day's photos, oldest first.
    private func load() async {
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else { return }
        let calendar = Calendar.current
        var parts = DateComponents()
        parts.year = day.year; parts.month = day.month; parts.day = day.day
        guard let start = calendar.date(from: parts),
              let end = calendar.date(byAdding: .day, value: 1, to: start) else {
            assets = []
            return
        }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d AND creationDate >= %@ AND creationDate < %@",
                                        PHAssetMediaType.image.rawValue, start as NSDate, end as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let result = PHAsset.fetchAssets(with: options)
        var found: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in found.append(asset) }
        assets = found
    }

    /// The selected photos' data (downloaded from iCloud where needed), in the order they were taken.
    private func add() {
        let chosen = (assets ?? []).filter { selected.contains($0.localIdentifier) }
        isLoading = true
        Task {
            var data: [Data] = []
            for asset in chosen {
                if let d = await Self.imageData(asset) { data.append(d) }
            }
            isLoading = false
            onPick(data)
            dismiss()
        }
    }

    /// Photos calls the handler on a thread of its own: `@Sendable`, so it isn't taken for main-actor code.
    private static func imageData(_ asset: PHAsset) async -> Data? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat  // exactly one result
            options.version = .current
            let manager = PHImageManager.default()
            manager.requestImageDataAndOrientation(for: asset, options: options) { @Sendable data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
    }
}

/// A square thumbnail of a library photo.
private struct AssetThumbnail: View {
    let asset: PHAsset
    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemFill)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipped()
            .contentShape(.rect)
            .task(id: asset.localIdentifier) { image = await Self.thumbnail(asset) }
    }

    private static func thumbnail(_ asset: PHAsset) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat  // exactly one result
            options.resizeMode = .fast
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 300, height: 300),
                                                  contentMode: .aspectFill, options: options) { @Sendable image, _ in
                continuation.resume(returning: image)
            }
        }
    }
}
