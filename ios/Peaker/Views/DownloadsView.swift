import PeakerKit
import SwiftUI

/// Offline data: installed packs and the catalog of downloadable countries.
struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var search = ""
    @State private var countryCode: String?
    /// The country selected from the map's download hint, if any.
    var mapCountryCode: String? = nil

    // Sections are separate properties: one big body took Xcode > 300 ms to type-check.
    var body: some View {
        NavigationStack {
            List {
                if let mapCountry {
                    Section { CountryRow(entry: mapCountry) }
                } else if mapCountryCode == nil {
                    suggestionSections
                }
                installedSection
                catalogSection
            }
            .task(id: viewpointKey) {
                countryCode = nil
                guard mapCountryCode == nil, let c = model.horizonStore.observer else { return }
                let offline = await model.map.countryCode(at: c)
                guard !Task.isCancelled else { return }
                if let offline {
                    countryCode = offline
                } else {
                    let online = await model.countryLocator.countryCode(at: c)
                    if !Task.isCancelled { countryCode = online }
                }
            }
            .searchable(text: $search, prompt: "Search countries")
            .refreshable { await model.packs.refreshCatalog() }
            .navigationTitle("Offline data")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", systemImage: "checkmark", role: .confirm) { dismiss() }
                }
            }
        }
    }

    private var installedSection: some View {
        let packs = model.packs
        return Section {
            ForEach(packs.installed) { pack in
                InstalledRow(pack: pack)
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            withAnimation { packs.remove(pack.code) }
                        }
                    }
            }
        } header: {
            HStack {
                Text("On this iPhone")
                Spacer()
                let updates = packs.updatesAvailable.filter { packs.downloads[$0.code] == nil }
                if updates.count > 1 {
                    Button("Update All") {
                        for entry in updates {
                            packs.startInstall(entry, allowsMobileData: model.settings.allowsMobileDataDownloads)
                        }
                    }
                    .font(.subheadline)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if !packs.updatesAvailable.isEmpty {
                    Text("Newer data is available (e.g. huts for the peak book). Updating downloads only what changed.")
                } else if packs.downloadedBytes > 0 {
                    Text("\(ByteCountFormatter.string(fromByteCount: Int64(packs.downloadedBytes), countStyle: .file)) used")
                }
                if !packs.installed.isEmpty, let checked = packs.lastCatalogCheck {
                    Text("Checked for updates \(checked, format: .relative(presentation: .named)).")
                }
            }
        }
    }

    @ViewBuilder
    private var catalogSection: some View {
        let packs = model.packs
        if packs.baseURL == nil {
            Section {
                ContentUnavailableView("Downloads aren't set up",
                                       systemImage: "icloud.slash",
                                       description: Text("This build has no data server configured. The regions marked \"Included\" work offline."))
            }
        } else if let error = packs.catalogError, packs.catalog == nil {
            Section {
                ContentUnavailableView {
                    Label("Couldn't load countries", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { Task { await packs.refreshCatalog() } }
                        .buttonStyle(.glassProminent)
                        .tint(.blue)  // the accent colour is white in dark mode: white on white
                }
            }
        } else if packs.catalog == nil {
            Section { HStack { Spacer(); ProgressView(); Spacer() } }
        } else {
            Section("Countries") {
                ForEach(filtered) { entry in
                    CountryRow(entry: entry)
                }
            }
        }
    }

    private var searchText: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var mapCountry: Catalog.CountryEntry? {
        guard searchText.isEmpty, let mapCountryCode else { return nil }
        return model.packs.catalog?.countries.first { $0.code == mapCountryCode }
    }

    private var filtered: [Catalog.CountryEntry] {
        let query = searchText
        let pinned = mapCountry?.code
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let entries = (model.packs.catalog?.countries ?? [])
            .filter { $0.code != pinned }
            .map { (entry: $0, name: CountryDisplay.name(for: $0.code, fallback: $0.name, locale: locale)) }
            .filter { row in
                query.isEmpty || [row.name, row.entry.name, row.entry.code].contains {
                    $0.range(of: query, options: options, locale: locale) != nil
                }
            }
        return entries.sorted {
            let order = $0.name.compare($1.name, options: options, locale: locale)
            return order == .orderedSame ? $0.entry.code < $1.entry.code : order == .orderedAscending
        }.map { $0.entry }
    }

    /// The viewpoint rounded to ~1 km: look up its country again only when it really moved.
    private var viewpointKey: String? {
        model.horizonStore.observer.map { String(format: "%.2f,%.2f", $0.latitude, $0.longitude) }
    }

    private var suggestions: CountrySuggestions.Result? {
        guard searchText.isEmpty, let c = model.horizonStore.observer else { return nil }
        return model.packs.suggestions(at: c, countryCode: countryCode,
                                       viewDistance: model.settings.maxDistanceKm * 1000)
    }

    /// The viewpoint's country, and neighbours whose mountains are within the view distance.
    @ViewBuilder
    private var suggestionSections: some View {
        if let s = suggestions {
            if let here = s.here {
                Section(model.isUsingDemoViewpoint ? String(localized: "For \(model.viewpointName)") : String(localized: "Where you are")) {
                    CountryRow(entry: here)
                }
            }
            if !s.nearby.isEmpty {
                Section {
                    ForEach(s.nearby) { CountryRow(entry: $0) }
                } header: {
                    Text("Visible from here")
                } footer: {
                    Text("Within your view distance of \(model.settings.distance(model.settings.maxDistanceKm * 1000)). Each country already includes about 50 km beyond its border.")
                }
            }
        }
    }
}

