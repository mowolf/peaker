import Charts
import PeakerKit
import SwiftUI
import UniformTypeIdentifiers

// GPX/KML tracks for peak book entries (docs/tour-log-plan.md, phase 2): import with a review of the computed
// values, the stored copy in the peak book's Tracks folder, and the elevation profile in the entry.

extension UTType {
    static let gpx = UTType(importedAs: "com.topografix.gpx", conformingTo: .xml)
    static let kml = UTType(importedAs: "com.google.earth.kml", conformingTo: .xml)
}

/// A read track with its numbers, ready for review.
struct TrackImport: Sendable {
    var data: Data
    var fileExtension: String
    var fileName: String
    var track: Track
    /// With the recorded elevations (map heights fill in when the file has none).
    var recorded: TrackStats
    /// All elevations from the map data, when the area is downloaded.
    var mapHeights: TrackStats?
    /// Peaks the track passes (installed peak data).
    var peaks: [PeakInfo]
    /// Huts and places to eat the track passes.
    var huts: [HutInfo]

    static func read(_ url: URL, packs: PackSnapshot) async throws -> TrackImport {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let ext = url.pathExtension, name = url.lastPathComponent
        let work = Task.detached(priority: .userInitiated) { () async throws -> TrackImport in
            try await TrackImport.compute(data, fileExtension: ext, fileName: name, packs: packs)
        }
        return try await work.value
    }

    /// Parse and measure (off the main thread).
    nonisolated static func compute(_ data: Data, fileExtension: String, fileName: String,
                                    packs: PackSnapshot) async throws -> TrackImport {
        var data = data, fileExtension = fileExtension
        let track = try ActivityFile.parse(data)
        // The peak book keeps GPX or KML (any app opens them): FIT, TCX and gzipped files are stored as GPX.
        if Gzip.isGzip(data) || !["gpx", "kml"].contains(fileExtension.lowercased()) {
            data = GPXWriter.gpx(track)
            fileExtension = "gpx"
        }
        let dem = await elevation(for: track, packs: packs)
        var recorded = TrackStats(track)
        var mapHeights: TrackStats?
        if let dem {
            let heights: (GeoCoordinate) -> Double? = { dem($0) }
            let withMap = TrackStats(track, elevation: heights)
            mapHeights = withMap
            // No heights in the file: the map's are the only ones.
            if !track.hasElevations { recorded = withMap }
        }
        var peaks: [PeakInfo] = []
        // Also outside the downloaded countries: the worldwide peaks shipped with the app.
        if let b = track.bounds {
            let box = GeoBox(south: b.south - 0.002, north: b.north + 0.002, west: b.west - 0.003, east: b.east + 0.003)
            peaks = track.peaksPassed(PeakDatabase.peaks(in: packs.peakDatabases, boxes: [box], includeWorld: true))
        }
        let huts = HutsAlongTrack.find(track, in: packs.peakDatabases)
        return TrackImport(data: data, fileExtension: fileExtension, fileName: fileName, track: track,
                           recorded: recorded, mapHeights: mapHeights, peaks: peaks, huts: huts)
    }

    /// Heights from the downloaded tiles (30 m where available), or nil when the track's area isn't downloaded.
    /// - Parameter loader: pass one loader for many tracks (the history import) so tiles they share load once.
    nonisolated static func elevation(for track: Track, packs: PackSnapshot,
                                      loader: TileLoader = TileLoader()) async -> (@Sendable (GeoCoordinate) -> Double?)? {
        let ids = track.tiles.filter { packs.tileFiles[$0] != nil }
        guard !ids.isEmpty, ids.count <= 16 else { return nil }
        // Not the map's loader: no summit burn-in, nothing left in the map's cache.
        let tiles = await loader.tiles(ids, near: Set(ids), files: packs.tileFiles, files30: packs.tileFiles30,
                                       peaks: [], version: 0)
        guard !tiles.isEmpty else { return nil }
        return { c in
            tiles[TileID.containing(latitude: c.latitude, longitude: c.longitude)]
                .map { Double($0.height(latitude: c.latitude, longitude: c.longitude)) }
        }
    }
}

