import PeakerKit
import SwiftUI

/// One peak book entry to read: the day, the peaks, their tags and the 3D picture on top; for an entry about one
/// peak its facts (as on the peak's page, `PeakDetailView`); then the sections of `EntryStory` (tour, weather and
/// company, route, photos, notes). Edit opens `EntryEditorView`, which has the same layout.
struct EntryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The entry's file; follows a rename when the editor closes.
    @State private var fileName: String
    @State private var edits = false
    @State private var wasDeleted = false
    /// The peak's facts, for an entry about one peak.
    @State private var facts: PeakInfo?

    init(fileName: String) {
        _fileName = State(initialValue: fileName)
    }

    private var stored: StoredEntry? { model.peakBook.entries.first { $0.fileName == fileName } }

    var body: some View {
        Group {
            if let stored {
                content(stored)
            } else {
                ContentUnavailableView("Entry not found", systemImage: "doc.questionmark",
                                       description: Text("It was deleted or renamed in the Files app."))
            }
        }
        .sheet(isPresented: $edits, onDismiss: { if wasDeleted { dismiss() } }) {
            if let stored {
                NavigationStack {
                    EntryEditorView(stored: stored,
                                    onClose: { fileName = $0.fileName },
                                    onDelete: { wasDeleted = true })
                }
                .environment(model)
            }
        }
    }

    private func content(_ stored: StoredEntry) -> some View {
        let entry = stored.entry
        return ScrollView {
            VStack(spacing: 0) {
                DetailHeader(eyebrow: entry.eyebrow, title: title(stored), subtitle: subtitle(stored),
                             elevation: facts == nil ? entry.peaks.compactMap(\.elevation).max() : nil,
                             tags: entry.tags, subject: PeakPortraits.subject(of: entry),
                             photo: model.peakBook.firstPhoto(of: entry))
                if let facts {
                    PeakFactsCard(peak: facts)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }
                if model.peakBook.isConflictCopy(stored) {
                    Label("This entry was edited on two devices. This is the older version; the newer one is in your peak book too. Delete the one you don’t need.",
                          systemImage: "exclamationmark.icloud")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                }
                EntryStory(stored: stored) { edits = true }
                    .padding(.bottom, 32)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(stored) }
        .task(id: "\(entry.peaks.first?.id ?? "")-\(entry.peaks.count)-\(model.packs.version)") { loadFacts(stored) }
    }

    /// The peak's facts (height, prominence, place, position) for an entry about one peak.
    private func loadFacts(_ stored: StoredEntry) {
        let onMap = stored.mapPeaks(stored.entry.peaks)
        guard stored.entry.peaks.count == 1, let first = onMap.first else { facts = nil; return }
        facts = model.peakInfo(first.peak, resolvedID: first.resolvedID)
    }

    /// The entry's own title when it has one ("Zugspitze via Höllental", an imported "Hike" renamed), else the
    /// peaks.
    private func title(_ stored: StoredEntry) -> String {
        if let title = stored.entry.title { return title }
        let names = stored.entry.peaks.map(\.displayName)
        return names.isEmpty ? stored.stem : names.joined(separator: " · ")
    }

    /// The peaks, small under the title, when the title is the entry's own.
    private func subtitle(_ stored: StoredEntry) -> String? {
        guard stored.entry.title != nil, !stored.entry.peaks.isEmpty else { return nil }
        return stored.entry.peaks.map(\.displayName).joined(separator: " · ")
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private func toolbar(_ stored: StoredEntry) -> some ToolbarContent {
        let onMap = stored.mapPeaks(stored.entry.peaks)
        if onMap.isEmpty, let track = stored.entry.tour.track {
            // A tour without a peak: its track on the map, from the start.
            ToolbarItem(placement: .topBarTrailing) {
                Button("Show on Map", systemImage: "map") { model.showTrackOnMap(track) }
            }
        }
        if !onMap.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                ShowOnMapButton(peaks: onMap) { model.circleOnMap($0.peak, resolvedID: $0.resolvedID) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                PeakerButton(peaks: onMap) { item in
                    if let info = model.peakInfo(item.peak, resolvedID: item.resolvedID) {
                        model.viewFromSummit(info)
                    }
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Edit") { edits = true }
                .fontWeight(.semibold)
                .accessibilityIdentifier("entry.edit")
        }
    }
}

extension PeakEntry {
    /// "Climbed · 14 Aug 2026".
    var eyebrow: String {
        guard let date = date?.noon else { return status.title }
        return "\(status.title) · \(date.formatted(.dateTime.day().month(.abbreviated).year()))"
    }
}

// MARK: - Story

/// What an entry tells, in sections: the tour (track, numbers), weather and company, the route (activity
/// with its difficulty, huts), the photos and the notes. On the entry's page and, for each entry of a peak, on the peak's page. The
/// editor (`EntryEditorView`) has the same sections and cards, so editing doesn't move things around.
struct EntryStory: View {
    @Environment(AppModel.self) private var model
    let stored: StoredEntry
    let onEdit: () -> Void
    @State private var viewedPhoto: PhotoIndex?

    var body: some View {
        let entry = stored.entry
        let tour = entry.tour
        let settings = model.settings
        let photos = EntryPhotos.paths(in: entry.body).map(model.peakBook.photoURL)
        // The title is the page's heading: not again above the notes.
        let notes = EntryPhotos.text(of: entry.notes).trimmingCharacters(in: .whitespacesAndNewlines)
        let stats = TourStats.numbers(tour, settings: settings)
        let moving = TourStats.separateMovingTime(tour)
        let weather = TourSummary.weather(tour, settings: settings, names: true)
        VStack(spacing: EntryLayout.sectionSpacing) {
            if tour.track != nil || !stats.isEmpty {
                EntrySection(String(localized: "Tour")) {
                    VStack(spacing: 0) {
                        if let path = tour.track {
                            TrackRow(path: path, showsName: false)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                            if !stats.isEmpty { Divider().padding(.horizontal, 12) }
                        }
                        if !stats.isEmpty { TourStatsRow(stats: stats) }
                        if let moving {
                            Divider().padding(.horizontal, 12)
                            Label("\(moving) moving", systemImage: "figure.walk")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                        }
                    }
                    .entryCard()
                }
            }
            if weather != nil || !entry.companions.isEmpty {
                EntrySection(String(localized: "Weather & company")) {
                    VStack(spacing: 0) {
                        if let weather {
                            IconRow(systemImage: "sun.max", tint: .orange) {
                                EntryLayout.valueLabel(weather, subtitle: String(localized: "Weather"))
                            }
                        }
                        if weather != nil && !entry.companions.isEmpty { Divider().padding(.leading, 44) }
                        if !entry.companions.isEmpty {
                            IconRow(systemImage: "person.2", tint: Color.alpine) {
                                FlowLayout(spacing: 6, lineSpacing: 6) {
                                    ForEach(Array(entry.companions.enumerated()), id: \.offset) { _, name in
                                        TagBubble(text: name, person: TagBubble.color(for: name))
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .entryCard()
                }
            }
            if !entry.activities.isEmpty || !tour.difficulty.isEmpty || !tour.huts.isEmpty || tour.effort != nil {
                EntrySection(String(localized: "Route")) {
                    RouteRows(entry: entry).entryCard()
                }
            }
            if !photos.isEmpty {
                EntrySection(String(localized: "Photos")) {
                    PhotoStrip(urls: photos) { viewedPhoto = PhotoIndex(index: $0) }
                }
            }
            if !notes.isEmpty {
                EntrySection(String(localized: "Notes")) {
                    MarkdownPreview(text: notes)
                        .padding(18)
                        .entryCard()
                }
            }
            if tour.isEmpty && photos.isEmpty && notes.isEmpty && entry.companions.isEmpty
                && entry.tags.isEmpty {
                // Like the peak page's "Add to your peak book": full width, centred.
                Button(action: onEdit) {
                    Label("Add the tour, photos and notes", systemImage: "plus")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(Color.alpine)
                .controlSize(.large)
                .padding(.horizontal, 16)
                .accessibilityIdentifier("entry.addDetails")
            }
        }
        .padding(.top, EntryLayout.sectionSpacing)
        .fullScreenCover(item: $viewedPhoto) { viewed in
            PhotoViewer(urls: photos, selection: viewed.index)
        }
    }
}

/// Measures shared by the entry page and the editor, so both line up.
enum EntryLayout {
    static let sectionSpacing: CGFloat = 24

    /// A value with what it is below it, small (in an `IconRow`).
    @MainActor
    static func valueLabel(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
            Text(subtitle).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Tour numbers

/// The tour's numbers (ascent, descent, distance, time) for the row on the entry page.
enum TourStats {
    struct Stat {
        var icon: String
        var value: String
        var unit: String
        var accessibility: String
    }

    /// The moving time, for its own line, when the total time is there too and differs from it.
    static func separateMovingTime(_ tour: PeakEntry.Tour) -> String? {
        guard let m = tour.movingTime, let t = tour.time, m != t else { return nil }
        return TourValues.formatMinutes(m)
    }

    @MainActor
    static func numbers(_ tour: PeakEntry.Tour, settings: AppSettings) -> [Stat] {
        var stats: [Stat] = []
        let unit = settings.elevationUnit
        if let a = tour.ascent {
            let v = Int(settings.elevationValue(a).rounded()).formatted()
            stats.append(Stat(icon: "arrow.up.right", value: v, unit: unit, accessibility: String(localized: "Ascent \(v) \(unit)")))
        }
        if let d = tour.descent {
            let v = Int(settings.elevationValue(d).rounded()).formatted()
            stats.append(Stat(icon: "arrow.down.right", value: v, unit: unit, accessibility: String(localized: "Descent \(v) \(unit)")))
        }
        if let km = tour.distance {
            let d = settings.distanceValue(km)
            let v = d < 100 ? d.formatted(.number.precision(.fractionLength(1))) : Int(d.rounded()).formatted()
            stats.append(Stat(icon: "arrow.left.and.right", value: v, unit: settings.distanceUnit,
                              accessibility: String(localized: "Distance \(v) \(settings.distanceUnit)")))
        }
        if let minutes = tour.time ?? tour.movingTime {
            let v = TourValues.formatMinutes(minutes)
            stats.append(Stat(icon: "clock", value: v, unit: "h",
                              accessibility: tour.time == nil ? String(localized: "Moving time \(v) hours") : String(localized: "Time \(v) hours")))
        }
        return stats
    }
}

/// The numbers side by side, as the editor's fields (`StatField`) lay them out.
private struct TourStatsRow: View {
    let stats: [TourStats.Stat]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(stats.enumerated()), id: \.offset) { index, stat in
                if index > 0 { Divider().frame(height: 24) }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Image(systemName: stat.icon)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.alpine)
                    Text(stat.value)
                        .font(.headline.monospacedDigit())
                    Text(stat.unit)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 8)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(stat.accessibility)
            }
        }
        .padding(.horizontal, 6)
    }
}

// MARK: - Photos

/// The photos in a row that scrolls sideways; tap to view full screen. In the editor, touch and hold to remove.
struct PhotoStrip: View {
    let urls: [URL]
    var onRemove: ((Int) -> Void)? = nil
    let onOpen: (Int) -> Void

    static let height: CGFloat = 195

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                    Button {
                        onOpen(index)
                    } label: {
                        PhotoThumbnail(url: url, maxPixels: 800)
                            .frame(width: urls.count == 1 ? 358 : 260, height: Self.height)
                            .clipShape(.rect(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if let onRemove {
                            Button("Remove Photo", systemImage: "trash", role: .destructive) { onRemove(index) }
                        }
                    }
                    .accessibilityLabel("Photo \(index + 1) of \(urls.count)")
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollClipDisabled()
    }
}

// MARK: - Route

/// Activities with their difficulty, and huts, as rows in the Route section.
private struct RouteRows: View {
    @Environment(AppModel.self) private var model
    let entry: PeakEntry
    /// The hut page opened in the finder (on the map it goes on the book's path).
    @State private var opened: HutInfo?

    var body: some View {
        let graded = entry.gradedActivities
        let hasActivity = !graded.activities.isEmpty || !graded.others.isEmpty
        VStack(spacing: 0) {
            if let effort = entry.tour.effort {
                EffortRow(value: effort)
                if hasActivity || !entry.tour.huts.isEmpty { Divider().padding(.leading, 44) }
            }
            ForEach(graded.activities, id: \.kind) { activity in
                if activity.kind != graded.activities.first?.kind { Divider().padding(.leading, 44) }
                RouteRow(systemImage: activity.kind.systemImage, tint: Color.alpine, title: activity.localizedText,
                         subtitle: String(localized: "Activity"))
            }
            if !graded.others.isEmpty {
                if !graded.activities.isEmpty { Divider().padding(.leading, 44) }
                RouteRow(systemImage: "gauge.with.dots.needle.33percent", tint: .secondary,
                         title: graded.others.map(\.localizedText).joined(separator: " · "),
                         subtitle: String(localized: "Difficulty"))
            }
            ForEach(Array(entry.tour.huts.enumerated()), id: \.offset) { index, hut in
                if index > 0 || hasActivity { Divider().padding(.leading, 44) }
                let row = RouteRow(systemImage: "house.lodge", tint: Color.alpine, title: hut.displayName,
                                   subtitle: hut.elevation.map { String(localized: "Hut · \(model.settings.elevation($0))") } ?? String(localized: "Hut"))
                if hut.coordinate == nil {
                    row  // typed by hand: nothing more is known
                } else {
                    Button { open(hut) } label: {
                        HStack(spacing: 8) {
                            row
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .sheet(item: $opened) { HutDetailView(hut: $0) }
    }

    private func open(_ hut: PeakEntry.Peak) {
        guard let info = model.hutInfo(hut) else { return }
        if model.screen == .map { model.bookPath.append(.hut(info)) } else { opened = info }
    }
}

/// One route row (an activity, a hut): the symbol in a small box, the name and what it is. The editor adds a
/// remove button, so both pages look the same.
struct RouteRow: View {
    let systemImage: String
    let tint: Color
    let title: String
    let subtitle: String
    var onRemove: (() -> Void)?

    var body: some View {
        IconRow(systemImage: systemImage, tint: tint) {
            HStack(spacing: 14) {
                EntryLayout.valueLabel(title, subtitle: subtitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let onRemove {
                    Button(action: onRemove) {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Color(.tertiarySystemFill), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(title)")
                }
            }
        }
    }
}
