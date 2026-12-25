import PeakerKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showsOfflineData = false
    @State private var importsHistory = false
    @State private var unusedPhotos: [PeakBook.UnusedPhoto] = []

    private var peakBookSection: some View {
        Section {
            Button("Import History…", systemImage: "square.and.arrow.down") { importsHistory = true }
        } header: {
            Text("Peak book")
        } footer: {
            Text("Tours from Strava, Garmin, komoot, Apple Health or GPX files, as peak book entries.")
        }
    }

    private var libraryPhotosSection: some View {
        @Bindable var settings = model.settings
        return Section {
            Toggle("Load iCloud photos into Peaker", isOn: $settings.loadsLibraryPhotos)
            if settings.loadsLibraryPhotos {
                LabeledContent {
                    if model.offlinePhotos.isLoading { ProgressView() }
                } label: {
                    Text("Photos loaded: \(model.offlinePhotos.stored) of \(model.offlinePhotos.total)")
                    if let note = offlinePhotosNote { Text(note) }
                }
            }
        } header: {
            Text("Peak book photos")
        } footer: {
            Text("Entries link to photos in your library, so nothing is stored twice. On: Peaker also keeps a copy of each linked photo. They show without a connection and stay if you delete the photo from your library, but take up storage. They load over Wi-Fi while Peaker is open. Off: copies are removed, except of photos that are no longer in your library.")
        }
    }

    /// Why photos are missing.
    private var offlinePhotosNote: String? {
        let photos = model.offlinePhotos
        if photos.isFull { return String(localized: "Your iPhone is almost full.") }
        if photos.isLoading || photos.stored == photos.total { return nil }
        if photos.failed > 0 { return String(localized: "\(photos.failed) couldn't be loaded.") }
        return String(localized: "Waiting for Wi-Fi")
    }

    private var photosSection: some View {
        @Bindable var settings = model.settings
        return Section {
            Toggle("Keep photo locations", isOn: $settings.keepsPhotoLocations)
            NavigationLink {
                UnusedPhotosView()
            } label: {
                // With an empty value the row would have no name for VoiceOver.
                if unusedPhotos.isEmpty {
                    Text("Unused photos")
                } else {
                    LabeledContent("Unused photos", value: unusedPhotosSummary)
                }
            }
            // Again when coming back from the list, where some may have been deleted.
            .onAppear { Task { unusedPhotos = await model.peakBook.unusedPhotos() ?? [] } }
        } footer: {
            Text("Photos that Peaker may not see in your library are copied. With their location, the copies show where they were taken to anyone you share the files with. This applies to photos you add from now on.")
        }
    }

    /// "3 · 4.2 MB"
    private var unusedPhotosSummary: String {
        let bytes = unusedPhotos.reduce(0) { $0 + Int64($1.bytes) }
        return "\(unusedPhotos.count) · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section {
                    Button { showsOfflineData = true } label: {
                        OfflineDataRow()
                    }
                    .foregroundStyle(.primary)
                }

                peakBookSection

                PeakBookSyncSection()

                Section {
                    Toggle("Show first photo as picture", isOn: $settings.showsFirstPhoto)
                } footer: {
                    Text("Entries in the peak book show their first photo. Without a photo, or when this is off, they show the peak in 3D, or a grey mountain where there is no elevation data.")
                }

                libraryPhotosSection

                photosSection

                Section {
                    VStack(alignment: .leading) {
                        LabeledContent("View distance", value: model.settings.distance(settings.maxDistanceKm * 1000))
                        Slider(value: $settings.maxDistanceKm, in: 50...300, step: 25)
                    }
                    Picker("Labels", selection: $settings.labelDensity) {
                        ForEach(LabelDensity.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Slanted names", isOn: $settings.slantedLabels)
                    Picker("Style", selection: $settings.finderStyle) {
                        ForEach(FinderStyle.allCases) { Text($0.title).tag($0) }
                    }
                } header: {
                    Text("View")
                } footer: {
                    Text("Ridges further away than the view distance aren't drawn. Longer distances take a little longer to compute.")
                }

                Section {
                    Toggle("Line up with the camera image", isOn: $settings.alignsToCamera)
                        .onChange(of: settings.alignsToCamera) { _, on in
                            // Off also undoes what it did (it may be off because it got it wrong).
                            if !on && !model.isAlignedByHand { model.resetAlignment() }
                        }
                } footer: {
                    Text("Over the camera, Peaker compares the skyline with the image and corrects the compass. Where that doesn't work (fog, trees), drag the lines into place.")
                }

                Section {
                    Toggle("Use mobile data", isOn: $settings.allowsMobileDataDownloads)
                    Toggle("Update countries automatically", isOn: $settings.autoUpdatePacks)
                        .onChange(of: settings.autoUpdatePacks) { _, on in
                            if on { model.updatePacksAutomatically() }
                        }
                } header: {
                    Text("Downloads")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Off: countries download only over Wi-Fi (not over mobile data, a personal hotspot or in Low Data Mode). Countries are often several hundred MB. You can still allow mobile data for a single download.")
                        Text("Updates of downloaded countries (new peaks and huts) download over Wi-Fi only, and only what changed.")
                    }
                }

                Section("Units") {
                    Picker("Units", selection: $settings.units) {
                        ForEach(UnitSystem.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section {
                    // Through `choose`, like the viewpoint menu: turns the view towards the famous view, or
                    // starts GPS for "My location".
                    Picker("Viewpoint", selection: Binding(get: { model.settings.fixedViewpointID },
                                                           set: { model.choose(Viewpoint.with(id: $0)) })) {
                        Text("My location (GPS)").tag("")
                        ForEach(Viewpoint.all) { v in
                            Text(verbatim: "\(v.name) · \(v.region)").tag(v.id)
                        }
                    }
                } header: {
                    Text("Viewpoint")
                } footer: {
                    Text("Famous viewpoints to try Peaker from anywhere. They need the country's offline data: Switzerland for Gornergrat, Nepal for Kala Patthar and Poon Hill.")
                }

                Section("About") {
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("Data server", value: model.packs.baseURL?.host() ?? String(localized: "Not configured"))
                    NavigationLink("Data sources & licences") { LicensesView() }
                }
            }
            .sheet(isPresented: $showsOfflineData) {
                DownloadsView()
            }
            .sheet(isPresented: $importsHistory) { HistoryImportView() }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", systemImage: "checkmark", role: .confirm) { dismiss() }
                }
            }
        }
    }

    private var appVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }
}

