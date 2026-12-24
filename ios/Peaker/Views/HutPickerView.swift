import PeakerKit
import SwiftUI

/// Pick a hut or place to eat for an entry: along its track, near its peaks, by search over all installed huts,
/// or typed by hand (docs/tour-log-plan.md, L-14).
struct HutPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Where the tour went: the entry's peaks (and the current position as a fallback).
    let near: [GeoCoordinate]
    /// The entry's track file (relative to the peak book folder), if any.
    let trackPath: String?
    /// Already on the entry (not offered again).
    let taken: [PeakEntry.Peak]
    let onPick: (PeakEntry.Peak) -> Void

    @State private var query = ""
    @State private var onTrack: [HutInfo] = []
    @State private var nearby: [HutInfo] = []
    @State private var results: [HutInfo] = []
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                let typed = Companions.clean(query)
                if typed.isEmpty {
                    if !onTrack.isEmpty {
                        Section("On your track") { ForEach(available(onTrack)) { row($0) } }
                    }
                    if !nearby.isEmpty {
                        Section(near.isEmpty ? "Nearby" : "Near the tour") { ForEach(available(nearby)) { row($0) } }
                    }
                    if loaded && onTrack.isEmpty && nearby.isEmpty {
                        Section {
                        } footer: {
                            Text("No huts known around this tour. Search by name, or type one in. Huts come with the country downloads: update yours in Offline data if it offers an update.")
                        }
                    }
                } else {
                    Section { ForEach(available(results)) { row($0) } }
                    Section {
                        Button {
                            pick(PeakEntry.Peak(id: nil, name: typed))
                        } label: {
                            Label("Add “\(typed)” without hut data", systemImage: "text.cursor")
                        }
                    }
                }
            }
            .navigationTitle("Add hut or place to eat")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Hut, Alm, restaurant")
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
            .task { await loadNearby() }
            .task(id: query) { await search() }
        }
    }

    private func available(_ huts: [HutInfo]) -> [HutInfo] {
        huts.filter { h in !taken.contains { $0.id == h.id || ($0.id == nil && $0.name == h.name) } }
    }

    private func row(_ hut: HutInfo) -> some View {
        Button {
            pick(PeakEntry.Peak(hut, language: model.settings.peakLanguage))
        } label: {
            HStack(spacing: 12) {
                Image(systemName: hut.systemImage)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hut.displayName(language: model.settings.peakLanguage)).foregroundStyle(.primary)
                    Text(detail(hut)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let e = hut.elevation {
                    Text(model.settings.elevation(e)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
    }

    private func detail(_ hut: HutInfo) -> String {
        var parts = [String(localized: String.LocalizationValue(hut.kindName))]
        if let op = hut.operatorName { parts.append(op) }
        if let here = near.first {
            parts.append(model.settings.distance(Geo.distance(here, hut.coordinate)))
        }
        return parts.joined(separator: " · ")
    }

    private func loadNearby() async {
        let databases = model.packs.snapshot().peakDatabases
        let centers = near
        let trackURL = trackPath.map { model.peakBook.trackURL($0) }
        let found = await Task.detached(priority: .userInitiated) { () -> ([HutInfo], [HutInfo]) in
            var onTrack: [HutInfo] = []
            if let trackURL, let data = try? Data(contentsOf: trackURL), let track = try? ActivityFile.parse(data) {
                onTrack = HutsAlongTrack.find(track, in: databases)
            }
            var seen = Set(onTrack.map(\.id))
            var nearby: [HutInfo] = []
            for c in centers.prefix(5) {
                for h in HutDatabase.huts(near: c, radius: 8000, in: databases, limit: 30) where seen.insert(h.id).inserted {
                    nearby.append(h)
                }
            }
            if let first = centers.first {
                nearby.sort { Geo.distance(first, $0.coordinate) < Geo.distance(first, $1.coordinate) }
            }
            return (onTrack, Array(nearby.prefix(40)))
        }.value
        onTrack = found.0
        nearby = found.1
        loaded = true
    }

    private func search() async {
        let text = query
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { results = []; return }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let databases = model.packs.snapshot().peakDatabases
        let center = near.first
        let found = await Task.detached(priority: .userInitiated) {
            HutDatabase.search(text, near: center, in: databases)
        }.value
        guard !Task.isCancelled else { return }
        results = found
    }

    private func pick(_ hut: PeakEntry.Peak) {
        onPick(hut)
        dismiss()
    }
}
