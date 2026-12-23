import PeakerKit
import SwiftUI

// The import of a history of tours: pick a source, watch it being read, review, done (`HistoryImporter`).

struct HistoryImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var importer: HistoryImporter
    @State private var pickingFiles = false

    /// - Parameter importer: one that already read something (the automatic check's new tours); nil starts afresh.
    init(importer: HistoryImporter? = nil) {
        _importer = State(initialValue: importer ?? HistoryImporter())
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(importer.isAutomatic ? "New Tours" : importer.isOpenedFile ? "Import Tour" : "Import History")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if importer.phase == .importing {
                            // Closing now would leave the entries written so far without saying how many.
                            Button("Stop", systemImage: "stop.fill") { importer.stop() }
                        } else {
                            Button(importer.phase == .done ? "Done" : importer.isAutomatic ? "Later" : "Cancel",
                                   systemImage: "xmark") {
                                importer.cancel()
                                dismiss()
                            }
                        }
                    }
                }
                .fileImporter(isPresented: $pickingFiles, allowedContentTypes: HistoryFiles.types,
                              allowsMultipleSelection: true) { result in
                    if case .success(let urls) = result, !urls.isEmpty { importer.scanFiles(urls, app: model) }
                }
                .alert("Couldn't read the history",
                       isPresented: Binding(get: { importer.error != nil }, set: { if !$0 { importer.dismissError() } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(importer.error ?? "")
                }
        }
        .interactiveDismissDisabled(importer.phase != .start && importer.phase != .done)
        // Reading thousands of workouts takes minutes; the screen stays on meanwhile (a locked iPhone pauses Apple
        // Health).
        .onChange(of: importer.phase, initial: true) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .scanning || phase == .importing
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder
    private var content: some View {
        switch importer.phase {
        case .start:
            HistorySourceList(importer: importer, pickFiles: { pickingFiles = true },
                              readHealth: { importer.scanHealth(app: model) },
                              readPhotos: { importer.scanPhotos(app: model) })
        case .scanning:
            HistoryScanProgress(importer: importer)
        case .review:
            HistoryReview(importer: importer)
        case .importing:
            VStack(spacing: 16) {
                ProgressView(value: Double(importer.processed), total: Double(max(1, importer.importTotal)))
                Text("Writing \(importer.processed) of \(importer.importTotal) tours…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(32)
        case .done:
            ContentUnavailableView {
                Label("^[\(importer.imported) tour](inflect: true) imported", systemImage: "checkmark.circle")
            } description: {
                if importer.notSaved > 0 {
                    Text("\(importer.notSaved) couldn't be saved.")
                    Text("The next import tries them again.")
                } else if importer.source == .photos {
                    Text("They're in your peak book.")
                } else {
                    Text("They're in your peak book, with their tracks.")
                }
            } actions: {
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .tint(.green)
            }
        }
    }
}

/// Where the history comes from, with how to get each service's data out.
private struct HistorySourceList: View {
    @Environment(AppModel.self) private var model
    @Bindable var importer: HistoryImporter
    let pickFiles: () -> Void
    let readHealth: () -> Void
    let readPhotos: () -> Void

    var body: some View {
        @Bindable var settings = model.settings
        let log = model.imports.log
        List {
            Section {
                Button(action: pickFiles) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Files, Folder or ZIP")
                            Text("GPX, FIT, TCX or KML; a Strava or Garmin export as it comes")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "folder") }
                }
                if HealthHistory.isAvailable {
                    Button(action: readHealth) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Apple Health")
                                Text("Workouts with a route, from your Apple Watch, iPhone or other apps")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "heart.text.square") }
                    }
                }
                Button(action: readPhotos) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Photo library")
                            Text("Summits you took photos on, from the photos' place, date and height. Nothing leaves your iPhone.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "photo.on.rectangle.angled") }
                }
            } footer: {
                Text("Every tour becomes a peak book entry with its track, ascent, distance and times, and the peaks it passes (in the countries you downloaded). Hikes and ski tours without a summit come in too. You review the list first; tours already in your peak book are left out.")
            }

            if !log.isEmpty {
                Section {
                    Toggle("Only new tours", isOn: $importer.skipsSeen)
                } footer: {
                    if let last = log.lastImport {
                        Text("Last import: \(last.formatted(date: .abbreviated, time: .shortened)). Tours you reviewed before (imported or not) are skipped, so reading is quick. Turn off to read everything again.")
                    }
                }
            }

            if HealthHistory.isAvailable {
                Section {
                    Toggle("Check Apple Health for new tours", isOn: $settings.autoImportHealth)
                        .onChange(of: settings.autoImportHealth) { _, on in
                            if on { Task { await model.imports.enableAutomatic(app: model) } }
                        }
                } footer: {
                    Text("When you open Peaker, it looks for new workouts with a route and shows what it would import, so you choose.")
                }
            }

            Section("From other apps") {
                HelpRow(title: "Strava", systemImage: "arrow.down.doc",
                        text: "On strava.com: Settings › My Account › Download or Delete Your Account › Request Your Archive. Save the ZIP from the email to Files and pick it here, as it is.")
                HelpRow(title: "komoot", systemImage: "map",
                        text: "komoot has no export of all tours. Connect komoot to Apple Health (Profile › Settings) and its recorded tours come in with Apple Health, or download single tours as GPX on komoot.com.")
                HelpRow(title: "Garmin Connect", systemImage: "applewatch",
                        text: "On garmin.com: Account › Data Management › Export Your Data. Pick the ZIP here; the activity files inside are found.")
                HelpRow(title: "Other apps", systemImage: "square.and.arrow.up",
                        text: "Export GPX files (most apps can, one tour at a time) into a folder in Files and pick the folder.")
            }
        }
    }
}

