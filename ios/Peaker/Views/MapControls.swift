import PeakerKit
import SwiftUI
import UIKit

/// Right: 2D/3D, "my position" and the map style in one pill; north below it only while the map is turned.
/// Left: a spinner while an area is being built. Everything else (search, settings, status) is in the book sheet.
struct MapTopControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // During the start the cover has its own (`MapStartCover`).
        let loading = !model.map.isStarting && (model.map.isBuilding || model.map.renderedEntities.isEmpty)
        HStack(alignment: .top) {
            if loading {
                ProgressView()
                    .padding(12)
                    .glassEffect(.regular, in: .circle)
                    .transition(.blurReplace)
            }
            if let notice = model.positionNotice {
                PositionNoticeView(notice: notice).transition(.blurReplace)
            }
            Spacer(minLength: 0)
            viewControls
        }
        .animation(.smooth, value: loading)
        .animation(.smooth, value: model.positionNotice)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var heading: Float { model.map.mode == .globe ? model.map.globe.heading : model.map.camera.heading }

    /// Turned away from north by more than a degree: only then is the north button shown.
    private var isRotated: Bool { min(heading, 360 - heading) > 1 }

    private var viewControls: some View {
        let map = model.map
        return GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
                VStack(spacing: 0) {
                    if map.mode == .flat {
                        pillButton(map.camera.pitch > 80 ? "3D view" : "Flat map", action: { model.tiltMap(flat: map.camera.pitch <= 80) }) {
                            Text(map.camera.pitch > 80 ? "3D" : "2D").font(.headline)
                        }
                        Divider().frame(width: 28)
                    }
                    pillButton("My position", action: model.showMyPosition) {
                        Image(systemName: "location.fill").font(.title3)
                    }
                    Divider().frame(width: 28)
                    MapStyleMenu()
                }
                .glassEffect(.regular, in: .capsule)
                if isRotated {
                    GlassCircleButton(title: "North up", action: model.turnMapNorth) {
                        Image(systemName: "location.north.line.fill")
                            .font(.title3)
                            .rotationEffect(.degrees(Double(-heading)))
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .animation(.smooth, value: isRotated)
        .animation(.smooth, value: map.mode == .flat)
    }

    private func pillButton(_ title: LocalizedStringKey, action: @escaping () -> Void,
                            @ViewBuilder icon: () -> some View) -> some View {
        Button(action: action) {
            icon()
                .frame(width: 52, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(title)
    }
}

/// Lies on the map while the app starts, until its terrain is sharp (`MapModel.isStarting`): the launch screen's colour,
/// so the app opens without a jump, with a mountain in the free part above the book sheet.
struct MapStartCover: View {
    /// Down to the book sheet.
    var visibleHeight: CGFloat

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 18) {
                Image(systemName: "mountain.2.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(.white.opacity(0.85))
                ProgressView().tint(.white.opacity(0.7))
            }
            .position(x: geo.size.width / 2, y: min(visibleHeight, geo.size.height) / 2)
        }
        .background(Color("LaunchBackground"))
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

/// After "My position" without a position to go to: still being found, no access (and where to allow it), or none found.
private struct PositionNoticeView: View {
    let notice: AppModel.PositionNotice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            switch notice {
            case .locating:
                Image(systemName: "location.magnifyingglass")
                Text("Finding your position…")
            case .denied:
                Image(systemName: "location.slash")
                VStack(alignment: .leading, spacing: 8) {
                    Text("Location access is off. Allow it in Settings › Peaker.")
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("Open Settings", destination: url).fontWeight(.semibold)
                    }
                }
            case .notFound:
                Image(systemName: "location.slash")
                Text("No position found. Try again with a clear view of the sky.")
            }
        }
        .font(.footnote.weight(.medium))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }
}

/// The map's look, right on the map (the layers button): which peaks are labelled, height lines, rivers, tracks, huts,
/// height exaggeration. The peak finder has the same, with height lines, rivers and tracks on its 3D terrain only; that is
/// always true to scale, so it lines up with the labels; its menu has the loupe and the terrain's light too. Both can hide the
/// interface.
struct MapStyleMenu: View {
    @Environment(AppModel.self) private var model
    /// The peak finder's menu.
    var isFinder = false
    var height: CGFloat = 48
    private static let exaggerations: [Double] = [1, 1.3, 1.6, 2]

