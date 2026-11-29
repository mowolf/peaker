import PeakerKit
import SwiftUI

/// One peak book entry to read: a dark band with the peak, its 3D picture and the day; a card with the tour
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

    /// Dark alpine green; the same in light and dark mode (white text on it).
    static let band = Color(red: 0.12, green: 0.23, blue: 0.18)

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
                header(stored, hasCard: summary.hasContent)
                if summary.hasContent {
                    summary
                        .padding(.horizontal, 16)
                        .padding(.top, -44)
                }
                VStack(spacing: 20) {
                    if !photos.isEmpty {
                        PhotoStrip(urls: photos) { viewedPhoto = ViewedPhoto(index: $0) }
                    }
                    RouteCard(tour: entry.tour)
                        .padding(.horizontal, 16)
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
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(stored) }
        .fullScreenCover(item: $viewedPhoto) { viewed in
            PhotoViewer(urls: photos, selection: viewed.index)
        }
    }

    // MARK: Band

    private func header(_ stored: StoredEntry, hasCard: Bool) -> some View {
        let entry = stored.entry
        let subject = PeakPortraits.subject(of: entry)
        return HStack(alignment: .bottom, spacing: 4) {
            VStack(alignment: .leading, spacing: 6) {
                Text(eyebrow(entry))
                    .font(.footnote.weight(.semibold))
                    .textCase(.uppercase)
                    .kerning(0.6)
                    .foregroundStyle(Color(red: 0.66, green: 0.83, blue: 0.73))
                Text(title(stored))
                    .font(.system(size: 32, weight: .heavy))
                    .kerning(-0.8)
                    .lineLimit(3)
                    .minimumScaleFactor(0.7)
                if let e = entry.peaks.compactMap(\.elevation).max() {
                    Text(model.settings.elevation(e))
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.85))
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
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, hasCard ? 60 : 20)
        .frame(maxWidth: .infinity)
        // A colour background reaches under the status and navigation bar (and the band above it when pulled
        // down), while the text stays below the bar.
        .background(alignment: .bottom) {
            Self.band.frame(height: 2000).ignoresSafeArea()
        }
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
    }

    var body: some View {
        let settings = model.settings
        let stats = numbers(settings)
        let weather = TourSummary.weather(entry.tour, settings: settings)
        VStack(spacing: 0) {
            if !stats.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(stats.enumerated()), id: \.offset) { index, stat in
                        if index > 0 { Divider().frame(height: 36) }
                        VStack(spacing: 2) {
                            Text(stat.value)
                                .font(.title3.weight(.bold).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Text(stat.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 16)
            }
            if weather != nil || !entry.companions.isEmpty {
                if !stats.isEmpty { Divider().padding(.horizontal, 12) }
                HStack(spacing: 14) {
                    if let weather {
                        Text(weather).monospacedDigit().lineLimit(1)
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
        }
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
        .shadow(color: .black.opacity(0.10), radius: 12, y: 6)
    }

    private struct Stat {
        var value: String
        var label: String
    }

    private func numbers(_ settings: AppSettings) -> [Stat] {
        let tour = entry.tour
        var stats: [Stat] = []
        if let a = tour.ascent {
            stats.append(Stat(value: Int(settings.elevationValue(a).rounded()).formatted(), label: "\(settings.elevationUnit) up"))
        }
        if let d = tour.descent {
            stats.append(Stat(value: Int(settings.elevationValue(d).rounded()).formatted(), label: "\(settings.elevationUnit) down"))
        }
        if let km = tour.distance {
            let v = settings.distanceValue(km)
            stats.append(Stat(value: v < 100 ? String(format: "%.1f", v) : "\(Int(v.rounded()))", label: settings.distanceUnit))
        }
        switch (tour.time, tour.movingTime) {
        case let (t?, m?): stats.append(Stat(value: TourValues.formatMinutes(t), label: "h · \(TourValues.formatMinutes(m)) moving"))
        case let (t?, nil): stats.append(Stat(value: TourValues.formatMinutes(t), label: "h"))
        case let (nil, m?): stats.append(Stat(value: TourValues.formatMinutes(m), label: "h moving"))
        case (nil, nil): break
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

/// The track's elevation profile, the difficulty and the huts; nothing when none is recorded.
private struct RouteCard: View {
    @Environment(AppModel.self) private var model
    let tour: PeakEntry.Tour

    var body: some View {
        let rows = rowCount
        if tour.track != nil || rows > 0 {
            VStack(spacing: 0) {
                if let path = tour.track {
                    TrackProfile(path: path)
                        .padding(.vertical, 14)
                    if rows > 0 { Divider() }
                }
                if !tour.difficulty.isEmpty {
                    row(systemImage: "gauge.with.dots.needle.33percent", tint: .secondary,
                        title: tour.difficulty.map { Difficulty($0).localizedText }.joined(separator: " · "),
                        subtitle: "Difficulty")
                    if !tour.huts.isEmpty { Divider().padding(.leading, 44) }
                }
                ForEach(Array(tour.huts.enumerated()), id: \.offset) { index, hut in
                    if index > 0 { Divider().padding(.leading, 44) }
                    row(systemImage: "house", tint: EntryView.band, title: hut.displayName,
                        subtitle: hut.elevation.map { "Hut · \(model.settings.elevation($0))" } ?? "Hut")
                }
            }
            .padding(.horizontal, 16)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
        }
    }

    private var rowCount: Int { (tour.difficulty.isEmpty ? 0 : 1) + tour.huts.count }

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
