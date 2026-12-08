import PeakerKit
import SwiftUI

/// One peak book entry to read: the day, the peaks, their tags and the 3D picture on top; for an entry about one
/// peak its facts (as on the peak's page, `PeakDetailView`); a card with the track, the tour numbers, weather and
/// companions, difficulty and huts; then the photos and the notes. Edit opens `EntryEditorView`, which has the
/// same layout.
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
                             tags: entry.tags, subject: PeakPortraits.subject(of: entry))
                if let facts {
                    PeakFactsCard(peak: facts)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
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

/// What an entry tells: the summary card (track, tour numbers, weather, companions, difficulty, huts), the photos
/// and the notes. On the entry's page and, for each entry of a peak, on the peak's page.
struct EntryStory: View {
    @Environment(AppModel.self) private var model
    let stored: StoredEntry
    let onEdit: () -> Void
    @State private var viewedPhoto: PhotoIndex?

    var body: some View {
        let entry = stored.entry
        let photos = EntryPhotos.paths(in: entry.body).map(model.peakBook.photoURL)
        // The title is the page's heading: not again above the notes.
        let notes = EntryPhotos.text(of: entry.notes).trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = SummaryCard(entry: entry)
        VStack(spacing: 0) {
            if summary.hasContent {
                summary
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            VStack(spacing: 20) {
                if !photos.isEmpty {
                    PhotoStrip(urls: photos) { viewedPhoto = PhotoIndex(index: $0) }
                }
                if !notes.isEmpty {
                    MarkdownPreview(text: notes)
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
                        .padding(.horizontal, 16)
                }
                if entry.tour.isEmpty && photos.isEmpty && notes.isEmpty && entry.companions.isEmpty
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
            .padding(.top, 20)
        }
        .fullScreenCover(item: $viewedPhoto) { viewed in
            PhotoViewer(urls: photos, selection: viewed.index)
        }
    }
}

// MARK: - Summary card

/// The track's profile on top, the tour numbers side by side, weather and companions in a smaller line, then the
/// difficulty and huts as rows.
private struct SummaryCard: View {
    @Environment(AppModel.self) private var model
    let entry: PeakEntry

    var hasContent: Bool {
        let t = entry.tour
        return t.ascent != nil || t.descent != nil || t.distance != nil || t.time != nil || t.movingTime != nil
            || !t.weather.isEmpty || t.temperature != nil || !entry.companions.isEmpty
            || t.track != nil || !t.difficulty.isEmpty || !t.huts.isEmpty
    }

    var body: some View {
        let settings = model.settings
        let stats = numbers(settings)
        let weather = TourSummary.weather(entry.tour, settings: settings)
        let hasLine = weather != nil || !entry.companions.isEmpty || movingTime != nil
        VStack(spacing: 0) {
            // As in the editor: the track on top, the numbers, weather and companions, then difficulty and huts.
            if let path = entry.tour.track {
                TrackRow(path: path, showsName: false)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                if !stats.isEmpty || hasLine { Divider().padding(.horizontal, 12) }
            }
            if !stats.isEmpty {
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
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(stat.accessibility)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 14)
            }
            if hasLine {
                if !stats.isEmpty { Divider().padding(.horizontal, 12) }
                HStack(spacing: 14) {
                    if let weather {
                        Text(weather).monospacedDigit().lineLimit(1)
                    }
                    if let moving = movingTime {
                        Label("\(moving) moving", systemImage: "figure.walk")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !entry.companions.isEmpty {
                        Label(entry.companions.joined(separator: ", "), systemImage: "person.2")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: weather == nil ? .leading : .trailing)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .font(.footnote)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }
            if !entry.tour.difficulty.isEmpty || !entry.tour.huts.isEmpty {
                if !stats.isEmpty || hasLine || entry.tour.track != nil { Divider().padding(.horizontal, 12) }
                RouteRows(tour: entry.tour)
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
        .shadow(color: .black.opacity(0.10), radius: 12, y: 6)
    }

    private struct Stat {
        var icon: String
        var value: String
        var unit: String
        var accessibility: String
    }

    /// Shown in the small line when the total time is there too and differs from it.
    private var movingTime: String? {
        guard let m = entry.tour.movingTime, let t = entry.tour.time, m != t else { return nil }
        return TourValues.formatMinutes(m)
    }

    private func numbers(_ settings: AppSettings) -> [Stat] {
        let tour = entry.tour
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

// MARK: - Photos

/// The photos in a row that scrolls sideways; tap to view full screen.
private struct PhotoStrip: View {
    let urls: [URL]
    let onOpen: (Int) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 10) {
                ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                    Button {
                        onOpen(index)
                    } label: {
                        PhotoThumbnail(url: url, maxPixels: 800)
                            .frame(width: urls.count == 1 ? 358 : 260, height: urls.count == 1 ? 268 : 195)
                            .clipShape(.rect(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Photo \(index + 1) of \(urls.count)")
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollClipDisabled()
    }
}

// MARK: - Route

/// Difficulty and huts as rows, at the end of the stats card.
private struct RouteRows: View {
    @Environment(AppModel.self) private var model
    let tour: PeakEntry.Tour

    var body: some View {
        VStack(spacing: 0) {
            if !tour.difficulty.isEmpty {
                row(systemImage: "gauge.with.dots.needle.33percent", tint: .secondary,
                    title: tour.difficulty.map { Difficulty($0).localizedText }.joined(separator: " · "),
                    subtitle: String(localized: "Difficulty"))
                if !tour.huts.isEmpty { Divider().padding(.leading, 44) }
            }
            ForEach(Array(tour.huts.enumerated()), id: \.offset) { index, hut in
                if index > 0 { Divider().padding(.leading, 44) }
                row(systemImage: "house.lodge", tint: Color.alpine, title: hut.displayName,
                    subtitle: hut.elevation.map { String(localized: "Hut · \(model.settings.elevation($0))") } ?? String(localized: "Hut"))
            }
        }
        .padding(.horizontal, 16)
    }

    private func row(systemImage: String, tint: Color, title: String, subtitle: String) -> some View {
        RouteRow(systemImage: systemImage, tint: tint, title: title, subtitle: subtitle)
    }
}

/// One route row (difficulty, a hut): the symbol in a small box, the name and what it is. The editor adds a
/// remove button, so both pages look the same.
struct RouteRow: View {
    let systemImage: String
    let tint: Color
    let title: String
    let subtitle: String
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(subtitle).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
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
        .padding(.vertical, 10)
    }
}