/// The iCloud switch, and how the sync is doing.
private struct PeakBookSyncSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        Section {
            Toggle("Sync with iCloud", isOn: $settings.syncsPeakBook)
            if settings.syncsPeakBook {
                Label {
                    Text(statusText)
                } icon: {
                    Image(systemName: symbol).foregroundStyle(isProblem ? Color.orange : Color.secondary)
                }
                .font(.footnote)
                .accessibilityIdentifier("settings.syncStatus")
            }
        } footer: {
            Text("Your peak book stays on this iPhone and is also kept in iCloud Drive › Peaker, for your other devices with the same Apple Account. It works without a connection too. Before the first sync Peaker makes a backup (Files › On My iPhone › Peaker › Backups). Off: the files stay in both places, but changes are no longer passed on.")
        }
    }

    private var sync: PeakBookSync { model.peakBookSync }

    private var isProblem: Bool {
        switch sync.status {
        case .paused, .unavailable, .failed: true
        case .off, .starting, .syncing, .upToDate: false
        }
    }

    private var symbol: String {
        switch sync.status {
        case .paused, .unavailable, .failed: "exclamationmark.icloud"
        case .off, .starting, .syncing: "arrow.triangle.2.circlepath.icloud"
        case .upToDate: sync.downloading + sync.uploading > 0 ? "arrow.triangle.2.circlepath.icloud" : "checkmark.icloud"
        }
    }

    private var statusText: String {
        switch sync.status {
        case .off, .starting: String(localized: "Connecting to iCloud…")
        case .syncing: String(localized: "Syncing…")
        case .upToDate:
            if sync.downloading > 0 {
                String(localized: "Loading from iCloud: \(sync.downloading) files")
            } else if sync.uploading > 0 {
                String(localized: "Uploading to iCloud: \(sync.uploading) files")
            } else {
                String(localized: "Everything is in iCloud")
            }
        case .paused(.missingInCloud):
            String(localized: "Paused: most entries are gone from iCloud Drive. Nothing was deleted on this iPhone. To upload them again, turn the sync off and on.")
        case .paused(.missingHere):
            String(localized: "Paused: most entries are gone from this iPhone. Nothing was deleted in iCloud. To load them again, turn the sync off and on.")
        case .paused(.otherAccount):
            String(localized: "Paused: a different Apple Account is signed in. To sync your peak book with it, turn the sync off and on.")
        case .unavailable:
            String(localized: "iCloud isn’t available. Sign in to your Apple Account in the Settings app and turn on iCloud Drive, also for Peaker.")
        case .failed(let message):
            String(localized: "Not everything could be synced: \(message)")
        }
    }
}

