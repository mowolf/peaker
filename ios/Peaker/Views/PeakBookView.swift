import PeakerKit
import SwiftUI

/// The peak book: statistics, the wishlist and climbed peaks by year; a filter narrows it to climbed peaks or the
/// wishlist. Entries open in the editor.
struct PeakBookView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    enum Filter: String, CaseIterable, Identifiable {
        case all, climbed, wishlist
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "All entries"
            case .climbed: "Climbed"
            case .wishlist: "Wishlist"
            }
        }
        var icon: String {
            switch self {
            case .all: "book"
            case .climbed: "checkmark.circle"
            case .wishlist: "heart"
            }
        }
    }

    @State private var filter = Filter.all
    @State private var query = ""
    @State private var path: [String] = []
    @State private var pendingDelete: StoredEntry?
    @State private var error: String?

    var body: some View {
        NavigationStack(path: $path) {
            list
                .overlay { emptyState(isEmpty: shownEntries.isEmpty) }
                .navigationTitle("Peak book")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $query, prompt: "Peaks, notes, companions")
                .toolbar { toolbar }
                .navigationDestination(for: String.self) { editor(for: $0) }
                .modifier(DeleteConfirmation(pendingDelete: $pendingDelete, error: $error))
                .task { await model.peakBook.reload() }  // pick up edits made in the Files app
        }
    }

    // Parts of `body`, kept apart: as one expression it took Xcode over a second to type-check.

    private var shownEntries: [StoredEntry] { filtered(model.peakBook.entries) }

    private var list: some View {
        let book = model.peakBook
        return List {
            if filter != .wishlist && query.isEmpty && !book.entries.isEmpty {
                Section {
                    StatsCard(stats: PeakBookStats(book.entries.map { ($0.entry, $0.resolvedIDs) }))
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            ForEach(sections(shownEntries), id: \.title) { section in
                Section(section.title) {
                    ForEach(section.entries) { stored in
                        NavigationLink(value: stored.fileName) { BookRow(stored: stored) }
                            .swipeActions {
                                // Not role .destructive: that removes the row at once, while the entry is only
                                // deleted after the confirmation; the list then no longer matched its data (crash).
                                Button("Delete", systemImage: "trash") { pendingDelete = stored }
                                    .tint(.red)
                            }
                            .swipeActions(edge: .leading) {
                                if let peak = stored.entry.peaks.first, peak.coordinate != nil {
                                    Button("Map", systemImage: "map") {
                                        model.circleOnMap(peak, resolvedID: stored.resolvedIDs.first.flatMap { $0 })
                                    }
                                    .tint(.blue)
                                }
                            }
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", systemImage: "xmark") { dismiss() }
        }
        ToolbarItem(placement: .primaryAction) {
            // Like Mail's filter: the symbol is filled while a filter is on.
            Menu {
                Picker("Show", selection: $filter.animation()) {
                    ForEach(Filter.allCases) { Label($0.title, systemImage: $0.icon).tag($0) }
                }
            } label: {
                Label("Filter", systemImage: filter == .all ? "line.3.horizontal.decrease"
                                                             : "line.3.horizontal.decrease.circle.fill")
            }
            .accessibilityValue(filter.title)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button("New Entry", systemImage: "square.and.pencil", action: newEntry)
        }
    }

    @ViewBuilder
    private func editor(for fileName: String) -> some View {
        if let stored = model.peakBook.entries.first(where: { $0.fileName == fileName }) {
            EntryEditorView(stored: stored)
        } else {
            ContentUnavailableView("Entry not found", systemImage: "doc.questionmark",
                                   description: Text("It was deleted or renamed in the Files app."))
        }
    }

    // MARK: Content

    private struct BookSection {
        var title: String
        var entries: [StoredEntry]
    }

    /// On the wishlist: linked entries marked planned. Everything else counts as climbed (or notes).
    private static func isWish(_ stored: StoredEntry) -> Bool {
        stored.entry.status == .planned && stored.entry.isLinked
    }

    private func filtered(_ entries: [StoredEntry]) -> [StoredEntry] {
        entries.filter { stored in
            switch filter {
            case .all: break
            case .climbed: if Self.isWish(stored) { return false }
            case .wishlist: if !Self.isWish(stored) { return false }
            }
            return query.isEmpty || matches(stored, query)
        }
    }

    /// Climbed without a date first (so it isn't forgotten), then the wishlist, the years, other notes.
    private func sections(_ entries: [StoredEntry]) -> [BookSection] {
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
                noDate.append(stored)  // climbed, date still to pick: on top, so it isn't forgotten
            } else {
                undated.append(stored)
            }
        }
        var out = noDate.isEmpty ? [] : [BookSection(title: "Date not set", entries: noDate)]
        if !wishes.isEmpty { out.append(BookSection(title: "Wishlist", entries: wishes)) }
        out += byYear.keys.sorted(by: >).map { BookSection(title: String($0), entries: byYear[$0] ?? []) }
        if !undated.isEmpty { out.append(BookSection(title: "Other notes", entries: undated)) }
        return out
    }

    private func matches(_ stored: StoredEntry, _ query: String) -> Bool {
        let e = stored.entry
        let weather = e.tour.weather.map { WeatherCondition(word: $0)?.localizedName ?? $0 }
        let difficulty = e.tour.difficulty.flatMap { [$0, Difficulty($0).localizedText] }
        let haystack = ([stored.fileName, e.body] + e.peaks.map(\.displayName) + e.companions
            + e.tour.huts.map(\.displayName) + difficulty + weather).joined(separator: "\n")
        return haystack.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    @ViewBuilder
    private func emptyState(isEmpty: Bool) -> some View {
        if isEmpty {
            if !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if filter == .all {
                ContentUnavailableView("Your peak book is empty", systemImage: "book",
                                       description: Text("Tap a peak in the view to mark it as climbed or add it to your wishlist, or write a new entry."))
            } else if filter == .climbed {
                ContentUnavailableView("No climbs yet", systemImage: "mountain.2",
                                       description: Text("Tap a peak in the view and choose “Mark as climbed”, or write a new entry."))
            } else {
                ContentUnavailableView("Wishlist is empty", systemImage: "heart",
                                       description: Text("Tap a peak in the view and add it to your wishlist."))
            }
        }
    }

    private func newEntry() {
        let entry = filter == .wishlist
            ? PeakEntry(date: nil, status: .planned, peaks: [])
            : PeakEntry(date: nil, status: .summited, peaks: [])  // the date is picked in the editor
        do {
            let stored = try model.peakBook.create(entry, resolvedIDs: [])
            path.append(stored.fileName)
        } catch {
            self.error = error.localizedDescription
        }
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
private struct BookRow: View {
    @Environment(AppModel.self) private var model
    let stored: StoredEntry

    var body: some View {
        let entry = stored.entry
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(peaksText).font(.body.weight(.semibold)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let tour = TourSummary.line(entry.tour, settings: model.settings) {
                    Text(tour)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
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

    private var peaksText: String {
        let names = stored.entry.peaks.map(\.displayName)
        if names.isEmpty { return stored.entry.title ?? stored.fileName.replacingOccurrences(of: ".md", with: "") }
        return names.joined(separator: " · ")
    }

    private var subtitle: String {
        var parts: [String] = []
        if let date = stored.entry.date?.noon {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        } else if stored.entry.status != .planned && stored.entry.isLinked {
            parts.append("No date")
        }
        if stored.entry.status == .attempted { parts.append("Attempted") }
        if let title = stored.entry.title, title != peaksText { parts.append(title) }
        return parts.isEmpty ? (stored.entry.isLinked ? "No notes yet" : "Not linked to a peak") : parts.joined(separator: " · ")
    }

    private var icon: String {
        switch stored.entry.status {
        case .summited: "checkmark.circle.fill"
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

/// The peak book's summary: peaks climbed over a ridgeline, this year and summits, the highest peak, and this
/// year's ascent, distance and the wishlist. One card, one accent colour.
private struct StatsCard: View {
    @Environment(AppModel.self) private var model
    let stats: PeakBookStats

    /// Alpine green; lighter in dark mode so it reads on the dark card.
    private static let accent = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.45, green: 0.74, blue: 0.58, alpha: 1)
        : UIColor(red: 0.18, green: 0.42, blue: 0.31, alpha: 1) })

    var body: some View {
        let year = Calendar.current.component(.year, from: Date())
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
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(stats.peaksClimbed)")
                    .font(.system(size: 52, weight: .heavy).monospacedDigit())
                    .kerning(-1.5)
                Text(stats.peaksClimbed == 1 ? "peak climbed" : "peaks climbed")
                    .font(.headline)
            }
            Text("\(thisYear) this year · \(stats.summits) \(stats.summits == 1 ? "summit" : "summits")")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .background(alignment: .bottom) {
            Ridge(accent: Self.accent).frame(height: 78).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    /// This year's ascent and distance (once any entry has them) and the wishlist, side by side.
    private func metrics(year: Int) -> some View {
        var items: [(String, String)] = []
        if let ascent = stats.ascentPerYear[year] { items.append(("Ascent \(String(year))", model.settings.ascent(ascent))) }
        if let km = stats.distancePerYear[year] { items.append(("Distance", model.settings.tourDistance(km))) }
        items.append(("Wishlist", "\(stats.wishlist)"))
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

/// A flat ridgeline across the card's foot, its highest point marked.
private struct Ridge: View {
    let accent: Color
    /// Points (x 0…1, y 0…1 from the top) of the ridge.
    private static let points: [CGPoint] = [
        .init(x: 0, y: 0.74), .init(x: 0.11, y: 0.56), .init(x: 0.21, y: 0.67), .init(x: 0.33, y: 0.33),
        .init(x: 0.42, y: 0.49), .init(x: 0.55, y: 0.08), .init(x: 0.66, y: 0.44), .init(x: 0.74, y: 0.31),
        .init(x: 0.85, y: 0.59), .init(x: 1, y: 0.46),
    ]

    var body: some View {
        Canvas { context, size in
            let pts = Self.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            var line = Path()
            line.addLines(pts)
            var fill = line
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            context.fill(fill, with: .color(accent.opacity(0.12)))
            context.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            let top = pts[5]
            context.fill(Path(ellipseIn: CGRect(x: top.x - 3.5, y: top.y - 3.5, width: 7, height: 7)), with: .color(accent))
        }
    }
}
