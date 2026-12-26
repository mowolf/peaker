import PeakerKit
import SwiftUI

/// The peak book, as the content of the sheet on the map (or of the panel beside it): a header with search and actions, the statistics,
/// the filter chips, the wishlist and climbed peaks by year. Entries, the editor, peak cards and search are
/// pushed in the same stack (`AppModel.bookPath`), so the map behind the sheet can show what is open.
struct PeakBookView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isInBookPanel) private var isInPanel

    enum Filter: String, CaseIterable, Identifiable {
        case all, climbed, wishlist
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: String(localized: "All entries")
            case .climbed: String(localized: "Climbed")
            case .wishlist: String(localized: "Wishlist")
            }
        }
    }

    @State private var filter = Filter.all
    /// Only entries with this tag (a group of the user's own), or all.
    @State private var tag: String?
    /// By place, tour date and last edit (`TourFilterView`).
    @State private var tourFilter = TourFilter()
    @State private var showsFilter = false
    @AppStorage("bookSorting") private var sorting = TourSorting.date
    @Environment(\.locale) private var locale
    @State private var pendingDelete: StoredEntry?
    @State private var error: String?

    /// Down to the search bar (the sheet only).
    private var collapsed: Bool { !isInPanel && model.bookDetent == .bar }

    var body: some View {
        @Bindable var model = model
        let collapsed = collapsed
        NavigationStack(path: $model.bookPath) {
            list
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("book.overview")
            // The header (settings, search, new entry) is the overview's navigation bar, not a view above the
            // list: with the bar hidden here, every push brought it in afresh, first at the very top of the sheet
            // and then jumping down under the grabber. Now a push only swaps its buttons.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { BookToolbar(onSettings: { model.showSettings = true }, onNewEntry: newEntry) }
            .navigationDestination(for: AppModel.BookRoute.self) { route in
                switch route {
                case .entry(let fileName): EntryView(fileName: fileName)
                case .editor(let fileName): editor(for: fileName)
                case .peak(let visible): PeakDetailView(visible: visible, inSheet: true)
                case .hut(let hut): HutDetailView(hut: hut, inSheet: true)
                case .search: BookSearchView()
                }
            }
            .modifier(DeleteConfirmation(pendingDelete: $pendingDelete, error: $error))
            .modifier(BookTourFilter(filter: $tourFilter, isShown: $showsFilter,
                                     sortsByPlace: sorting == .place))
            .onChange(of: model.wantsNewEntry, initial: true) { _, wanted in
                guard wanted else { return }
                model.wantsNewEntry = false
                newEntry()
            }
            .task {
                // Pick up edits made in the Files app. At launch `AppModel.start` reads it: a second read would only
                // replace that one and start over.
                if model.peakBook.isLoaded { await model.peakBook.reload() }
            }
        }
        // Keep destination views mounted so a swipe preserves the entry, draft and search query.
        .opacity(collapsed ? 0 : 1)
        .allowsHitTesting(!collapsed)
        .accessibilityHidden(collapsed)
        .overlay {
            if collapsed {
                BookHeader(collapsed: true, onNewEntry: newEntry)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
            }
        }
    }

    // Parts of `body`, kept apart: as one expression it took Xcode over a second to type-check.

    private var shownEntries: [StoredEntry] { filtered(model.peakBook.entries) }

    private var list: some View {
        let book = model.peakBook
        let entries = shownEntries
        return List {
            if filter != .wishlist && tag == nil && !tourFilter.isActive && !book.entries.isEmpty {
                Section {
                    StatsCard(stats: PeakBookStats(book.entries.map { ($0.entry, $0.resolvedIDs) }))
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            if !book.entries.isEmpty {
                Section {
                    FilterRow(tags: book.knownTags, filter: $filter.animation(), tag: $tag.animation(),
                              tourFilter: $tourFilter.animation(), showsTourFilter: $showsFilter, sorting: $sorting.animation())
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            if !book.isLoaded, book.entries.isEmpty, !collapsed {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
            if book.isLoaded, entries.isEmpty, book.unreadable.isEmpty, !collapsed {
                Section { emptyState }
            }
            if !book.unreadable.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("\(book.unreadable.count) couldn't be read.", systemImage: "exclamationmark.triangle")
                        ForEach(book.unreadable, id: \.self) { name in
                            Text(verbatim: name).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            ForEach(sections(entries)) { section in
                Section(section.title) {
                    ForEach(section.rows) { row($0) }
                }
            }
        }
        .listSectionSpacing(.compact)
        .contentMargins(.top, 4, for: .scrollContent)
    }

    @ViewBuilder
    private func row(_ row: BookSection.Row) -> some View {
        switch row {
        case .peak(_, let name, let count):
            TourPeakHeader(name: name, count: count)
        case .tour(let stored):
            NavigationLink(value: AppModel.BookRoute.entry(stored.fileName)) { BookRow(stored: stored) }
                .swipeActions {
                    // Not role .destructive: that removes the row at once, while the entry is only
                    // deleted after the confirmation; the list then no longer matched its data (crash).
                    Button("Delete", systemImage: "trash") { pendingDelete = stored }
                        .tint(.red)
                }
        }
    }

    @ViewBuilder
    private func editor(for fileName: String) -> some View {
        if let stored = model.peakBook.entry(named: fileName) {
            EntryEditorView(stored: stored)
        } else {
            ContentUnavailableView("Entry not found", systemImage: "doc.questionmark",
                                   description: Text("It was deleted or renamed in the Files app."))
        }
    }

    // MARK: Content

    /// On the wishlist: linked entries marked planned. Everything else counts as climbed (or notes).
    private static func isWish(_ stored: StoredEntry) -> Bool {
        stored.entry.status == .planned && stored.entry.isLinked
    }

    private func filtered(_ entries: [StoredEntry]) -> [StoredEntry] {
        let starts = tourFilter.isActive ? model.mapTracks.starts : [:]
        return entries.filter { stored in
            if tourFilter.isActive, !tourFilter.matches(model.tourPlaces.item(of: stored, tracks: starts)) { return false }
            switch filter {
            case .all: break
            case .climbed: if Self.isWish(stored) { return false }
            case .wishlist: if !Self.isWish(stored) { return false }
            }
            if let tag, !EntryTags.contains(stored.entry.tags, tag) { return false }
            return true
        }
    }

    /// The wishlist, the years, other notes, then climbed without a date at the bottom.
    private typealias BookSection = TourSection<StoredEntry>

    private func sections(_ entries: [StoredEntry]) -> [BookSection] {
        switch sorting {
        case .place:
            let starts = model.mapTracks.starts
            return BookSection.byPlace(entries, items: entries.map { model.tourPlaces.item(of: $0, tracks: starts) },
                                       locale: locale)
        case .edited: return byEdit(entries)
        case .status: return byStatus(entries)
        case .tags: return byTag(entries)
        case .activity: return BookSection.byActivity(entries) { $0.entry.activities }
        case .date: return byDate(entries)
        }
    }

    /// The latest edit first.
    private func byEdit(_ entries: [StoredEntry]) -> [BookSection] {
        var rest = entries.sorted { $0.modified > $1.modified }[...]
        var out: [BookSection] = []
        for edited in [TourFilter.Edited.today, .last7Days, .last30Days] {
            var recent = TourFilter()
            recent.edited = edited
            let part = rest.prefix { recent.matches(TourFilter.Item(day: nil, edited: $0.modified, stops: [])) }
            rest = rest.dropFirst(part.count)
            if !part.isEmpty { out.append(BookSection(edited.title, Array(part))) }
        }
        if !rest.isEmpty { out.append(BookSection(String(localized: "Earlier"), Array(rest))) }
        return out
    }

    private func byStatus(_ entries: [StoredEntry]) -> [BookSection] {
        var climbed: [StoredEntry] = [], attempted: [StoredEntry] = [], wishes: [StoredEntry] = [], notes: [StoredEntry] = []
        for stored in entries {
            switch stored.entry.status {
            case .summited: climbed.append(stored)
            case .attempted: attempted.append(stored)
            case .planned: if Self.isWish(stored) { wishes.append(stored) } else { notes.append(stored) }
            }
        }
        return [BookSection(String(localized: "Climbed"), climbed), BookSection(String(localized: "Attempted"), attempted),
                BookSection(String(localized: "Wishlist"), wishes), BookSection(String(localized: "Other notes"), notes)]
            .filter { !$0.rows.isEmpty }
    }

    /// An entry shows under each of its tags.
    private func byTag(_ entries: [StoredEntry]) -> [BookSection] {
        var out = model.peakBook.knownTags.map { tag in
            BookSection(EntryTags.display(tag), entries.filter { EntryTags.contains($0.entry.tags, tag) }, id: "tag|\(tag)")
        }
        out.append(BookSection(String(localized: "No tags"), entries.filter { $0.entry.tags.isEmpty }))
        return out.filter { !$0.rows.isEmpty }
    }

    /// The wishlist, the years, other notes, then climbed without a date at the bottom.
    private func byDate(_ entries: [StoredEntry]) -> [BookSection] {
        var byYear: [Int: [StoredEntry]] = [:]
        var noDate: [StoredEntry] = []
        var wishes: [StoredEntry] = []
        var undated: [StoredEntry] = []
        for stored in entries {
            if Self.isWish(stored) {
                wishes.append(stored)
            } else if let year = stored.entry.date?.year {
                byYear[year, default: []].append(stored)
            } else if stored.entry.isLinked && stored.entry.status != .planned {
                noDate.append(stored)  // climbed, date still to pick
            } else {
                undated.append(stored)
            }
        }
        var out: [BookSection] = []
        if !wishes.isEmpty { out.append(BookSection(String(localized: "Wishlist"), wishes)) }
        out += byYear.keys.sorted(by: >).map { BookSection(String($0), byYear[$0] ?? []) }
        if !undated.isEmpty { out.append(BookSection(String(localized: "Other notes"), undated)) }
        if !noDate.isEmpty { out.append(BookSection(String(localized: "Date not set"), noDate)) }
        return out
    }

    /// Whether an entry mentions the text: peaks, notes, companions, tags, huts, activity, difficulty, weather.
    static func matches(_ stored: StoredEntry, _ query: String) -> Bool {
        let e = stored.entry
        let weather = e.tour.weather.map { WeatherCondition(word: $0)?.localizedName ?? $0 }
        let difficulty = e.tour.difficulty.flatMap { [$0, Difficulty($0).localizedText] }
        let haystack = ([stored.fileName, e.body] + e.peaks.map(\.displayName) + e.companions
            + e.tags.map(EntryTags.display)
            + e.tour.huts.map(\.displayName) + difficulty
            + e.activities.map(\.localizedSingularTitle) + weather).joined(separator: "\n")
        return haystack.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Keep the message in the list so it scrolls below the header and any filter rows.
    private var emptyState: some View {
        let copy = emptyStateCopy
        return VStack(alignment: .leading, spacing: 8) {
            Label(copy.title, systemImage: copy.icon)
                .font(.headline)
            if isInPanel || model.bookDetent == .full {
                Text(copy.description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var emptyStateCopy: (title: LocalizedStringKey, icon: String, description: LocalizedStringKey) {
        if tourFilter.isActive {
            return ("No tours in this list.", "line.3.horizontal.decrease", "Change or reset the filter to see more.")
        }
        if let tag {
            return ("No entries with \(EntryTags.display(tag))", "tag",
                    filter == .all ? "Add the tag to an entry in its editor." : "Tap “All” to see all entries.")
        }
        switch filter {
        case .all:
            return ("Your peak book is empty", "book",
                    "Tap a peak in the view to mark it as climbed or add it to your wishlist, or write a new entry. Tours from Strava, Garmin, Apple Health or GPX files: Settings › Import History.")
        case .climbed:
            return ("No climbs yet", "mountain.2",
                    "Tap a peak in the view and choose “Mark as climbed”, or write a new entry.")
        case .wishlist:
            return ("Wishlist is empty", "heart", "Tap a peak in the view and add it to your wishlist.")
        }
    }

    private func newEntry() {
        var entry = filter == .wishlist
            ? PeakEntry(date: nil, status: .planned, peaks: [])
            : PeakEntry(date: nil, status: .summited, peaks: [])  // the date is picked in the editor
        // For the UI test that rearranges photos: links are enough, the files needn't exist.
        if ProcessInfo.processInfo.arguments.contains("-UITestEntryPhotos") {
            entry.body = EntryPhotos.appending(["A", "B", "C"].map { "Photos/\($0).heic" }, to: entry.body)
        }
        do {
            let stored = try model.peakBook.create(entry, resolvedIDs: [])
            model.bookDetent = .full
            model.bookPath.append(.editor(stored.fileName))
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The sheet of the peak book's tour filter, and the places it needs.
private struct BookTourFilter: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var filter: TourFilter
    @Binding var isShown: Bool
    let sortsByPlace: Bool

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isShown) {
                let starts = model.mapTracks.starts
                TourFilterView(filter: $filter,
                               items: model.peakBook.entries.map { model.tourPlaces.item(of: $0, tracks: starts) },
                               showsEdited: true)
                    .task { await loadPlaces() }
            }
            .onChange(of: model.peakBook.entries) { loadIfNeeded() }
            .onChange(of: model.mapTracks.version) { loadIfNeeded() }
            .onChange(of: sortsByPlace, initial: true) { loadIfNeeded() }
    }

    private func loadIfNeeded() {
        if filter.isActive || isShown || sortsByPlace { Task { await loadPlaces() } }
    }

    private func loadPlaces() async {
        let starts = model.mapTracks.starts
        await model.tourPlaces.load(model.peakBook.entries.flatMap { TourPlaces.spots(of: $0, tracks: starts) },
                                    map: model.map)
    }
}

/// Asks before deleting an entry (swipe action); shows write errors.
private struct DeleteConfirmation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var pendingDelete: StoredEntry?
    @Binding var error: String?

    func body(content: Content) -> some View {
        content
            // An alert, not a confirmation dialog: on iOS 26 a dialog is a popover pinned to the list, and deleting
            // the row it points at while it closes crashed the app.
            .alert("Delete this entry?", isPresented: Binding(get: { pendingDelete != nil },
                                                              set: { if !$0 { pendingDelete = nil } }),
                   presenting: pendingDelete) { stored in
                Button("Delete", role: .destructive) { delete(stored) }
                Button("Cancel", role: .cancel) {}
            } message: { stored in
                Text("\(stored.fileName) will be deleted, with all its notes.")
            }
            .alert("Couldn't save", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
    }

    /// After the alert has closed, so the list changes only once nothing is presented over it.
    private func delete(_ stored: StoredEntry) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            do {
                try withAnimation { try model.peakBook.delete(stored) }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// One entry in the list: status, peaks, date or title, companions.
struct BookRow: View {
    @Environment(AppModel.self) private var model
    let stored: StoredEntry

    var body: some View {
        let entry = stored.entry
        HStack(spacing: 12) {
            picture
            VStack(alignment: .leading, spacing: 2) {
                Text(peaksText).font(.body.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let tour = TourSummary.line(entry, settings: model.settings) {
                    Text(tour)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if model.peakBook.isConflictCopy(stored) {
                    Label("Older version, edited on two devices", systemImage: "exclamationmark.icloud")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                if !entry.companions.isEmpty {
                    Label(entry.companions.joined(separator: ", "), systemImage: "person.2")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let e = entry.peaks.compactMap(\.elevation).max() {
                Text(model.settings.elevation(e))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The entry's picture with the status as a small badge; just the status symbol for a tour without peak and photo.
    @ViewBuilder
    private var picture: some View {
        let subject = PeakPortraits.subject(of: stored.entry), photo = model.peakBook.firstPhoto(of: stored.entry)
        if !PeakPicture.isEmpty(subject: subject, photo: photo, settings: model.settings) {
            PeakPicture(subject: subject, photo: photo, size: 52)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: icon)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(color)
                        .background(Circle().fill(Color(.secondarySystemGroupedBackground)).padding(-1.5))
                        .offset(x: 2, y: -2)
                }
                .padding(.vertical, -4)
                .accessibilityHidden(true)
        } else {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 52)
        }
    }

    /// The entry's own title when it has one, else the peaks (the peaks then go small in the line below).
    private var peaksText: String {
        if let title = stored.entry.title { return title }
        let names = stored.entry.peaks.map(\.displayName)
        if names.isEmpty { return stored.stem }
        return names.joined(separator: " · ")
    }

    private var subtitle: String {
        var parts: [String] = []
        if let date = stored.entry.date?.noon {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        } else if stored.entry.status != .planned && stored.entry.isLinked {
            parts.append(String(localized: "No date"))
        }
        if stored.entry.status == .attempted { parts.append(String(localized: "Attempted")) }
        if stored.entry.title != nil, !stored.entry.peaks.isEmpty {
            parts.append(stored.entry.peaks.map(\.displayName).joined(separator: " · "))
        }
        return parts.isEmpty ? (stored.entry.isLinked ? String(localized: "No notes yet") : String(localized: "Not linked to a peak")) : parts.joined(separator: " · ")
    }

    private var icon: String {
        switch stored.entry.status {
        // A tour without a summit (an imported hike): the tour book side of the peak book.
        case .summited: stored.entry.isLinked ? "checkmark.circle.fill" : "figure.hiking"
        case .attempted: "arrow.uturn.down.circle"
        case .planned: stored.entry.isLinked ? "heart.fill" : "doc.text"
        }
    }

    private var color: Color {
        switch stored.entry.status {
        case .summited: .green
        case .attempted: .orange
        case .planned: stored.entry.isLinked ? .pink : .secondary
        }
    }
}

/// The peak book's summary: peaks climbed with the highest peak in 3D beside it, this year and summits, the
/// highest peak's row, and this year's ascent, distance and the wishlist. One card, one accent colour.
private struct StatsCard: View {
    @Environment(AppModel.self) private var model
    let stats: PeakBookStats

    private static let accent = Color.alpine

    var body: some View {
        let year = Calendar.days.component(.year, from: Date())
        VStack(spacing: 0) {
            hero(year: year)
            if let highest = stats.highest, let e = highest.elevation {
                Divider()
                HStack(spacing: 12) {
                    Image(systemName: "mountain.2")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Self.accent)
                    Text("Highest").font(.subheadline).foregroundStyle(.secondary)
                    Text(highest.displayName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(model.settings.elevation(e)).font(.subheadline.weight(.semibold).monospacedDigit())
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }
            Divider()
            metrics(year: year)
        }
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
        .clipShape(.rect(cornerRadius: 22))
        .padding(.vertical, 4)
    }

    private func hero(year: Int) -> some View {
        let thisYear = stats.peaksPerYear[year] ?? 0
        let subject = stats.highest?.coordinate
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "\(stats.peaksClimbed)")
                        .font(.system(size: 52, weight: .heavy).monospacedDigit())
                        .kerning(-1.5)
                    Text(stats.peaksClimbed == 1 ? "peak climbed" : "peaks climbed")
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Text(verbatim: String(localized: "\(thisYear) this year") + " · " + String(localized: "\(stats.summits) summits"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            // The highest peak, in 3D.
            if let subject {
                PeakPicture(subject: subject, size: 112)
                    .padding(.vertical, -10)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
    }

    /// This year's ascent and distance (once any entry has them) and the wishlist, side by side.
    private func metrics(year: Int) -> some View {
        var items: [(String, String)] = []
        if let ascent = stats.ascentPerYear[year] { items.append((String(localized: "Ascent \(String(year))"), model.settings.ascent(ascent))) }
        if let km = stats.distancePerYear[year] { items.append((String(localized: "Distance"), model.settings.tourDistance(km))) }
        items.append((String(localized: "Wishlist"), "\(stats.wishlist)"))
        return HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.0).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(item.1)
                        .font(.headline.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, index == 0 ? 18 : 14)
                .padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What the list shows, as chips that scroll sideways: the filter by place and date, the sorting, all, climbed or the wishlist, then the user's tags.
/// Tap a chip again (or "All") to show everything.
private struct FilterRow: View {
    let tags: [String]
    @Binding var filter: PeakBookView.Filter
    @Binding var tag: String?
    @Binding var tourFilter: TourFilter
    @Binding var showsTourFilter: Bool
    @Binding var sorting: TourSorting

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterButton
                sortMenu
                chip(String(localized: "All"), selected: filter == .all && tag == nil && !tourFilter.isActive) {
                    filter = .all
                    tag = nil
                    tourFilter = TourFilter()
                }
                ForEach([PeakBookView.Filter.climbed, .wishlist]) { f in
                    chip(f.title, selected: filter == f) { filter = filter == f ? .all : f }
                }
                ForEach(tags, id: \.self) { t in
                    let selected = tag.map { EntryTags.contains([$0], t) } ?? false
                    chip(EntryTags.display(t), selected: selected) { tag = selected ? nil : t }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
        }
    }

    private var sortMenu: some View {
        Menu {
            TourSortingPicker(sorting: $sorting, choices: TourSorting.book)
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 34)
                .foregroundStyle(Color.primary)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .accessibilityLabel("Sort by")
        .accessibilityIdentifier("book.sort")
    }

    private var filterButton: some View {
        let isActive = tourFilter.isActive
        return Button { showsTourFilter = true } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 34)
                .foregroundStyle(isActive ? Color.white : Color.primary)
                .background(isActive ? Color.alpine : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filter")
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("book.filter")
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.alpine : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
