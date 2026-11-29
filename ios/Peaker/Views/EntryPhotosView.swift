import PeakerKit
import SwiftUI
import UIKit

// Photos of a peak book entry (TODO.md, milestone 14): a grid in the entry editor, a full-screen viewer and the
// camera. The files live in the peak book's Photos folder and are linked from the entry's Markdown
// (`EntryPhotos`).

/// The entry's photos as a grid of thumbnails; tap to view, long-press to remove.
struct PhotoGrid: View {
    let urls: [URL]
    let onOpen: (Int) -> Void
    let onRemove: (Int) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 4)], spacing: 4) {
            ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                Button {
                    onOpen(index)
                } label: {
                    PhotoThumbnail(url: url)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("Remove Photo", systemImage: "trash", role: .destructive) { onRemove(index) }
                }
                .accessibilityLabel("Photo \(index + 1)")
            }
        }
        .padding(.vertical, 4)
    }
}

/// A square thumbnail of a stored photo, loaded off the main thread.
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
            .task(id: url) {
                let url = url, maxPixels = maxPixels
                let loaded = await Task.detached(priority: .utility) {
                    PhotoEncoder.thumbnail(of: url, maxPixels: maxPixels).map { UIImage(cgImage: $0) }
                }.value
                image = loaded
                failed = loaded == nil
            }
    }
}

/// The entry's photos full screen, swiping between them.
struct PhotoViewer: View {
    @Environment(\.dismiss) private var dismiss
    let urls: [URL]
    @State var selection: Int

    var body: some View {
        TabView(selection: $selection) {
            ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                FullPhoto(url: url).tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: urls.count > 1 ? .always : .never))
        .background(Color.black.ignoresSafeArea())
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

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            let url = url
            image = await Task.detached(priority: .userInitiated) {
                PhotoEncoder.thumbnail(of: url, maxPixels: PhotoEncoder.maxPixels).map { UIImage(cgImage: $0) }
            }.value
        }
    }
}

/// The system camera, for a photo of the day straight into the entry.
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onImage: onImage, dismiss: { dismiss() })
    }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onImage: (UIImage) -> Void
        let dismiss: () -> Void

        init(onImage: @escaping (UIImage) -> Void, dismiss: @escaping () -> Void) {
            self.onImage = onImage
            self.dismiss = dismiss
        }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { onImage(image) }
            dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismiss()
        }
    }
}
