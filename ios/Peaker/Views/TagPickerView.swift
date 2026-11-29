import PeakerKit
import SwiftUI

/// Add tags to an entry: tags from earlier entries, or a typed one. Stays open to add several; tapping a checked
/// tag removes it again.
struct TagPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Binding var tags: [String]
    @State private var query = ""
    /// Every tag in the peak book, captured when the picker opens (so rows don't jump while adding).
    @State private var known: [String] = []

    var body: some View {
        NavigationStack {
            List {
                let typed = EntryTags.clean(query)
                if let typed, !EntryTags.contains(known + tags, typed) {
                    Section {
                        Button {
                            add(typed)
                            query = ""
                        } label: {
                            Label("Add “\(EntryTags.display(typed))”", systemImage: "plus.circle")
                        }
                    }
                }
                let shown = typed == nil ? known : EntryTags.suggestions(known, matching: query, excluding: [])
                if !shown.isEmpty {
                    Section("Your tags") {
                        ForEach(shown, id: \.self) { row($0) }
                    }
                } else if known.isEmpty && typed == nil {
                    Section {
                    } footer: {
                        Text("Tags are your own labels, like #skitour or #sunset. The peak book can show just the entries with one.")
                    }
                }
                let others = tags.filter { !EntryTags.contains(known, $0) }
                if typed == nil && !others.isEmpty {
                    Section("Added") {
                        ForEach(others, id: \.self) { row($0) }
                    }
                }
            }
            .navigationTitle("Add tag")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Tag")
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .onSubmit(of: .search) {
                guard let typed = EntryTags.clean(query) else { return }
                add(known.first { EntryTags.contains([$0], typed) } ?? typed)
                query = ""
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .onAppear { known = model.peakBook.knownTags }
        }
    }

    private func row(_ tag: String) -> some View {
        let isAdded = EntryTags.contains(tags, tag)
        return Button {
            if isAdded {
                tags.removeAll { EntryTags.contains([$0], tag) }
            } else {
                add(tag)
            }
        } label: {
            HStack {
                Label(EntryTags.display(tag), systemImage: "tag").foregroundStyle(.primary)
                Spacer()
                if isAdded {
                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isAdded ? .isSelected : [])
    }

    private func add(_ tag: String) {
        guard let tag = EntryTags.clean(tag), !EntryTags.contains(tags, tag) else { return }
        tags.append(tag)
    }
}