/// Review of an imported track: the numbers, map heights or recorded ones, which values to fill, peaks passed.
struct TrackImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let result: TrackImport
    @Binding var entry: PeakEntry
    /// File name of the entry without ".md", for the track copy.
    let stem: String
    @State private var useMapHeights = false
    @State private var replace = false
    @State private var setDate = false
    @State private var addPeaks: Set<String> = []
    @State private var addHuts: Set<String> = []
    @State private var error: String?

    private var stats: TrackStats { useMapHeights ? result.mapHeights ?? result.recorded : result.recorded }
    private var trackDay: DayDate? { TrackStats.day(of: result.track) }
    private var newPeaks: [PeakInfo] {
        result.peaks.filter { p in !entry.peaks.contains { $0.id == p.id || $0.name == p.displayName(language: model.settings.peakLanguage) } }
    }
    private var newHuts: [HutInfo] {
        result.huts.filter { h in !entry.tour.huts.contains { $0.id == h.id } }
    }
    private var hasValues: Bool {
        let t = entry.tour
        return t.ascent != nil || t.descent != nil || t.distance != nil || t.time != nil || t.movingTime != nil
    }

    var body: some View {
        let settings = model.settings
        NavigationStack {
            Form {
                Section {
                    if let ascent = stats.ascent, let descent = stats.descent {
                        LabeledContent("Ascent", value: "⬆️ " + settings.ascent(ascent))
                        LabeledContent("Descent", value: "⬇️ " + settings.ascent(descent))
                    } else {
                        LabeledContent("Ascent", value: String(localized: "No heights"))
                    }
                    LabeledContent("Distance", value: settings.tourDistance(stats.distance))
                    LabeledContent("Total time", value: stats.totalTime.map(TourValues.formatMinutes) ?? String(localized: "No times"))
                    if let moving = stats.movingTime {
                        LabeledContent("Moving time", value: TourValues.formatMinutes(moving))
                    }
                    if !stats.profile.isEmpty {
                        ElevationProfile(profile: stats.profile).frame(height: 120)
                    }
                } header: {
                    Text(result.track.name ?? result.fileName)
                } footer: {
                    Text(heightsNote)
                }

                if result.mapHeights != nil && result.track.hasElevations {
                    Section {
                        Toggle("Use map heights", isOn: $useMapHeights)
                    } footer: {
                        Text("The heights recorded by a phone without a barometer are often noisy; the map's terrain gives steadier ascent values. Recorded: ⬆️ \(result.recorded.ascent.map(settings.ascent) ?? "–"), map: ⬆️ \(result.mapHeights?.ascent.map(settings.ascent) ?? "–").")
                    }
                }

                Section {
                    if hasValues {
                        Toggle("Replace values already entered", isOn: $replace)
                    }
                    if let day = trackDay, day != entry.date, let noon = day.noon {
                        Toggle("Set the date to \(noon.formatted(date: .abbreviated, time: .omitted))", isOn: $setDate)
                    }
                } footer: {
                    Text(hasValues && !replace
                         ? "Ascent, descent, distance and times are filled in where they're empty. A copy of the file is kept in the peak book's Tracks folder."
                         : "Ascent, descent, distance and times are filled in. A copy of the file is kept in the peak book's Tracks folder.")
                }

                if !newPeaks.isEmpty {
                    Section("Peaks on the way") {
                        ForEach(newPeaks, id: \.id) { peak in
                            Toggle(isOn: Binding(get: { addPeaks.contains(peak.id) },
                                                 set: { if $0 { addPeaks.insert(peak.id) } else { addPeaks.remove(peak.id) } })) {
                                HStack {
                                    Text(peak.displayName(language: settings.peakLanguage))
                                    Spacer()
                                    if let e = peak.elevation {
                                        Text(settings.elevation(e)).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                }
                            }
                        }
                    }
                }

                if !newHuts.isEmpty {
                    HutChoices(huts: newHuts, chosen: $addHuts)
                }
            }
            .navigationTitle("Import track")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use Track", systemImage: "checkmark", action: apply)
                }
            }
            .alert("Couldn't save the track", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
        }
        .onAppear {
            // No recorded heights: the map's are the only ones (already used for `recorded`).
            useMapHeights = false
            addPeaks = Set(newPeaks.map(\.id))
            addHuts = Set(newHuts.map(\.id))
            setDate = entry.date == nil
        }
    }

    private var heightsNote: String {
        if result.track.hasElevations { return useMapHeights ? String(localized: "Heights from the map data.") : String(localized: "Heights as recorded.") }
        if result.mapHeights != nil { return String(localized: "The file has no heights: they come from the map data.") }
        return String(localized: "The file has no heights, and the area isn't downloaded: ascent and descent can't be computed.")
    }

    private func apply() {
        do {
            let path = try model.peakBook.saveTrack(result.data, stem: stem, fileExtension: result.fileExtension)
            let s = stats
            var tour = entry.tour
            tour.track = path
            func fill<T>(_ current: inout T?, _ value: T?) {
                if let value, current == nil || replace { current = value }
            }
            fill(&tour.ascent, s.ascent)
            fill(&tour.descent, s.descent)
            fill(&tour.distance, s.distance > 0 ? (s.distance * 100).rounded() / 100 : nil)
            fill(&tour.time, s.totalTime)
            fill(&tour.movingTime, s.movingTime)
            entry.tour = tour
            for peak in newPeaks where addPeaks.contains(peak.id) {
                entry.peaks.append(PeakEntry.Peak(peak, language: model.settings.peakLanguage))
            }
            for hut in newHuts where addHuts.contains(hut.id) {
                entry.tour.huts.append(PeakEntry.Peak(id: hut.id, name: hut.displayName(language: model.settings.peakLanguage),
                                                      elevation: hut.elevation, coordinate: hut.coordinate))
            }
            if setDate, let day = trackDay { entry.date = day }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Elevation over distance, in the unit setting.
struct ElevationProfile: View {
    @Environment(AppModel.self) private var model
    let profile: [TrackStats.ProfilePoint]

    var body: some View {
        let settings = model.settings
        let values = profile.map { (settings.distanceValue($0.distance), settings.elevationValue($0.elevation)) }
        let low = values.map(\.1).min() ?? 0, high = values.map(\.1).max() ?? 0
        let pad = max(20, (high - low) * 0.1)
        Chart {
            ForEach(Array(values.enumerated()), id: \.offset) { _, v in
                AreaMark(x: .value("Distance", v.0), yStart: .value("Base", low - pad), yEnd: .value("Height", v.1))
                    .foregroundStyle(.linearGradient(colors: [.green.opacity(0.45), .green.opacity(0.05)],
                                                     startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Distance", v.0), y: .value("Height", v.1))
                    .foregroundStyle(.green)
            }
        }
        .chartYScale(domain: (low - pad)...(high + pad))
        .chartXAxisLabel(settings.distanceUnit, alignment: .trailing)
        .chartYAxisLabel(settings.elevationUnit)
        .accessibilityLabel("Elevation profile")
    }
}

/// The entry's track: its elevation profile (and the file name, in the editor); loaded from the Tracks folder off
/// the main thread.
struct TrackRow: View {
    @Environment(AppModel.self) private var model
    let path: String
    var showsName = true
    @State private var stats: TrackStats?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsName {
                Label((path as NSString).lastPathComponent, systemImage: "point.bottomleft.forward.to.point.topright.scurvepath")
                    .lineLimit(1)
            }
            if let stats, !stats.profile.isEmpty {
                ElevationProfile(profile: stats.profile).frame(height: 110)
            } else if failed {
                Label("The track file is missing or can't be read.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 110)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: path) {
            let url = model.peakBook.trackURL(path)
            let loaded = await Task.detached(priority: .utility) { () -> TrackStats? in
                guard let data = try? Data(contentsOf: url), let track = try? ActivityFile.parse(data) else { return nil }
                return TrackStats(track)
            }.value
            stats = loaded
            failed = loaded == nil
        }
    }
}

/// "Huts on the way" in the track review: a toggle per hut the track passes.
private struct HutChoices: View {
    @Environment(AppModel.self) private var model
    let huts: [HutInfo]
    @Binding var chosen: Set<String>

    var body: some View {
        Section("Huts on the way") {
            ForEach(huts) { hut in
                Toggle(isOn: Binding(get: { chosen.contains(hut.id) },
                                     set: { if $0 { chosen.insert(hut.id) } else { chosen.remove(hut.id) } })) {
                    HStack {
                        Label(hut.displayName(language: model.settings.peakLanguage), systemImage: hut.systemImage)
                        Spacer()
                        if let e = hut.elevation {
                            Text(model.settings.elevation(e)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
        }
    }
}
