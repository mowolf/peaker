import PeakerKit
import PhotosUI
import SwiftUI
import UIKit

/// Edit one peak book entry: status, date, peaks, companions, photos and the Markdown text. Saves as you type.
///
/// While open, saves keep the file name (the list and navigation refer to the entry by it); the file is renamed
/// to match the entry, if the app named it, when the editor closes.
struct EntryEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The entry as opened: its file name was given for this content.
    private let opened: StoredEntry
    @State private var stored: StoredEntry
    @State private var entry: PeakEntry
    @State private var editsNotes = false
    @State private var picksDate = false
    /// Sheets of the Tour section, presented from the form (see `TourUI`).
    @State private var tourUI = TourUI()
    @State private var showsPeakPicker = false
    @State private var showsCompanionPicker = false
    @State private var confirmsDelete = false
    @State private var isDeleted = false
    @State private var error: String?
    @State private var showsPhotoPicker = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var showsCamera = false
    @State private var addsPhotos = false
    @State private var viewedPhoto: ViewedPhoto?
    /// Presented from `EntryView`: called with the entry as saved (maybe renamed) when the editor closes, and when
    /// it was deleted. A Done button closes the sheet.
    private let onClose: ((StoredEntry) -> Void)?
    private let onDelete: (() -> Void)?

    struct ViewedPhoto: Identifiable {
        let index: Int
        var id: Int { index }
    }

    init(stored: StoredEntry, onClose: ((StoredEntry) -> Void)? = nil, onDelete: (() -> Void)? = nil) {
        self.onClose = onClose
        self.onDelete = onDelete
        opened = stored
        _stored = State(initialValue: stored)
        _entry = State(initialValue: stored.entry)
    }

    var body: some View {
        Form {
            detailsSection
            peaksSection
            if entry.status != .planned {
                TourSection(entry: $entry, ui: $tourUI)
            }
            companionsSection
            photosSection
            notesSection
        }
        .modifier(TourSheets(entry: $entry, ui: $tourUI,
                             stem: String(stored.fileName.dropLast(stored.fileName.hasSuffix(".md") ? 3 : 0))))
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .sheet(isPresented: $showsPeakPicker) {
            PeakPickerView { peak in
                if !entry.peaks.contains(peak) { entry.peaks.append(peak) }
            }
        }
        .sheet(isPresented: $picksDate) {
            DayPickerSheet(title: entry.status == .planned ? "Planned date" : "Date", day: entry.date,
                           allowsFuture: entry.status == .planned) { entry.date = $0 }
        }
        .fullScreenCover(isPresented: $editsNotes) {
            // The form isn't on screen meanwhile (its save task is paused): the editor saves as you type.
            NotesEditorView(text: $entry.body, title: navigationTitle) { _ = save(rename: false) }
        }
        .sheet(isPresented: $showsCompanionPicker) {
            CompanionPickerView(companions: $entry.companions)
        }
        // Presented from the form, not from the section's rows (see `TourUI`).
        .photosPicker(isPresented: $showsPhotoPicker, selection: $pickedPhotos, maxSelectionCount: nil,
                      matching: .images, preferredItemEncoding: .current)
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            pickedPhotos = []
            addPhotos(items)
        }
        .fullScreenCover(isPresented: $showsCamera) {
            CameraPicker { image in
                guard let data = image.jpegData(compressionQuality: 0.95) else { return }
                storePhotos([data])
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $viewedPhoto) { viewed in
            PhotoViewer(urls: photoURLs, selection: viewed.index)
        }
        .alert("Delete this entry?", isPresented: $confirmsDelete) {
            Button("Delete", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(stored.fileName) will be deleted, with all its notes.")
        }
        .alert("Couldn't save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
        // Save shortly after each change (typing goes on in the meantime), and when leaving.
        .task(id: entry) {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            save(rename: false)
        }
        .onDisappear {
            // Covered by the notes editor, the camera or a photo: still open, so keep the file name.
            let closes = !editsNotes && !showsCamera && viewedPhoto == nil
            let saved = save(rename: closes)
            if closes, !isDeleted { onClose?(saved) }
        }
    }

    private var navigationTitle: String {
        entry.peaks.first?.displayName ?? (entry.status == .planned ? "Wishlist" : "Entry")
    }

    // MARK: Sections

    private var detailsSection: some View {
        Section {
            Picker("Status", selection: statusBinding) {
                Text("Climbed").tag(PeakEntry.Status.summited)
                Text("Attempted").tag(PeakEntry.Status.attempted)
                Text("Wishlist").tag(PeakEntry.Status.planned)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            // The date is only set when picked (no automatic "today").
            Button {
                picksDate = true
            } label: {
                LabeledContent(dateLabel) {
                    Text(entry.date?.noon?.formatted(date: .long, time: .omitted) ?? "Set date")
                        .foregroundStyle(entry.date == nil ? Color.accentColor : .secondary)
                }
            }
            .foregroundStyle(.primary)
            .accessibilityIdentifier("entry.date")
        }
    }

    private var peaksSection: some View {
        Section {
            ForEach(Array(entry.peaks.enumerated()), id: \.offset) { _, peak in
                HStack {
                    Image(systemName: "mountain.2.fill").foregroundStyle(.tint)
                    Text(peak.displayName)
                    Spacer()
                    if let e = peak.elevation {
                        Text(model.settings.elevation(e)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            .onDelete { entry.peaks.remove(atOffsets: $0) }
            Button("Add peak", systemImage: "plus") { showsPeakPicker = true }
        } header: {
            Text("Peaks")
        } footer: {
            if entry.peaks.isEmpty {
                Text("Link the entry to the peaks of the outing; they get a mark in the view.")
            }
        }
    }

    private var companionsSection: some View {
        Section("Companions") {
            ForEach(Array(entry.companions.enumerated()), id: \.offset) { _, name in
                Label(name, systemImage: "person.fill")
            }
            .onDelete { entry.companions.remove(atOffsets: $0) }
            Button("Add companion", systemImage: "person.badge.plus") { showsCompanionPicker = true }
                .accessibilityIdentifier("entry.addCompanion")
        }
    }

    private var photosSection: some View {
        Section {
            if !photoPaths.isEmpty {
                PhotoGrid(urls: photoURLs, onOpen: { viewedPhoto = ViewedPhoto(index: $0) },
                          onRemove: { removePhoto(photoPaths[$0]) })
            }
            Button {
                showsPhotoPicker = true
            } label: {
                HStack {
                    Label("Add photos", systemImage: "photo.badge.plus")
                    if addsPhotos {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(addsPhotos)
            .accessibilityIdentifier("entry.addPhotos")
            if CameraPicker.isAvailable {
                Button("Take photo", systemImage: "camera") { showsCamera = true }
                    .disabled(addsPhotos)
            }
        } header: {
            Text("Photos")
        } footer: {
            if !photoPaths.isEmpty {
                Text("Kept in the peak book's Photos folder, without their location. Touch and hold a photo to remove it.")
            }
        }
    }

    private var notesSection: some View {
        Section {
            Button {
                editsNotes = true
            } label: {
                Group {
                    // Photos show in their own section; their links stay in the text, for other Markdown apps.
                    let notes = EntryPhotos.text(of: entry.body)
                    if notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Label("Write about the day…", systemImage: "square.and.pencil")
                            .foregroundStyle(.secondary)
                    } else {
                        MarkdownPreview(text: notes)
                            .foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } header: {
            HStack {
                Text("Notes")
                Spacer()
                Button("Edit") { editsNotes = true }
                    .font(.subheadline)
            }
        } footer: {
            Text("Saved as Markdown, also editable in the Files app (\(stored.fileName)).")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if onClose != nil {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "checkmark") { dismiss() }
                    .accessibilityIdentifier("entry.done")
            }
        }
        // Jump to the peak on the map, with the camera circling it (closes the peak book).
        let onMap = mapPeaks
        if !onMap.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                if onMap.count == 1 {
                    Button("Show on Map", systemImage: "map") { showOnMap(onMap[0]) }
                } else {
                    Menu {
                        ForEach(Array(onMap.enumerated()), id: \.offset) { _, item in
                            Button(item.peak.displayName, systemImage: "mountain.2") { showOnMap(item) }
                        }
                    } label: {
                        Label("Show on Map", systemImage: "map")
                    }
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Delete Entry", systemImage: "trash", role: .destructive) { confirmsDelete = true }
            } label: {
                Image(systemName: "ellipsis")
            }
        }
    }

    // MARK: Map

    /// The entry's peaks that have a position, with the installed peak they were matched to.
    private var mapPeaks: [(peak: PeakEntry.Peak, resolvedID: String?)] {
        // Matched IDs belong to the peaks as opened; for peaks added since, their own ID.
        let resolved = entry.peaks == stored.entry.peaks ? stored.resolvedIDs : entry.peaks.map(\.id)
        return zip(entry.peaks, resolved + Array(repeating: nil, count: max(0, entry.peaks.count - resolved.count)))
            .filter { $0.0.coordinate != nil }
            .map { (peak: $0.0, resolvedID: $0.1) }
    }

    private func showOnMap(_ item: (peak: PeakEntry.Peak, resolvedID: String?)) {
        save(rename: false)
        model.circleOnMap(item.peak, resolvedID: item.resolvedID)
    }

    private var dateLabel: String { entry.status == .planned ? "Planned date" : "Date" }

    // MARK: Bindings

    /// The date stays as it is (none until picked); a future planned date can't be a climb's date, though.
    private var statusBinding: Binding<PeakEntry.Status> {
        Binding(get: { entry.status }, set: { status in
            entry.status = status
            if status != .planned, let d = entry.date, d > DayDate(Date()) { entry.date = nil }
        })
    }

    // MARK: Photos

    private var photoPaths: [String] { EntryPhotos.paths(in: entry.body) }
    private var photoURLs: [URL] { photoPaths.map(model.peakBook.photoURL) }

    private var fileStem: String {
        String(stored.fileName.dropLast(stored.fileName.hasSuffix(".md") ? 3 : 0))
    }

    private func addPhotos(_ items: [PhotosPickerItem]) {
        addsPhotos = true
        Task {
            var data: [Data] = []
            var failed = 0
            for item in items {
                if let loaded = try? await item.loadTransferable(type: Data.self) { data.append(loaded) } else { failed += 1 }
            }
            addsPhotos = false
            storePhotos(data, failed: failed)
        }
    }

    /// Store the photos (off the main thread) and link them at the end of the notes.
    private func storePhotos(_ photos: [Data], failed: Int = 0) {
        addsPhotos = true
        let book = model.peakBook, stem = fileStem
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (paths: [String], error: String?) in
                var paths: [String] = []
                var failure: String?
                for data in photos {
                    do { paths.append(try book.savePhoto(data, stem: stem)) } catch { failure = error.localizedDescription }
                }
                return (paths, failure)
            }.value
            addsPhotos = false
            guard !isDeleted else { return }
            entry.body = EntryPhotos.appending(result.paths, to: entry.body)
            save(rename: false)
            if let message = result.error {
                error = message
            } else if failed > 0 {
                error = failed == 1 ? "A photo couldn't be loaded." : "\(failed) photos couldn't be loaded."
            }
        }
    }

    private func removePhoto(_ path: String) {
        entry.body = EntryPhotos.removing(path, from: entry.body)
        save(rename: false)
        model.peakBook.deletePhotoIfUnused(path)
    }

    // MARK: Saving

    /// Returns the entry as stored afterwards.
    @discardableResult
    private func save(rename: Bool) -> StoredEntry {
        guard !isDeleted else { return stored }
        // Nothing to write unless the entry changed or its app-given name no longer fits.
        let renames = rename && opened.entry.hasAutomaticName(stored.fileName) && !entry.hasAutomaticName(stored.fileName)
        guard entry != stored.entry || renames else { return stored }
        do {
            let saved = try model.peakBook.save(stored, as: entry, rename: rename, namedAfter: opened.entry)
            stored = saved
            return saved
        } catch {
            self.error = error.localizedDescription
            return stored
        }
    }

    private func delete() {
        do {
            try model.peakBook.delete(stored)
            isDeleted = true
            onDelete?()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Renders the blocks the editor's Markdown uses; inline formatting via `AttributedString`.
struct MarkdownPreview: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.inline(text))
                .font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .padding(.top, level <= 2 ? 4 : 0)
        case .paragraph(let text):
            Text(Self.inline(text))
        case .listItem(let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                Text(Self.inline(text))
            }
        case .quote(let text):
            Text(Self.inline(text))
                .italic()
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Capsule().fill(.tint).frame(width: 3)
                }
        case .rule:
            Divider()
        }
    }

    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// Pick a peak for an entry: visible from here, or searched in all installed peak data; or typed by hand.
struct PeakPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var title = "Add peak"
    /// Offer to add a peak by the typed name only (for entries; not when the peak must be found on the map).
    var allowsTypedName = true
    let onPick: (PeakEntry.Peak) -> Void
    @State private var query = ""
    @State private var results: [PeakInfo] = []

    var body: some View {
        NavigationStack {
            List {
                let trimmed = query.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty {
                    Section("Visible from here") {
                        ForEach(nearby, id: \.id) { row($0) }
                    }
                } else {
                    Section {
                        ForEach(results, id: \.id) { row($0) }
                    }
                    if allowsTypedName {
                    Section {
                        Button {
                            pick(PeakEntry.Peak(id: nil, name: trimmed))
                        } label: {
                            Label("Add “\(trimmed)” without peak data", systemImage: "text.cursor")
                        }
                    } footer: {
                        Text("For peaks outside the downloaded countries. It won't get a mark in the view.")
                    }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Peak name")
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
            .task(id: query) { await search() }
        }
    }

    private var nearby: [PeakInfo] {
        model.horizonStore.visiblePeaks.sorted { $0.peak.importance > $1.peak.importance }.prefix(25).map(\.peak)
    }

    private func row(_ peak: PeakInfo) -> some View {
        Button {
            pick(PeakEntry.Peak(peak, language: model.settings.peakLanguage))
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(peak.displayName(language: model.settings.peakLanguage)).foregroundStyle(.primary)
                    if let e = peak.elevation {
                        Text(model.settings.elevation(e)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.peakBook.mark(of: peak.id) == .climbed {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .contentShape(Rectangle())
        }
    }

    private func search() async {
        let text = query
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { results = []; return }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let databases = model.packs.snapshot().peakDatabases
        let found = await Task.detached(priority: .userInitiated) {
            PeakDatabase.search(text, in: databases)
        }.value
        guard !Task.isCancelled else { return }
        results = found
    }

    private func pick(_ peak: PeakEntry.Peak) {
        onPick(peak)
        dismiss()
    }
}
