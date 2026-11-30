import PeakerKit
import SwiftUI

/// One peak book entry to read: the peak, its 3D picture, the day and the tags on top; a card with the track, the tour
/// numbers, weather and companions; then photos, the route and the notes. Edit opens `EntryEditorView`.
struct EntryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The entry's file; follows a rename when the editor closes.
    @State private var fileName: String
    @State private var edits = false
    @State private var wasDeleted = false
    @State private var viewedPhoto: ViewedPhoto?

    struct ViewedPhoto: Identifiable {
        let index: Int
        var id: Int { index }
    }

    /// Alpine green; lighter in dark mode so it reads on the dark background (as the peak book's stats card).
    static let accent = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.45, green: 0.74, blue: 0.58, alpha: 1)
        : UIColor(red: 0.18, green: 0.42, blue: 0.31, alpha: 1) })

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
        let photos = EntryPhotos.paths(in: entry.body).map(model.peakBook.photoURL)
        let notes = EntryPhotos.text(of: entry.body).trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = SummaryCard(entry: entry)
        return ScrollView {
            VStack(spacing: 0) {
                header(stored)
                if summary.hasContent {
                    summary
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }
                VStack(spacing: 20) {
                    if !photos.isEmpty {
                        PhotoStrip(urls: photos) { viewedPhoto = ViewedPhoto(index: $0) }
                    }
                    if !notes.isEmpty {
                        MarkdownPreview(text: notes)
                            .padding(18)
                            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
                            .padding(.horizontal, 16)
                    }
                    if entry.tour.isEmpty && photos.isEmpty && notes.isEmpty && entry.companions.isEmpty {
                        Button("Add the tour, photos and notes", systemImage: "square.and.pencil") { edits = true }
                            .padding(.top, 8)
                    }
                }
                .padding(.top, 20)
                .padding(.bottom, 32)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(stored) }
        .fullScreenCover(item: $viewedPhoto) { viewed in
            PhotoViewer(urls: photos, selection: viewed.index)
        }
    }

    // MARK: Band

    private func header(_ stored: StoredEntry) -> some View {
        let entry = stored.entry
        let subject = PeakPortraits.subject(of: entry)
        return HStack(alignment: .bottom, spacing: 4) {
            VStack(alignment: .leading, spacing: 6) {
                Text(eyebrow(entry))
                    .font(.footnote.weight(.semibold))
                    .textCase(.uppercase)
                    .kerning(0.6)
                    .foregroundStyle(Self.accent)
                Text(title(stored))
                    .font(.system(size: 32, weight: .heavy))
                    .kerning(-0.8)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                if let e = entry.peaks.compactMap(\.elevation).max() {
                    Text(model.settings.elevation(e))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                if !entry.tags.isEmpty {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(entry.tags, id: \.self) { tag in
                            Text(EntryTags.display(tag))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Self.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Self.accent.opacity(0.12), in: Capsule())
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 10)
            .accessibilityElement(children: .combine)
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
        .frame(maxWidth: .infinity)
        .task(id: "\(subject.map(PeakPortraits.key) ?? "")-\(model.packs.version)") {
            if let subject { model.portraits.request(subject) }
        }
    }

    private func title(_ stored: StoredEntry) -> String {
        let names = stored.entry.peaks.map(\.displayName)
        if !names.isEmpty { return names.joined(separator: " · ") }
        return stored.entry.title ?? String(stored.fileName.dropLast(stored.fileName.hasSuffix(".md") ? 3 : 0))
    }

    /// "Climbed · 14 Aug 2026".
    private func eyebrow(_ entry: PeakEntry) -> String {
        let status = switch entry.status {
        case .summited: "Climbed"
        case .attempted: "Attempted"
        case .planned: "Wishlist"
        }
        guard let date = entry.date?.noon else { return status }
        return "\(status) · \(date.formatted(.dateTime.day().month(.abbreviated).year()))"
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private func toolbar(_ stored: StoredEntry) -> some ToolbarContent {
        if let item = mapPeak(stored) {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Show on Map", systemImage: "map") { model.circleOnMap(item.peak, resolvedID: item.resolvedID) }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Edit") { edits = true }
                .fontWeight(.semibold)
                .accessibilityIdentifier("entry.edit")
        }
    }

    private func mapPeak(_ stored: StoredEntry) -> (peak: PeakEntry.Peak, resolvedID: String?)? {
        for (i, peak) in stored.entry.peaks.enumerated() where peak.coordinate != nil {
            return (peak, i < stored.resolvedIDs.count ? stored.resolvedIDs[i] : peak.id)
        }
        return nil
    }
}

// MARK: - Summary card

/// The tour numbers side by side; weather and companions in a smaller line below.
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
                TrackProfile(path: path)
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
                                .foregroundStyle(EntryView.accent)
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
            stats.append(Stat(icon: "arrow.up.right", value: v, unit: unit, accessibility: "Ascent \(v) \(unit)"))
        }
        if let d = tour.descent {
            let v = Int(settings.elevationValue(d).rounded()).formatted()
            stats.append(Stat(icon: "arrow.down.right", value: v, unit: unit, accessibility: "Descent \(v) \(unit)"))
        }
        if let km = tour.distance {
            let d = settings.distanceValue(km)
            let v = d < 100 ? d.formatted(.number.precision(.fractionLength(1))) : Int(d.rounded()).formatted()
            stats.append(Stat(icon: "arrow.left.and.right", value: v, unit: settings.distanceUnit,
                              accessibility: "Distance \(v) \(settings.distanceUnit)"))
        }
        if let minutes = tour.time ?? tour.movingTime {
            let v = TourValues.formatMinutes(minutes)
            stats.append(Stat(icon: "clock", value: v, unit: "h",
                              accessibility: "\(tour.time == nil ? "Moving time" : "Time") \(v) hours"))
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
                        subtitle: "Difficulty")
                    if !tour.huts.isEmpty { Divider().padding(.leading, 44) }
                }
                ForEach(Array(tour.huts.enumerated()), id: \.offset) { index, hut in
                    if index > 0 { Divider().padding(.leading, 44) }
                    row(systemImage: "house", tint: EntryView.accent, title: hut.displayName,
                        subtitle: hut.elevation.map { "Hut · \(model.settings.elevation($0))" } ?? "Hut")
                }
            }
            .padding(.horizontal, 16)
    }

    private func row(systemImage: String, tint: Color, title: String, subtitle: String) -> some View {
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
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

/// The elevation profile of the entry's track file (loaded off the main thread).
private struct TrackProfile: View {
    @Environment(AppModel.self) private var model
    let path: String
    @State private var stats: TrackStats?
    @State private var failed = false

    var body: some View {
        Group {
            if let stats, !stats.profile.isEmpty {
                ElevationProfile(profile: stats.profile).frame(height: 110)
            } else if failed {
                Label("The track file is missing or can't be read.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 110)
            }
        }
        .task(id: path) {
            let url = model.peakBook.trackURL(path)
            let loaded = await Task.detached(priority: .utility) { () -> TrackStats? in
                guard let data = try? Data(contentsOf: url), let track = try? TrackParser.parse(data) else { return nil }
                return TrackStats(track)
            }.value
            stats = loaded
            failed = loaded == nil
        }
    }
}
