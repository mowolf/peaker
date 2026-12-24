import SwiftUI
import UniformTypeIdentifiers

/// The photos of an entry in the editor, all in view: touch and hold one to drag it to another place, tap to
/// view full screen; its small button has the rest. That isn't a context menu, which would open on the same touch and
/// hold and keep the drag from starting. The first photo is the entry's picture (`PeakPicture`).
struct PhotoArranger: View {
    let urls: [URL]
    /// Move the photo at the first index to the second.
    let onMove: (Int, Int) -> Void
    let onRemove: (Int) -> Void
    let onOpen: (Int) -> Void
    /// The photo being dragged; stays set when a drag ends elsewhere, until the next one starts.
    @State private var dragged: URL?

    private static let columns = [GridItem(.adaptive(minimum: 100), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Self.columns, spacing: 8) {
                ForEach(urls, id: \.self) { url in
                    cell(url, index: urls.firstIndex(of: url) ?? 0)
                }
            }
            // Dropped between two photos: it already has its place.
            .onDrop(of: [.data], delegate: PhotoDrop(target: nil, dragged: $dragged, move: move))
            if urls.count > 1 {
                Text("Touch and hold a photo, then drag it to change the order.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 16)
    }

    private func cell(_ url: URL, index: Int) -> some View {
        // A tap gesture, not a `Button`: a button's own handling of the touch can keep the drag from starting.
        PhotoThumbnail(url: url)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 12))
            .contentShape([.interaction, .dragPreview], .rect(cornerRadius: 12))
            .onTapGesture { onOpen(index) }
            .onDrag {
                dragged = url
                // Only for this app, and of a type that no text field takes.
                let item = NSItemProvider()
                item.registerDataRepresentation(forTypeIdentifier: UTType.data.identifier, visibility: .ownProcess) { done in
                    done(Data(), nil)
                    return nil
                }
                return item
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onOpen(index) }
            .accessibilityLabel("Photo \(index + 1) of \(urls.count)")
            .accessibilityIdentifier("entry.photo.\(url.lastPathComponent)")
            .accessibilityActions {
                if index > 0 {
                    Button("Move Earlier") { onMoveAnimated(index, index - 1) }
                }
                if index < urls.count - 1 {
                    Button("Move Later") { onMoveAnimated(index, index + 1) }
                }
            }
            .overlay(alignment: .topTrailing) { menu(index: index) }
            .onDrop(of: [.data], delegate: PhotoDrop(target: url, dragged: $dragged, move: move))
    }

    private func menu(index: Int) -> some View {
        Menu {
            if index > 0 {
                Button("Make First Photo", systemImage: "arrow.up.to.line") { onMoveAnimated(index, 0) }
            }
            Button("Remove Photo", systemImage: "trash", role: .destructive) { onRemove(index) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(.black.opacity(0.5), in: Circle())
                .padding(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Options for photo \(index + 1)")
    }

    private func move(_ url: URL, to target: URL) {
        guard let from = urls.firstIndex(of: url), let to = urls.firstIndex(of: target), from != to else { return }
        onMoveAnimated(from, to)
    }

    private func onMoveAnimated(_ from: Int, _ to: Int) {
        withAnimation(.snappy) { onMove(from, to) }
    }
}

/// The other photos make room while one is dragged over them.
private struct PhotoDrop: DropDelegate {
    /// The photo under the finger; nil for the space between.
    let target: URL?
    @Binding var dragged: URL?
    let move: (URL, URL) -> Void

    /// Not for files dragged here from other apps.
    func validateDrop(info: DropInfo) -> Bool { dragged != nil }

    func dropEntered(info: DropInfo) {
        guard let dragged, let target, dragged != target else { return }
        move(dragged, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragged = nil
        return true
    }
}