/// "Manage offline data" with what's on the iPhone; opens the offline maps card.
private struct OfflineDataRow: View {
    @Environment(AppModel.self) private var model

    private var summary: String {
        let packs = model.packs
        let downloaded = packs.installed.count
        guard downloaded > 0 else { return String(localized: "No countries downloaded yet") }
        let size = ByteCountFormatter.string(fromByteCount: Int64(packs.downloadedBytes), countStyle: .file)
        return String(localized: "\(downloaded) countries") + " · " + size
    }

    /// Updates waiting (not running): shown on the row, so they aren't only found inside Offline data.
    private var waitingUpdates: Int {
        let packs = model.packs
        return packs.updatesAvailable.count(where: { packs.downloads[$0.code] == nil })
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Manage offline data")
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !model.packs.automaticUpdates.isEmpty {
                    Text("Updating downloaded countries…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if waitingUpdates > 0 {
                    Text("\(waitingUpdates) updates available")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
    }
}

struct LicensesView: View {
    @Environment(AppModel.self) private var model

    private static let builtIn: [Catalog.Attribution] = [
        .init(name: "Copernicus DEM",
              text: "© DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018 provided under COPERNICUS by the European Union and ESA; all rights reserved",
              url: "https://spacedata.copernicus.eu/collections/copernicus-digital-elevation-model"),
        .init(name: "OpenStreetMap", text: "© OpenStreetMap contributors, ODbL 1.0", url: "https://www.openstreetmap.org/copyright"),
        .init(name: "Wikidata", text: "Wikidata, CC0", url: "https://www.wikidata.org"),
        .init(name: "GeoNames", text: "GeoNames, CC BY 4.0", url: "https://www.geonames.org"),
        .init(name: "Natural Earth", text: "Made with Natural Earth (public domain)", url: "https://www.naturalearthdata.com"),
        .init(name: "ETOPO 2022", text: "World relief: ETOPO 2022, NOAA National Centers for Environmental Information (public domain)", url: "https://www.ncei.noaa.gov/products/etopo-global-relief-model"),
        .init(name: "Wikipedia", text: "Peak descriptions from Wikipedia articles, CC BY-SA 4.0",
              url: "https://creativecommons.org/licenses/by-sa/4.0/"),
    ]

    private static let mountainRanges = Catalog.Attribution(
        name: "GMBA Mountain Inventory v2",
        text: "Mountain range labels from simplified boundaries by Snethlage et al., GMBA-EarthEnv, CC BY 4.0",
        url: "https://doi.org/10.48601/earthenv-t9k2-1407"
    )

    var body: some View {
        List((model.packs.catalog?.attribution ?? Self.builtIn) + [Self.mountainRanges], id: \.name) { a in
            VStack(alignment: .leading, spacing: 6) {
                Text(a.name).font(.headline)
                Text(a.text).font(.footnote).foregroundStyle(.secondary)
                if let url = URL(string: a.url) {
                    Link(a.url, destination: url).font(.footnote)
                }
            }
            .padding(.vertical, 4)
        }
        .navigationTitle("Data sources")
    }
}