private struct InstalledRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    let pack: InstalledPack

    var body: some View {
        let name = CountryDisplay.name(for: pack.code, fallback: pack.name, locale: locale)
        HStack(spacing: 12) {
            Text(flag(pack.code))
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(.medium))
                Text("\(pack.peakCount.formatted()) peaks · \(ByteCountFormatter.string(fromByteCount: Int64(pack.bytes), countStyle: .file))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            let packs = model.packs
            if let state = packs.downloads[pack.code], state.error == nil {
                ProgressView(value: state.fraction)
                    .frame(width: 60)
            } else if let entry = packs.catalog?.countries.first(where: { $0.code == pack.code }), packs.hasUpdate(pack.code) {
                Button("Update") {
                    packs.clearError(pack.code)
                    packs.startInstall(entry, allowsMobileData: model.settings.allowsMobileDataDownloads)
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Update \(name)")
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
    }
}

private struct CountryRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
    let entry: Catalog.CountryEntry

    private var summary: String {
        var parts: [String] = [String(localized: "\(entry.peaks.formatted()) peaks"), formattedSize(entry.downloadSize)]
        if entry.tiles["30"] != nil { parts.append(String(localized: "high detail")) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let state = model.packs.downloads[entry.code]
        let name = CountryDisplay.name(for: entry.code, fallback: entry.name, locale: locale)
        HStack(spacing: 12) {
            Text(flag(entry.code))
                .font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.body.weight(.medium))
                if let state, state.error == nil {
                    ProgressView(value: state.fraction)
                        .tint(.accentColor)
                    if let waiting = waitingReason(state) {
                        Text(waiting)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let error = state?.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            CountryRowAction(entry: entry, name: name, state: state)
        }
    }

    /// Downloads pause without a suitable network and continue by themselves (also in the background).
    private func waitingReason(_ state: DownloadState) -> String? {
        let network = model.network
        if !network.isConnected { return String(localized: "Waiting for a connection…") }
        if !state.allowsMobileData && !network.isUnmetered { return String(localized: "Waiting for Wi-Fi…") }
        return nil
    }
}

/// Checkmark, progress with cancel, or the download button with its confirmation.
private struct CountryRowAction: View {
    @Environment(AppModel.self) private var model
    let entry: Catalog.CountryEntry
    let name: String
    let state: DownloadState?
    @State private var confirming = false

    var body: some View {
        let packs = model.packs
        if packs.isDownloaded(entry.code) && state == nil && packs.hasUpdate(entry.code) {
            RoundButton(icon: "arrow.triangle.2.circlepath", label: "Update \(name)") {
                packs.startInstall(entry, allowsMobileData: model.settings.allowsMobileDataDownloads)
            }
        } else if packs.isDownloaded(entry.code) && state == nil {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else if let state, state.error == nil {
            Text(state.fraction, format: .percent.precision(.fractionLength(0)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            RoundButton(icon: "xmark", label: "Cancel download of \(name)") {
                packs.cancelInstall(entry.code)
            }
        } else {
            RoundButton(icon: state?.error == nil ? "arrow.down" : "arrow.clockwise",
                        label: "Download \(name)") {
                confirming = true
            }
            .confirmationDialog("Download \(name)?", isPresented: $confirming, titleVisibility: .visible) {
                DownloadChoices(entry: entry)
            } message: {
                Text(confirmationMessage)
            }
        }
    }

    /// Size first, then what the current connection means for this download.
    private var confirmationMessage: String {
        let size = String(localized: "Up to \(formattedSize(entry.downloadSize)) (parts already on this iPhone are skipped).")
        let network = model.network
        let note: String
        if !network.isConnected {
            note = String(localized: "You're offline right now.")
        } else if network.isUnmetered {
            note = String(localized: "Downloads over Wi-Fi.")
        } else if model.settings.allowsMobileDataDownloads {
            note = String(localized: "This uses mobile data.")
        } else {
            note = String(localized: "You're on mobile data or in Low Data Mode, and downloads over mobile data are off in Settings.")
        }
        return size + "\n" + note
    }
}

/// Buttons of the download confirmation.
private struct DownloadChoices: View {
    @Environment(AppModel.self) private var model
    let entry: Catalog.CountryEntry

    var body: some View {
        let packs = model.packs
        let onMobileData = model.network.isConnected && !model.network.isUnmetered
        if onMobileData && !model.settings.allowsMobileDataDownloads {
            // Wi-Fi only, but not on Wi-Fi: offer a one-time exception instead of a button that would just fail.
            Button("Download Using Mobile Data") {
                packs.clearError(entry.code)
                packs.startInstall(entry, allowsMobileData: true)
            }
        } else {
            Button("Download") {
                packs.clearError(entry.code)
                packs.startInstall(entry, allowsMobileData: model.settings.allowsMobileDataDownloads)
            }
        }
        Button("Cancel", role: .cancel) {}
    }
}

private struct RoundButton: View {
    let icon: String
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 32, height: 32)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(label)
    }
}

private func formattedSize(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

private extension Catalog.CountryEntry {
    /// 90 m + 30 m tiles. Each catalog size includes the peak database, so this slightly over-counts:
    /// fine for an "up to" estimate.
    /// Elevation tiles, peak DB and land cover (`landcover`: both levels; docs/pack-format.md).
    var downloadSize: Int { (bytes["90"] ?? 0) + (bytes["30"] ?? 0) + (bytes["landcover"] ?? 0) }
}

/// Regional indicator emoji for an ISO 3166-1 alpha-2 code.
func flag(_ code: String) -> String {
    var result = ""
    for scalar in code.uppercased().unicodeScalars {
        let value: UInt32 = 127_397 + scalar.value
        if let flagScalar = Unicode.Scalar(value) {
            result.unicodeScalars.append(flagScalar)
        }
    }
    return result
}
