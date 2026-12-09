import PeakerKit
import PhotosUI
import SwiftUI
import UIKit

/// Edit one peak book entry, laid out like the entry page (`EntryView`) with every value editable in place:
/// status and date in the line above the title, the peaks and their tags, the peak's facts, then the same
/// sections as the page (`EntryStory`): tour, weather and company, route, photos and notes. Saves as you type.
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
    @State private var addsPhotos = false
    @State private var viewedPhoto: PhotoIndex?
    /// The peak's facts, for an entry about one peak (as on the entry page).
    @State private var facts: PeakInfo?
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
            VStack(spacing: 0) {
                header
                if let facts {
                    PeakFactsCard(peak: facts)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }
                // As the entry page's sections (`EntryStory`), at the same places.
                VStack(spacing: EntryLayout.sectionSpacing) {
                    if entry.status != .planned { tourSection }
                    companySection
                    if entry.status != .planned { routeSection }
                    photosSection
                    notesSection
                    Button("Delete Entry", role: .destructive) { confirmsDelete = true }
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .editorCard(cornerRadius: 14)
                        .padding(.horizontal, 16)
                }
                .padding(.top, EntryLayout.sectionSpacing)
            }
            .padding(.bottom, 32)
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .modifier(TourSheets(entry: $entry, ui: $tourUI, stem: stored.stem))
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task(id: "\(entry.peaks.first?.id ?? "")-\(entry.peaks.count)-\(model.packs.version)") { loadFacts() }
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
            // Covered by the notes editor or a photo: still open, so keep the file name.
            let closes = !editsNotes && viewedPhoto == nil
            let saved = save(rename: closes)
            if closes, !isDeleted { onClose?(saved) }
        }
    }

    private var navigationTitle: String {
        entry.title ?? entry.peaks.first?.displayName ?? (entry.status == .planned ? String(localized: "Wishlist") : String(localized: "Entry"))
    }

    // MARK: Parts

    private var settings: AppSettings { model.settings }

    /// Laid out like the entry page's header (`DetailHeader`): status and date in its small line on top, the
    /// title in big, the peaks small below it and the tags, with the peak's 3D picture beside them.
    private var header: some View {
        let subject = PeakPortraits.subject(of: entry)
        return HStack(alignment: .bottom, spacing: 4) {
            VStack(alignment: .leading, spacing: 6) {
                eyebrow
                titleField
                peaksRow
                tagsRow
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 10)
            if let subject, let image = model.portraits.image(for: subject) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 140, height: 140)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .task(id: "\(subject.map(PeakPortraits.key) ?? "")-\(model.packs.version)") {
            if let subject { model.portraits.request(subject) }
        }
    }

    /// The page's "Climbed · 14 Aug 2026", both parts editable: the status from a menu, the date from the
    /// calendar (only set when picked: no "today").
    private var eyebrow: some View {
        HStack(spacing: 6) {
            Menu {
                Picker("Status", selection: statusBinding) {
                    ForEach(PeakEntry.Status.allCases, id: \.self) { status in
                        Text(status.title).tag(status)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(entry.status.title)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold))
                }
                .editableUnderline()
            }
            .accessibilityLabel("Status")
            .accessibilityValue(entry.status.title)
            .accessibilityIdentifier("entry.status")
            Text(verbatim: "·").foregroundStyle(.tertiary)
            Button {
                picksDate = true
            } label: {
                Text(entry.date?.noon?.formatted(.dateTime.day().month(.abbreviated).year())
                     ?? (entry.status == .planned ? String(localized: "Set planned date") : String(localized: "Set date")))
                    .editableUnderline()
            }
            .accessibilityIdentifier("entry.date")
        }
        .font(.footnote.weight(.semibold))
        .textCase(.uppercase)
        .kerning(0.6)
        .foregroundStyle(Color.alpine)
        .buttonStyle(.plain)
    }

    /// The entry's title (its `# ` heading), in big as on the page. Without one the page shows the peaks there,
    /// so they are the placeholder; a tour without a peak is known by it alone ("Hike" after an import).
    private var titleField: some View {
        let peaks = entry.peaks.map(\.displayName).joined(separator: " · ")
        return TextField(peaks.isEmpty ? String(localized: "Title") : peaks, text: $titleText, axis: .vertical)
            .font(.system(size: 32, weight: .heavy))
            .kerning(-0.8)
            .lineLimit(1...3)
            .submitLabel(.done)
            .editableUnderline()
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

    /// The peaks, small under the title as on the page, each with a remove button.
    private var peaksRow: some View {
        FlowLayout(spacing: 8, lineSpacing: 6) {
            ForEach(Array(entry.peaks.enumerated()), id: \.offset) { _, peak in
                HStack(spacing: 5) {
                    Text(peak.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Button {
                        entry.peaks.removeAll { $0 == peak }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(Color(.tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(peak.displayName)")
                }
            }
            AddBubble(title: entry.peaks.isEmpty ? String(localized: "Add peak") : String(localized: "Peak")) { showsPeakPicker = true }
        }
    }

    /// The tags, as on the page.
    private var tagsRow: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(Array(entry.tags.enumerated()), id: \.offset) { _, tag in
                TagBubble(text: EntryTags.display(tag), tint: Color.alpine) { entry.tags.removeAll { $0 == tag } }
            }
            AddBubble(title: entry.tags.isEmpty ? String(localized: "Tag") : "") { showsTagPicker = true }
                .accessibilityLabel("Add tag")
                .accessibilityIdentifier("entry.addTag")
        }
    }

    /// Track, numbers and moving time, as the page's Tour section; Replace and Remove of the track in the
    /// section's menu (not below the profile, where the page has nothing).
    private var tourSection: some View {
        EntrySection(String(localized: "Tour")) {
            VStack(spacing: 0) {
                trackRow
                Divider().padding(.horizontal, 12)
                HStack(spacing: 0) {
                    StatField(title: "Ascent", systemImage: "arrow.up.right", unit: settings.elevationUnit,
                              decimals: 0, value: converted($entry.tour.ascent, settings.elevationValue,
                                                            settings.metres(fromElevation:)))
                    Divider().frame(height: 24)
                    StatField(title: "Descent", systemImage: "arrow.down.right", unit: settings.elevationUnit,
                              decimals: 0, value: converted($entry.tour.descent, settings.elevationValue,
                                                            settings.metres(fromElevation:)))
                    Divider().frame(height: 24)
                    StatField(title: "Distance", systemImage: "arrow.left.and.right", unit: settings.distanceUnit,
                              decimals: 1, value: converted($entry.tour.distance, settings.distanceValue,
                                                            settings.kilometres(fromDistance:)))
                    Divider().frame(height: 24)
                    timeField
                }
                .padding(.horizontal, 6)
                Divider().padding(.horizontal, 12)
                Button {
                    tourUI.editsTime = .moving
                } label: {
                    Group {
                        if let moving = entry.tour.movingTime {
                            Label("\(TourValues.formatMinutes(moving)) moving", systemImage: "figure.walk")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("+ moving time").foregroundStyle(Color.alpine)
                        }
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .entryCard()
        } accessory: {
            if entry.tour.track != nil {
                Menu {
                    Button("Replace track", systemImage: "arrow.triangle.2.circlepath") { tourUI.importsTrack = true }
                    Button("Remove", systemImage: "trash", role: .destructive) { entry.tour.track = nil }
                } label: {
                    if tourUI.importing {
                        ProgressView()
                    } else {
                        Image(systemName: "ellipsis.circle").font(.body.weight(.semibold))
                    }
                }
                .accessibilityLabel("Track")
            }
        }
    }

    /// The total time, in the numbers' row; tap for the wheels.
    private var timeField: some View {
        Button {
            tourUI.editsTime = .total
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Image(systemName: "clock")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.alpine)
                Text(verbatim: entry.tour.time.map(TourValues.formatMinutes) ?? "–")
                    .font(.headline.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("h").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .editableUnderline()
            .padding(.horizontal, 8)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Time")
        .accessibilityIdentifier("tour.totalTime")
    }

    /// The track's profile as on the page; or the button to import one.
    @ViewBuilder
    private var trackRow: some View {
        if let path = entry.tour.track {
            TrackRow(path: path, showsName: false)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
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
            .padding(.horizontal, 16)
        }
    }

    /// Weather and companions, as the page's rows; for a wishlist entry only the companions.
    private var companySection: some View {
        let planned = entry.status == .planned
        return EntrySection(planned ? String(localized: "Companions") : String(localized: "Weather & company")) {
            VStack(spacing: 0) {
                if !planned {
                    Button {
                        tourUI.showsWeather = true
                    } label: {
                        IconRow(systemImage: "sun.max", tint: .orange) {
                            HStack {
                                if let weather = TourSummary.weather(entry.tour, settings: settings, names: true) {
                                    EntryLayout.valueLabel(weather, subtitle: String(localized: "Weather"))
                                } else {
                                    Text("Add weather")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.alpine)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tour.weather")
                    Divider().padding(.leading, 44)
                }
                IconRow(systemImage: "person.2", tint: Color.alpine) {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(Array(entry.companions.enumerated()), id: \.offset) { _, name in
                            TagBubble(text: name, person: TagBubble.color(for: name)) {
                                entry.companions.removeAll { $0 == name }
                            }
                        }
                        AddBubble(title: entry.companions.isEmpty ? String(localized: "Companion") : "") { showsCompanionPicker = true }
                            .accessibilityLabel("Add companion")
                            .accessibilityIdentifier("entry.addCompanion")
                    }
                }
            }
            .padding(.horizontal, 16)
            .entryCard()
        }
    }

    /// Difficulty and huts as the page's rows (with a remove button), then buttons to add more.
    private var routeSection: some View {
        EntrySection(String(localized: "Route")) {
            VStack(spacing: 0) {
                ForEach(Array(entry.tour.difficulty.enumerated()), id: \.offset) { index, text in
                    if index > 0 { Divider().padding(.leading, 44) }
                    RouteRow(systemImage: "gauge.with.dots.needle.33percent", tint: .secondary,
                             title: Difficulty(text).localizedText, subtitle: String(localized: "Difficulty")) {
                        entry.tour.difficulty.removeAll { $0 == text }
                    }
                }
                ForEach(Array(entry.tour.huts.enumerated()), id: \.offset) { index, hut in
                    if index > 0 || !entry.tour.difficulty.isEmpty { Divider().padding(.leading, 44) }
                    RouteRow(systemImage: "house.lodge", tint: Color.alpine, title: hut.displayName,
                             subtitle: hut.elevation.map { String(localized: "Hut · \(settings.elevation($0))") } ?? String(localized: "Hut")) {
                        entry.tour.huts.removeAll { $0 == hut }
                    }
                }
                if !entry.tour.difficulty.isEmpty || !entry.tour.huts.isEmpty { Divider() }
                FlowLayout {
                    AddBubble(title: String(localized: "Difficulty")) { tourUI.showsDifficulty = true }
                        .accessibilityLabel("Add difficulty")
                        .accessibilityIdentifier("tour.addDifficulty")
                    AddBubble(title: String(localized: "Hut or place to eat")) { tourUI.showsHutPicker = true }
                        .accessibilityLabel("Add hut or place to eat")
                        .accessibilityIdentifier("tour.addHut")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
            }
            .padding(.horizontal, 16)
            .entryCard()
        }
    }

    /// The photos as on the page (tap to view, touch and hold to remove); adding is the section's action, or the
    /// placeholder while there are none.
    private var photosSection: some View {
        EntrySection(String(localized: "Photos")) {
            if photoURLs.isEmpty {
                Button(action: pickPhotos) {
                    VStack(spacing: 6) {
                        if addsPhotos {
                            ProgressView()
                        } else {
                            Image(systemName: "photo.badge.plus").font(.title2)
                        }
                        Text("Add photos").font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(Color.alpine)
                    .frame(maxWidth: .infinity, minHeight: 110)
                    .overlay {
                        RoundedRectangle(cornerRadius: 18)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(addsPhotos)
                .padding(.horizontal, 16)
                .accessibilityIdentifier("entry.addPhotos")
            } else {
                PhotoStrip(urls: photoURLs, onRemove: { index in
                    if index < photoPaths.count { removePhoto(photoPaths[index]) }
                }, onOpen: { viewedPhoto = PhotoIndex(index: $0) })
            }
        } accessory: {
            if !photoURLs.isEmpty {
                Button(action: pickPhotos) {
                    if addsPhotos {
                        ProgressView()
                    } else {
                        Label("Add photos", systemImage: "plus")
                    }
                }
                .disabled(addsPhotos)
                .accessibilityIdentifier("entry.addPhotos")
            }
        }
    }

    private func pickPhotos() {
        if entry.date != nil { showsDayPhotos = true } else { showsPhotoPicker = true }
    }

    /// The notes as they read, in the page's card; tap to write (full screen).
    private var notesSection: some View {
        EntrySection(String(localized: "Notes")) {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    editsNotes = true
                } label: {
                    Group {
                        // Photos show above; their links stay in the text, for other Markdown apps.
                        let notes = EntryPhotos.text(of: entry.notes)
                        if notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Write about the day…").foregroundStyle(.secondary)
                        } else {
                            MarkdownPreview(text: notes).foregroundStyle(.primary)
                        }
                    }
                    .padding(18)
                    .entryCard()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("entry.notes")
                Text("Saved as Markdown, also editable in the Files app (\(stored.fileName)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
            }
        } accessory: {
            Button("Write", systemImage: "square.and.pencil") { editsNotes = true }
                .labelStyle(.iconOnly)
        }
    }

    /// The peak's facts (height, prominence, place) for an entry about one peak, as on the page.
    private func loadFacts() {
        let onMap = stored.mapPeaks(entry.peaks)
        guard entry.peaks.count == 1, let first = onMap.first else { facts = nil; return }
        facts = model.peakInfo(first.peak, resolvedID: first.resolvedID)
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
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Done") {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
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
