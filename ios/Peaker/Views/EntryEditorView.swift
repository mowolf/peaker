import PeakerKit
import PhotosUI
import SwiftUI
import UIKit

/// Edit one peak book entry, laid out like the entry page (`EntryView`) with every value editable in place:
/// status and date, the peaks and their tags, one card with the track, the tour numbers, weather, companions,
/// difficulty and huts, then photos and the notes. Saves as you type.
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
    /// The title as typed (trailing spaces kept while typing); written to the entry's `# ` heading.
    @State private var titleText: String
    @State private var picksDate = false
    /// Sheets of the Tour section, presented from the form (see `TourUI`).
    @State private var tourUI = TourUI()
    @State private var showsPeakPicker = false
    @State private var showsCompanionPicker = false
    @State private var showsTagPicker = false
    @State private var confirmsDelete = false
    @State private var isDeleted = false
    @State private var error: String?
    @State private var showsPhotoPicker = false
    /// The photos of the entry's day (`DayPhotosPicker`); `wantsAllPhotos`: its "All Photos…" was tapped.
    @State private var showsDayPhotos = false
    @State private var wantsAllPhotos = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var showsCamera = false
    @State private var addsPhotos = false
    @State private var viewedPhoto: PhotoIndex?
    /// Presented from `EntryView`: called with the entry as saved (maybe renamed) when the editor closes, and when
    /// it was deleted. A Done button closes the sheet.
    private let onClose: ((StoredEntry) -> Void)?
    private let onDelete: (() -> Void)?

    init(stored: StoredEntry, onClose: ((StoredEntry) -> Void)? = nil, onDelete: (() -> Void)? = nil) {
        self.onClose = onClose
        self.onDelete = onDelete
        opened = stored
        _stored = State(initialValue: stored)
        _entry = State(initialValue: stored.entry)
        _titleText = State(initialValue: stored.entry.title ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                titleField
                peaksRow
                tagsRow
                summaryCard
                photosRow
                notesCard
                Button("Delete Entry", role: .destructive) { confirmsDelete = true }
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .editorCard(cornerRadius: 14)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
            }
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .modifier(TourSheets(entry: $entry, ui: $tourUI, stem: stored.stem))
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
            // The page isn't on screen meanwhile (its save task is paused): the notes editor saves as you type.
            NotesEditorView(text: $entry.writtenNotes, title: navigationTitle) { _ = save(rename: false) }
        }
        .sheet(isPresented: $showsCompanionPicker) {
            CompanionPickerView(companions: $entry.companions)
        }
        .sheet(isPresented: $showsTagPicker) {
            TagPickerView(tags: $entry.tags)
        }
        // Presented from the root, not from inside a row (see `TourUI`).
        .photosPicker(isPresented: $showsPhotoPicker, selection: $pickedPhotos, maxSelectionCount: nil,
                      matching: .images, preferredItemEncoding: .current)
        // With a date: that day's photos first. The system picker opens only once this sheet is gone.
        .sheet(isPresented: $showsDayPhotos, onDismiss: {
            if wantsAllPhotos {
                wantsAllPhotos = false
                showsPhotoPicker = true
            }
        }) {
            if let day = entry.date {
                DayPhotosPicker(day: day, onPick: { storePhotos($0) }, onAllPhotos: { wantsAllPhotos = true })
            }
        }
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
        entry.title ?? entry.peaks.first?.displayName ?? (entry.status == .planned ? String(localized: "Wishlist") : String(localized: "Entry"))
    }

    // MARK: Parts

    private var settings: AppSettings { model.settings }

    /// Status pills and the date on the left, the 3D picture of the highest peak on the right.
    private var header: some View {
        let subject = PeakPortraits.subject(of: entry)
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    ForEach(PeakEntry.Status.allCases, id: \.self) { status in
                        let selected = entry.status == status
                        Button(status.title) { statusBinding.wrappedValue = status }
                            .font(.footnote.weight(selected ? .bold : .semibold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(selected ? Color.alpine : Color(.tertiarySystemFill), in: Capsule())
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                // The date is only set when picked (no automatic "today").
                Button {
                    picksDate = true
                } label: {
                    Label(entry.date?.noon?.formatted(date: .long, time: .omitted)
                          ?? (entry.status == .planned ? String(localized: "Set planned date") : String(localized: "Set date")),
                          systemImage: "calendar")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Color.alpine)
                .accessibilityIdentifier("entry.date")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let subject, let image = model.portraits.image(for: subject) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    // No taller than the pills and the date, so the title follows at the usual spacing.
                    .frame(width: 104, height: 76)
                    .padding(.top, -6)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 20)
        .task(id: "\(subject.map(PeakPortraits.key) ?? "")-\(model.packs.version)") {
            if let subject { model.portraits.request(subject) }
        }
    }

    /// The entry's title (its `# ` heading): what the page and the list show in big, the peaks then small.
    /// A tour without a peak is known by it alone ("Hike" after an import, until renamed).
    private var titleField: some View {
        TextField(entry.peaks.isEmpty ? String(localized: "Title") : String(localized: "Title (optional)"),
                  text: $titleText, axis: .vertical)
            .font(.title2.weight(.heavy))
            .kerning(-0.5)
            .lineLimit(1...3)
            .submitLabel(.done)
            .editableUnderline()
            .padding(.horizontal, 20)
            .accessibilityIdentifier("entry.title")
            .onChange(of: titleText) { _, text in
                // A return ends the title (vertical axis: return types a newline).
                if text.contains("\n") {
                    titleText = text.replacingOccurrences(of: "\n", with: "")
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    return
                }
                entry.title = text
            }
            // Changed in the notes editor (the heading is the first line there).
            .onChange(of: entry.title) { _, title in
                if (title ?? "") != titleText.trimmingCharacters(in: .whitespaces) { titleText = title ?? "" }
            }
    }

    /// The peaks, each with a remove button: big as the title, smaller under an own title.
    private var peaksRow: some View {
        FlowLayout(spacing: 10, lineSpacing: 6) {
            ForEach(Array(entry.peaks.enumerated()), id: \.offset) { _, peak in
                HStack(spacing: 6) {
                    Text(peak.displayName)
                        .font(titleText.trimmingCharacters(in: .whitespaces).isEmpty
                              ? .title2.weight(.heavy) : .headline)
                        .kerning(-0.5)
                    Button {
                        entry.peaks.removeAll { $0 == peak }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(Color(.tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(peak.displayName)")
                }
            }
            AddBubble(title: entry.peaks.isEmpty ? String(localized: "Add peak") : String(localized: "Peak")) { showsPeakPicker = true }
        }
        .padding(.horizontal, 20)
        .padding(.top, -8)  // belongs to the title above
    }

    /// The tags under the title, as on the entry page.
    private var tagsRow: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(Array(entry.tags.enumerated()), id: \.offset) { _, tag in
                TagBubble(text: EntryTags.display(tag), tint: Color.alpine) { entry.tags.removeAll { $0 == tag } }
            }
            AddBubble(title: entry.tags.isEmpty ? String(localized: "Tag") : "") { showsTagPicker = true }
                .accessibilityLabel("Add tag")
                .accessibilityIdentifier("entry.addTag")
        }
        .padding(.horizontal, 20)
        .padding(.top, -8)
    }

    /// The tour in one card (not for wishlist entries): the track, the numbers in tiles; then weather and
    /// companions as bubbles, the difficulty and the huts.
    private var summaryCard: some View {
        VStack(spacing: 0) {
            if entry.status != .planned {
                trackRow
                    .padding(.horizontal, 16)
                Divider()
                // Four tiles on the card's own colour, hairlines between them, both of a row equally tall.
                HStack(spacing: 0) {
                    StatField(title: "Ascent", systemImage: "arrow.up.right", unit: settings.elevationUnit,
                              decimals: 0, value: converted($entry.tour.ascent, settings.elevationValue,
                                                            settings.metres(fromElevation:)))
                    Divider()
                    StatField(title: "Descent", systemImage: "arrow.down.right", unit: settings.elevationUnit,
                              decimals: 0, value: converted($entry.tour.descent, settings.elevationValue,
                                                            settings.metres(fromElevation:)))
                }
                .fixedSize(horizontal: false, vertical: true)
                Divider()
                HStack(spacing: 0) {
                    StatField(title: "Distance", systemImage: "arrow.left.and.right", unit: settings.distanceUnit,
                              decimals: 2, value: converted($entry.tour.distance, settings.distanceValue,
                                                            settings.kilometres(fromDistance:)))
                    Divider()
                    timeTile
                }
                .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            FlowLayout {
                if entry.status != .planned {
                    Button {
                        tourUI.showsWeather = true
                    } label: {
                        Group {
                            if let weather = TourSummary.weather(entry.tour, settings: settings, names: true) {
                                Text(weather).monospacedDigit()
                            } else {
                                Label("Weather", systemImage: "sun.max")
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tour.weather")
                }
                ForEach(Array(entry.companions.enumerated()), id: \.offset) { _, name in
                    TagBubble(text: name, person: TagBubble.color(for: name)) {
                        entry.companions.removeAll { $0 == name }
                    }
                }
                AddBubble(title: entry.companions.isEmpty ? String(localized: "Companion") : "") { showsCompanionPicker = true }
                    .accessibilityLabel("Add companion")
                    .accessibilityIdentifier("entry.addCompanion")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            if entry.status != .planned {
                Divider()
                difficultyAndHuts
                    .padding(.horizontal, 16)
            }
        }
        .editorCard()
        .clipShape(.rect(cornerRadius: 18))
        .shadow(color: .black.opacity(0.06), radius: 12, y: 6)
        .padding(.horizontal, 16)
    }

    /// Total time (tap for the wheels) and, below it, the moving time.
    private var timeTile: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                tourUI.editsTime = .total
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Time", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(verbatim: entry.tour.time.map(TourValues.formatMinutes) ?? "–")
                            .font(.title3.weight(.bold).monospacedDigit())
                        Text("h").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .editableUnderline()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("tour.totalTime")
            Button {
                tourUI.editsTime = .moving
            } label: {
                Text(entry.tour.movingTime.map { String(localized: "\(TourValues.formatMinutes($0)) moving") } ?? String(localized: "+ moving time"))
                    .font(.caption)
                    .foregroundStyle(entry.tour.movingTime == nil ? Color.alpine : .secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// "Add photos" (and the camera) first, then the photos; tap to view, touch and hold to remove.
    private var photosRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                photoButton("Add photos", systemImage: "photo.badge.plus") {
                    if entry.date != nil { showsDayPhotos = true } else { showsPhotoPicker = true }
                }
                    .accessibilityIdentifier("entry.addPhotos")
                if CameraPicker.isAvailable {
                    photoButton("Camera", systemImage: "camera") { showsCamera = true }
                }
                ForEach(Array(photoURLs.enumerated()), id: \.offset) { index, url in
                    Button {
                        viewedPhoto = PhotoIndex(index: index)
                    } label: {
                        PhotoThumbnail(url: url, maxPixels: 600)
                            .frame(width: 180, height: 140)
                            .clipShape(.rect(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Remove Photo", systemImage: "trash", role: .destructive) {
                            if index < photoPaths.count { removePhoto(photoPaths[index]) }
                        }
                    }
                    .accessibilityLabel("Photo \(index + 1)")
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollClipDisabled()
    }

    private func photoButton(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                if addsPhotos {
                    ProgressView()
                } else {
                    Image(systemName: systemImage).font(.title2)
                }
                Text(title).font(.footnote.weight(.semibold))
            }
            .foregroundStyle(Color.alpine)
            .frame(width: 110, height: 140)
            .editorCard(cornerRadius: 16)
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
        .disabled(addsPhotos)
    }

    /// The track: import it, or its profile with Replace and Remove.
    @ViewBuilder
    private var trackRow: some View {
        if let path = entry.tour.track {
            VStack(alignment: .leading, spacing: 0) {
                TrackRow(path: path)
                    .padding(.vertical, 12)
                HStack(spacing: 16) {
                    Button("Replace track", systemImage: "arrow.triangle.2.circlepath") { tourUI.importsTrack = true }
                    Button("Remove", systemImage: "trash", role: .destructive) { entry.tour.track = nil }
                        .foregroundStyle(.red)
                    if tourUI.importing { ProgressView() }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.bottom, 12)
            }
        } else {
            Button {
                tourUI.importsTrack = true
            } label: {
                HStack {
                    Label("Import track (GPX, KML)", systemImage: "point.bottomleft.forward.to.point.topright.scurvepath")
                    Spacer()
                    if tourUI.importing { ProgressView() }
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.alpine)
        }
    }

    /// Difficulty and huts, each a row of bubbles.
    private var difficultyAndHuts: some View {
        VStack(alignment: .leading, spacing: 0) {
            labelledBubbles("Difficulty") {
                ForEach(Array(entry.tour.difficulty.enumerated()), id: \.offset) { _, text in
                    TagBubble(text: Difficulty(text).localizedText) { entry.tour.difficulty.removeAll { $0 == text } }
                }
                AddBubble(title: entry.tour.difficulty.isEmpty ? String(localized: "Add") : "") { tourUI.showsDifficulty = true }
                    .accessibilityLabel("Add difficulty")
                    .accessibilityIdentifier("tour.addDifficulty")
            }
            Divider()
            labelledBubbles("Huts") {
                ForEach(Array(entry.tour.huts.enumerated()), id: \.offset) { _, hut in
                    TagBubble(text: hut.displayName, systemImage: "house.lodge") {
                        entry.tour.huts.removeAll { $0 == hut }
                    }
                }
                AddBubble(title: entry.tour.huts.isEmpty ? String(localized: "Hut or place to eat") : "") { tourUI.showsHutPicker = true }
                    .accessibilityLabel("Add hut or place to eat")
                    .accessibilityIdentifier("tour.addHut")
            }
        }
    }

    private func labelledBubbles<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        // The title above the bubbles, like the tiles' titles (a column beside them broke long words).
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            FlowLayout { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
    }

    /// The notes as they read; tap to write (full screen).
    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                editsNotes = true
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Group {
                        // Photos show above; their links stay in the text, for other Markdown apps.
                        let notes = EntryPhotos.text(of: entry.notes)
                        if notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Write about the day…").foregroundStyle(.secondary)
                        } else {
                            MarkdownPreview(text: notes).foregroundStyle(.primary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "square.and.pencil")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.alpine)
                }
                .padding(18)
                .frame(minHeight: 60)
                .editorCard()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text("Saved as Markdown, also editable in the Files app (\(stored.fileName)).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
        .padding(.horizontal, 16)
    }

    /// A stored value (metres, km) shown and typed in the display unit.
    private func converted(_ binding: Binding<Double?>, _ toDisplay: @escaping @MainActor (Double) -> Double,
                           _ fromDisplay: @escaping @MainActor (Double) -> Double) -> Binding<Double?> {
        Binding(get: { binding.wrappedValue.map(toDisplay) }, set: { binding.wrappedValue = $0.map(fromDisplay) })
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
        let onMap = stored.mapPeaks(entry.peaks)
        if !onMap.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                ShowOnMapButton(peaks: onMap, show: showOnMap)
            }
        }
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Done") {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
    }

    // MARK: Map

    private func showOnMap(_ item: MapPeak) {
        save(rename: false)
        model.circleOnMap(item.peak, resolvedID: item.resolvedID)
    }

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
        let book = model.peakBook, stem = stored.stem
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
                error = String(localized: "\(failed) photos couldn't be loaded.")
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
    var title = String(localized: "Add peak")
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
                    PeakSearchPlaceLabel(peak: peak)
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
            PeakDatabase.search(text, in: databases, includeWorld: true)
        }.value
        guard !Task.isCancelled else { return }
        results = found
    }

    private func pick(_ peak: PeakEntry.Peak) {
        onPick(peak)
        dismiss()
    }
}
