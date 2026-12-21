import PeakerKit
import SwiftUI
import UIKit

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