    var body: some View {
        @Bindable var model = model
        @Bindable var settings = model.settings
        Menu {
            // First: at the end of the finder's long menu it was off the screen on a phone.
            Section {
                Button("Hide interface", systemImage: "eye.slash") { model.hidesInterface = true }
                if isFinder {
                    Toggle("Loupe", systemImage: "scope", isOn: $model.showsLoupe)
                    if showsLight {
                        Button("Light", systemImage: "sun.max") { model.showFinderLight.toggle() }
                    }
                }
            }
            Picker("Peaks", selection: $settings.mapPeakFilter) {
                ForEach(MapPeakFilter.allCases) { Text($0.title).tag($0) }
            }
            if isFinder {
                Toggle("Huts", isOn: $settings.finderHuts)
                Toggle("Slanted names", isOn: $settings.slantedLabels)
                Section("Outlines") {
                    Toggle("Shading", isOn: $settings.finderShading)
                }
                // Drawn on the 3D terrain only, not on the outlines.
                Section("3D terrain") {
                    Toggle("Height lines", isOn: $settings.mapContours)
                    Toggle("Rivers", isOn: $settings.mapRivers)
                    Toggle("Tracks", isOn: $settings.mapTracks)
                }
            } else {
                Toggle("Height lines", isOn: $settings.mapContours)
                Toggle("Rivers", isOn: $settings.mapRivers)
                Toggle("Tracks", isOn: $settings.mapTracks)
                Toggle("Huts", isOn: $settings.mapHuts)
                Picker("Height exaggeration", selection: exaggeration) {
                    ForEach(Self.exaggerations, id: \.self) { Text(verbatim: $0.formatted(.number.precision(.fractionLength(1))) + "×").tag($0) }
                }
                .pickerStyle(.menu)
            }
        } label: {
            Image(systemName: isFinder ? "ellipsis" : "square.3.layers.3d")
                .font(.title3)
                .frame(width: 52, height: height)
                .contentShape(Rectangle())
        }
        // Two Texts: a conditional of two plain strings could pick the unlocalized `StringProtocol` overload.
        .accessibilityLabel(isFinder ? Text("View style") : Text("Map style"))
    }

    /// The light only matters for the 3D terrain (over the camera the outlines are drawn).
    private var showsLight: Bool {
        model.settings.finderStyle == .terrain && !model.showsCamera && !model.horizonStore.noDataHere
    }

    /// The nearest of the offered steps (the setting used to be a slider in 0.1 steps).
    private var exaggeration: Binding<Double> {
        Binding(get: {
            let value = model.settings.mapExaggeration
            return Self.exaggerations.min { abs($0 - value) < abs($1 - value) } ?? value
        }, set: { model.settings.mapExaggeration = $0 })
    }
}

/// Keep the download hint and finder button just above the native book sheet, or at the bottom of the map with the
/// book beside it.
struct MapBottomControls: View {
    @Environment(AppModel.self) private var model
    var besideBook = false
    @Environment(\.locale) private var locale
    @State private var countryCode: String?

    private var mapCenter: GeoCoordinate? {
        let map = model.map
        if map.mode == .globe {
            // A whole-world view has no single country to offer.
            return map.globe.altitude <= 1500 ? map.globe.center : nil
        }
        return map.frame?.coordinate(x: map.camera.target.x, z: map.camera.target.z)
    }

    var body: some View {
        let center = mapCenter
        GeometryReader { geo in
            let frame = geo.frame(in: .global)
            // Beside the book: above the home indicator (not above a keyboard, which counts as safe area too).
            let top = besideBook ? frame.height - min(geo.safeAreaInsets.bottom, 34)
                : min(model.bookSheetTop ?? frame.maxY, frame.maxY) - frame.minY
            let hasRoom = (besideBook || model.bookDetent != .full) && top > geo.safeAreaInsets.top + 68
            let showFinder = hasRoom && !model.isPickingViewpoint
            VStack {
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 10) {
                    if let countryCode, center != nil, !model.packs.isDownloaded(countryCode) {
                        downloadPill(countryCode)
                    }
                    Spacer(minLength: 0)
                    if showFinder {
                        GlassCircleButton(title: "Peak finder", glass: .regular.tint(.alpine),
                                          action: { model.openFinder() }) {
                            Image(systemName: "binoculars.fill").font(.title3).foregroundStyle(.white)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, max(0, frame.height - top + 12))
            .opacity(hasRoom ? 1 : 0)
            .allowsHitTesting(hasRoom)
            .accessibilityHidden(!hasRoom)
        }
        .ignoresSafeArea()
        .task(id: center) {
            guard let center else {
                countryCode = nil
                return
            }
            // Let a drag settle briefly before testing outlines. A newer camera position cancels this lookup.
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let code = await model.map.countryCode(at: center)
            if !Task.isCancelled { countryCode = code?.uppercased() }
        }
    }

    private func downloadPill(_ code: String) -> some View {
        let fallback = model.packs.catalog?.countries.first { $0.code == code }?.name
        let name = CountryDisplay.name(for: code, fallback: fallback, locale: locale)
        return Button {
            model.downloadCountryCode = code
            model.showDownloads = true
        } label: {
            Label("\(name) isn't downloaded yet", systemImage: "arrow.down.circle.fill")
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(minHeight: 44)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
    }
}