private struct HelpRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let text: LocalizedStringKey

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: systemImage) }
    }
}

private struct HistoryScanProgress: View {
    let importer: HistoryImporter

    var body: some View {
        let withSummit = importer.candidates.count(where: { !$0.peaks.isEmpty })
        VStack(spacing: 16) {
            ProgressView()
            if importer.source != .photos {  // their climbs are found all at once, at the end
                Text("^[\(importer.candidates.count) tour](inflect: true) found, \(withSummit) with a summit")
                    .font(.subheadline)
                    .monospacedDigit()
            }
            Group {
                if importer.source == .photos {
                    Text("Looking for photos taken on a summit.")
                } else {
                    Text("Reading the tracks and looking for the peaks they pass. A long history takes a few minutes.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            if importer.source != .photos {
                Button("Stop and Review") { importer.stop() }
                    .buttonStyle(.glass)
            } else {
                Button("Cancel") { importer.stop() }
                    .buttonStyle(.glass)
            }
        }
        .padding(32)
    }
}

private struct HistoryReview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Bindable var importer: HistoryImporter
    @State private var showsAll = false
    @State private var filter = Filter.all
    /// What was selected when `filter` was chosen: a tour switched on or off stays where it is until then.
    @State private var filtered: Set<String> = []

    @State private var tourFilter = TourFilter()
    @State private var showsFilter = false
    @AppStorage("importSorting") private var sorting = TourSorting.date
    @Environment(\.locale) private var locale

    private enum Filter { case all, selected, unselected }

    private func item(_ c: HistoryCandidate) -> TourFilter.Item {
        model.tourPlaces.item(day: c.day, edited: nil, spots: TourPlaces.spots(of: c, language: model.settings.peakLanguage))
    }

    private var shown: [HistoryCandidate] {
        // An opened file always shows (a run without a summit too).
        let all = showsAll || importer.isOpenedFile ? importer.candidates : importer.candidates.filter(\.isShownByDefault)
        let picked = switch filter {
        case .all: all
        case .selected: importer.candidates.filter { filtered.contains($0.id) }
        case .unselected: all.filter { !filtered.contains($0.id) }
        }
        return tourFilter.isActive ? picked.filter { tourFilter.matches(item($0)) } : picked
    }

    private var filterBinding: Binding<Filter> {
        Binding(get: { filter }, set: { new in
            filtered = importer.selected
            withAnimation { filter = new }
        })
    }

    var body: some View {
        @Bindable var settings = model.settings
        let shown = self.shown
        List {
            Section {
                if importer.candidates.count > 1 {
                    Picker("Show", selection: filterBinding) {
                        Text("All").tag(Filter.all)
                        Text("Selected").tag(Filter.selected)
                        Text("Not selected").tag(Filter.unselected)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("import.filter")
                }
                if importer.source == .photos {
                    Toggle("Add photos to the entries", isOn: $settings.attachesSummitPhotos)
                } else if !importer.isOpenedFile {
                    Toggle("Show all activities", isOn: $showsAll.animation())
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if importer.source == .photos, !settings.loadsLibraryPhotos {
                        Text("Entries link to the photos in your library, without copies. A photo you delete there is gone from the entry too.")
                    }
                    Text(summary)
                    if tourFilter.isActive {
                        let hidden = importer.selected.subtracting(shown.map(\.id)).count
                        if hidden > 0 {
                            Text("Selected but not in this list: \(hidden). They are imported too.").foregroundStyle(.orange)
                        }
                    }
                    // Why some couldn't be read, most frequent first.
                    let reasons = importer.failures.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                    ForEach(Array(reasons.prefix(5)), id: \.key) { item in
                        Text(verbatim: "\(item.value) × \(item.key)")
                    }
                }
            }
            if shown.isEmpty, filter != .all || tourFilter.isActive {
                Text("No tours in this list.").foregroundStyle(.secondary)
            }
            ForEach(sections(shown)) { section in
                Section(section.title) {
                    ForEach(section.rows) { row($0) }
                }
            }
        }
        .overlay {
            if shown.isEmpty, filter == .all, !tourFilter.isActive {
                ContentUnavailableView("No tours found", systemImage: "point.bottomleft.forward.to.point.topright.scurvepath",
                                       description: Text(emptyMessage))
            }
        }
        .task(id: importer.candidates.count) {
            let language = model.settings.peakLanguage
            await model.tourPlaces.load(importer.candidates.flatMap { TourPlaces.spots(of: $0, language: language) },
                                        map: model.map)
        }
        .sheet(isPresented: $showsFilter) {
            TourFilterView(filter: $tourFilter, items: importer.candidates.map(item))
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Filter", systemImage: tourFilter.isActive ? "line.3.horizontal.decrease.circle.fill"
                                                                  : "line.3.horizontal.decrease.circle") { showsFilter = true }
                    .accessibilityIdentifier("import.filterButton")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu("Sort by", systemImage: "arrow.up.arrow.down") {
                    // From photos the kind of activity isn't known.
                    TourSortingPicker(sorting: $sorting.animation(),
                                      choices: TourSorting.importReview.filter { $0 != .activity || importer.source != .photos })
                }
                .accessibilityIdentifier("import.sort")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu("Select", systemImage: "checklist") {
                    Button("Select All Shown") { importer.selected.formUnion(shown.filter { !$0.isKnown }.map(\.id)) }
                    Button("Select None") { importer.selected.removeAll() }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            let count = importer.selected.count
            Button {
                if count == 0 {
                    // Nothing wanted: remember these as reviewed, so they aren't offered again.
                    importer.finishReview()
                    importer.cancel()
                    dismiss()
                } else {
                    importer.importSelected(into: model.peakBook, language: model.settings.peakLanguage,
                                            linksPhotos: model.settings.attachesSummitPhotos)
                }
            } label: {
                Group {
                    if count == 0 {
                        Text("Don't Import These")
                    } else {
                        Text("Import ^[\(count) Tour](inflect: true)")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            // The accent colour is white in dark mode: a prominent button needs its own colour, or its white label
            // disappears on a white button.
            .tint(count == 0 ? .gray : .green)
            .controlSize(.large)
            .disabled(importer.candidates.isEmpty)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
    }

    private typealias ReviewSection = TourSection<HistoryCandidate>

    @ViewBuilder
    private func row(_ row: ReviewSection.Row) -> some View {
        switch row {
        case .peak(_, let name, let count):
            TourPeakHeader(name: name, count: count)
        case .tour(let c):
            CandidateRow(candidate: c, isSelected: importer.selected.contains(c.id)) {
                if importer.selected.contains(c.id) { importer.selected.remove(c.id) } else { importer.selected.insert(c.id) }
            }
        }
    }

    private func sections(_ shown: [HistoryCandidate]) -> [ReviewSection] {
        switch sorting {
        case .place:
            return ReviewSection.byPlace(shown, items: shown.map(item), locale: locale)
        case .activity:
            let byKind = Dictionary(grouping: shown, by: \.kind.localizedSingularTitle)
            return byKind.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { ReviewSection($0, byKind[$0] ?? []) }
        case .date, .edited, .status, .tags:
            let noDate = String(localized: "No date")
            let byYear = Dictionary(grouping: shown) { $0.day.map { String($0.year) } ?? noDate }
            return byYear.keys.sorted { a, b in a == noDate ? false : b == noDate ? true : a > b }
                .map { ReviewSection($0, byYear[$0] ?? []) }
        }
    }

    private var emptyMessage: String {
        if !showsAll && !importer.candidates.isEmpty {
            return String(localized: "No hikes or tours, and none of the activities passes a peak of the countries you downloaded.")
        }
        if importer.skipped > 0 {
            return String(localized: "Nothing new since your last import.")
        }
        if importer.source == .photos {
            return importer.seesSomePhotos
                ? String(localized: "Peaker can only see the photos you shared with it, and none was taken on a summit.")
                : String(localized: "None of your photos was taken within 100 m of a peak, or they have no place.")
        }
        if importer.source == .health {
            return String(localized: "Apple Health has no workouts with a route, or Peaker may not read them: Settings › Health › Data Access & Devices › Peaker.")
        }
        return String(localized: "There were no tracks in what you picked.")
    }

    private var summary: String {
        let all = importer.candidates
        if importer.source == .photos { return photoSummary }
        let withSummit = all.count(where: { !$0.peaks.isEmpty })
        var parts = [String(localized: "\(all.count) tours found") + ", " + String(localized: "\(withSummit) with a summit.")]
        let known = all.count(where: { $0.isKnown })
        if known > 0 { parts.append(String(localized: "\(known) are already in your peak book.")) }
        if importer.failed > 0 {
            parts.append(String(localized: "\(importer.failed) couldn't be read."))
            parts.append(String(localized: "The next import tries them again."))
        }
        if importer.empty > 0 { parts.append(String(localized: "\(importer.empty) had no track (indoor activities).")) }
        if importer.skipped > 0 { parts.append(String(localized: "\(importer.skipped) read before were skipped.")) }
        if model.packs.installed.isEmpty { parts.append(String(localized: "Download countries to find the peaks on your tours.")) }
        return parts.joined(separator: " ")
    }

    private var photoSummary: String {
        let all = importer.candidates
        var parts = [String(localized: "Climbs found: \(all.count), in \(importer.photosRead) photos.")]
        let known = all.count(where: { $0.isKnown })
        if known > 0 { parts.append(String(localized: "\(known) are already in your peak book.")) }
        if !all.isEmpty { parts.append(String(localized: "Climbs that aren't clear are listed, but not selected.")) }
        if importer.homes > 0 {
            parts.append(String(localized: "Peaks where you took photos day and night, such as near your home, were left out."))
        }
        if importer.skipped > 0 { parts.append(String(localized: "\(importer.skipped) read before were skipped.")) }
        if importer.seesSomePhotos { parts.append(String(localized: "Peaker can only see the photos you shared with it.")) }
        return parts.joined(separator: " ")
    }
}

private struct CandidateRow: View {
    @Environment(AppModel.self) private var model
    let candidate: HistoryCandidate
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        let settings = model.settings
        let c = candidate
        Button(action: toggle) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title(language: settings.peakLanguage))
                        .lineLimit(1)
                    Text(details)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let doubt {
                        Text(doubt).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 4)
                if let photo = c.photos?.picks(limit: 1).first {
                    LibraryPhotoThumbnail(id: photo.id)
                        .frame(width: 44, height: 44)
                        .clipShape(.rect(cornerRadius: 8))
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: c.kind.systemImage)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(c.kind.localizedSingularTitle)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var details: String {
        let settings = model.settings
        let c = candidate
        var parts: [String] = []
        if let noon = c.day?.noon { parts.append(noon.formatted(date: .abbreviated, time: .omitted)) }
        if let up = c.stats.ascent { parts.append("⬆️" + settings.ascent(up)) }
        if c.stats.distance > 0 { parts.append(settings.tourDistance(c.stats.distance)) }
        if let hut = c.huts.first {
            parts.append("🛖 " + hut.displayName(language: settings.peakLanguage) + (c.huts.count > 1 ? " +\(c.huts.count - 1)" : ""))
        }
        if let photos = c.photos { parts.append(String(localized: "\(photos.matches.count) photos")) }
        if c.isKnown { parts.append(String(localized: "in peak book")) } else if let origin = c.origin { parts.append(origin) }
        return parts.joined(separator: " · ")
    }

    /// Why a climb found in the photos isn't picked, the strongest reason first.
    private var doubt: String? {
        guard let photos = candidate.photos, !candidate.isKnown else { return nil }
        if candidate.hasEntryThatDay { return String(localized: "Your peak book has another entry from this day") }
        for doubt in SummitPhotos.Doubt.allCases where photos.doubts.contains(doubt) {
            switch doubt {
            case .often: return String(localized: "You took photos here on many days")
            case .lift: return String(localized: "There may be a lift or a road to the top")
            case .noHeight: return String(localized: "The photos have no height")
            case .onePhoto: return String(localized: "Only one photo")
            }
        }
        return nil
    }
}

extension ActivityKind {
    /// "Hike" in the user's language (the English name goes through the string catalog).
    var localizedSingularTitle: String { String(localized: String.LocalizationValue(singularTitle)) }
}
