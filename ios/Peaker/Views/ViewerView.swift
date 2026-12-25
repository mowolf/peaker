import PeakerKit
import SwiftUI
import UIKit

/// The app's root: the 3D map (start screen) or the peak finder, with the sheets both use and the lifecycle
/// (sensors run only in the peak finder).
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.screen {
            case .map: MapScreen()
            case .finder: ViewerView().modifier(ViewerSheets())
            }
        }
        .modifier(ViewerLifecycle())
        // GPX, KML, TCX or FIT opened in Peaker from another app or Files.
        .onOpenURL { url in
            if url.isFileURL { model.openTrackFile(url) }
        }
        // Low on memory: caches go, and the finder's 3D terrain when it isn't shown (all rebuilt when needed).
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            model.releaseMemory()
        }
    }
}

/// The peak finder: full-screen panorama (camera or rendered), with floating Liquid Glass controls.
/// Information on top (position and compass, status), what changes the view at the bottom left and on the left
/// edge (phone, camera, eye height), search and settings at the bottom right, and the way back to the map on the
/// right, where the map's peak finder button was.
struct ViewerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isRoomy) private var isRoomy

    var body: some View {
        let noData = model.horizonStore.noDataHere
        ZStack {
            background
            PanoramaView()
                .ignoresSafeArea()
                .task(id: model.canAlignToSkyline) { await model.skylineAligner.run(model) }
            if model.hidesInterface {
                ShowInterfaceButton()
            } else {
                controls
            }
            PictureFeedback()
        }
        .animation(.smooth, value: noData)
        .animation(.smooth, value: model.hidesInterface)
        .animation(.smooth, value: model.showFinderLight)
    }

    @ViewBuilder private var controls: some View {
        let noData = model.horizonStore.noDataHere
        Group {
            VStack(spacing: 12) {
                TopBar()
                StatusBanner()
                SummitPrompt()
                Spacer()
                if noData {
                    NoDataCard()
                    Spacer()
                } else if model.searchTarget != nil {
                    SearchTargetChip()
                } else if model.showsLoupe {
                    LoupeCard()
                } else if model.showsCamera {
                    CalibrationHint()
                }
                if model.showsCamera && model.camera.isRunning { ZoomButtons() }
                if isRoomy && model.showFinderLight { lightCard }
                ControlBar()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            if !noData {
                EyeHeightSlider()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .transition(.opacity)
            }
            EdgeButtons()
        }
        .transition(.opacity)
    }

    /// The light's controls on the terrain, where a sheet would cover the middle of it (iPad).
    private var lightCard: some View {
        FinderLightView(onClose: { model.showFinderLight = false })
            .frame(maxWidth: 420)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .onDisappear { model.showFinderLight = false }
    }

    /// The camera preview stays in the view hierarchy once access is granted (so it isn't rebuilt on every
    /// toggle) and fades in when frames arrive; until then the drawn sky and terrain stay visible.
    private var background: some View {
        ZStack {
            SkyBackground()
            if model.camera.isAuthorized {
                CameraPreview(session: model.camera.session, rotationAngle: model.cameraRotationAngle)
                    .allowsHitTesting(false)
                    .opacity(model.showsCamera && model.camera.isRunning ? 1 : 0)
                    .animation(.easeOut(duration: 0.25), value: model.showsCamera && model.camera.isRunning)
            }
        }
        .ignoresSafeArea()
    }
}

/// The peak finder's sheets: peak details and search, plus settings and offline maps. (Separate from
/// `ViewerView.body`, which otherwise took Xcode > 300 ms to type-check.)
private struct ViewerSheets: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.isRoomy) private var isRoomy

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            .sheet(item: $model.selectedPeak) { peak in
                PeakDetailView(visible: peak)
                    .presentationDetents([.height(420), .large])
            }
            .sheet(item: $model.selectedHut) { hut in
                HutDetailView(hut: hut)
                    .presentationDetents([.height(420), .large])
            }
            .sheet(isPresented: $model.showSearch) {
                PeakSearchView()
                    .presentationDetents([.medium, .large])
            }
            // A card in `ViewerView` where there is room.
            .sheet(isPresented: Binding(get: { model.showFinderLight && !isRoomy },
                                        set: { if !isRoomy { model.showFinderLight = $0 } })) {
                // Small, with the terrain usable above it: the light changes while the slider moves.
                FinderLightView()
                    .presentationDetents([.height(230)])
                    .presentationBackgroundInteraction(.enabled(upThrough: .height(230)))
            }
            .modifier(AppSheets(screen: .finder))
    }
}

/// Settings and offline maps. On the map they are presented from the book sheet (only one sheet can be
/// presented from a view, and the book sheet always is); in the finder from the finder itself.
struct AppSheets: ViewModifier {
    @Environment(AppModel.self) private var model
    /// The screen this is presented from: the new tours' sheet shows on the current one only.
    let screen: AppModel.Screen

    func body(content: Content) -> some View {
        @Bindable var model = model
        content
            // New Apple Health tours found by the automatic check, to pick from.
            .sheet(isPresented: Binding(get: {
                model.imports.pending != nil && model.screen == screen && !model.showSettings && !model.showDownloads
            }, set: { shown in
                if !shown { model.imports.pending = nil }
            })) {
                if let importer = model.imports.pending { HistoryImportView(importer: importer) }
            }
            .sheet(isPresented: $model.showDownloads, onDismiss: { model.downloadCountryCode = nil }) {
                DownloadsView(mapCountryCode: model.downloadCountryCode)
            }
            .sheet(isPresented: $model.showSettings) {
                SettingsView()
            }
    }
}

/// Orientation, recomputing on setting and pack changes, pausing in the background.
private struct ViewerLifecycle: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            // Landscape = wide panorama: track the orientation for the sensors and the camera preview.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in model.updateInterfaceOrientation() }
            .onAppear { model.updateInterfaceOrientation() }
            // The view-distance and eye-height sliders change in steps: wait until they rest before the
            // (expensive) recompute. Cancelled and restarted on every change.
            .task(id: [model.settings.maxDistanceKm, model.settings.eyeHeight]) {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await model.recompute()
            }
            .onChange(of: model.settings.finderShading) { Task { await model.recompute() } }
            .onChange(of: model.settings.fixedViewpointID) { Task { await model.recompute() } }
            .onChange(of: model.packs.version) { model.packsChanged() }
            // A new result moves the search target (new viewpoint) or drops it (no longer visible).
            .onChange(of: model.horizonStore.resultID) { model.refreshSearchTarget() }
            .modifier(SensorLifecycle())
            .modifier(OfflinePhotosLifecycle())
            .modifier(PeakBookSyncLifecycle())
    }
}

/// Camera and motion sensors only run in the peak finder, and not in the background (battery). (Separate from
/// `ViewerLifecycle`: one long modifier chain took the type checker over 10 s.)
private struct SensorLifecycle: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, phase in
                model.setActive(phase == .active && model.screen == .finder)
                model.finderScene.isAppActive = phase == .active
                if phase == .active {
                    model.imports.checkAutomatically(app: model)
                    model.updatePacksAutomatically()
                }
            }
            .onChange(of: scenePhase == .background) { _, inBackground in
                if inBackground { model.enteredBackground() } else { model.leftBackground() }
            }
            .onChange(of: model.screen) { _, screen in
                model.setActive(screen == .finder)
                model.makeRoomForMap()
            }
            .onChange(of: model.power.savesPower, initial: true) { _, saves in
                model.motion.savesPower = saves
                model.map.pausesCinematic = saves
            }
            .onAppear { model.setActive(model.screen == .finder) }
    }
}

/// Runs the peak book's iCloud sync, as the setting says: on every change here, and when the app comes to the front.
private struct PeakBookSyncLifecycle: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: model.settings.syncsPeakBook, initial: true) { _, on in
                model.peakBookSync.setOn(on, book: model.peakBook)
            }
            .onChange(of: model.peakBook.entries) { model.peakBookSync.request() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { model.peakBookSync.request() }
            }
    }
}

/// Keeps the copies of the entries' library photos in line with the peak book, the setting and the connection.
private struct OfflinePhotosLifecycle: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: model.peakBook.entries) { model.updateOfflinePhotos() }
            .onChange(of: model.settings.loadsLibraryPhotos) { model.updateOfflinePhotos() }
            .onChange(of: model.settings.allowsMobileDataDownloads) { model.updateOfflinePhotos() }
            .onChange(of: model.network.isUnmetered) { model.updateOfflinePhotos() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { model.updateOfflinePhotos() }
            }
    }
}

/// Dusk-blue sky for touch mode.
struct SkyBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.06, green: 0.10, blue: 0.22),
                                Color(red: 0.20, green: 0.33, blue: 0.55),
                                Color(red: 0.62, green: 0.70, blue: 0.82)],
                       startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - Top bar

/// Position and compass; a small spinner in its corner while the view is being computed.
private struct TopBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HeadingBar()
            .overlay(alignment: .topTrailing) {
                if model.horizonStore.isComputing {
                    ProgressView()
                        .controlSize(.mini)
                        .padding(.top, 8)
                        .padding(.trailing, 14)
                        .transition(.opacity)
                }
            }
            .animation(.smooth, value: model.horizonStore.isComputing)
    }
}

/// Right edge: back to the map, at the place of the map's peak finder button (`AppModel.finderButtonFraction`), so
/// the two modes swap with taps on one spot; next to it the shutter (a picture of the view, R-6), the loupe and, with
/// the 3D terrain, its light (day and time). Kept clear of the top bar and the bottom controls (which have no room left on
/// a phone in portrait).
private struct EdgeButtons: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            let screen = geo.size.height + insets.top + insets.bottom
            let lowest = geo.size.height - 8 - 52 - 12 - 26  // above the bottom bar
            // Without data the card in the middle needs the room: just above the bottom bar then.
            let wanted = model.horizonStore.noDataHere ? lowest : (model.finderButtonFraction ?? 1) * screen - insets.top
            let highest: CGFloat = 150  // below the top bar and its banners' first line
            let mapY = min(max(wanted, highest), lowest)
            let x = geo.size.width - 16 - 26
            GlassCircleButton(title: "Back to the map", glass: .regular.tint(.alpine), action: { model.openMap() }) {
                Image(systemName: "map.fill").font(.title3).foregroundStyle(.white)
            }
            .position(x: x, y: mapY)
            // Below the map button where there is room, else above it.
            let slots = [mapY + 62, mapY - 62, mapY + 124, mapY - 124, mapY + 186, mapY - 186].filter { $0 >= highest && $0 <= lowest }
            if showsLight, let y = slots.first {
                GlassCircleButton(title: "Light", action: { model.showFinderLight.toggle() }) {
                    Image(systemName: "sun.max.fill").font(.title3).foregroundStyle(.orange)
                }
                .position(x: x, y: y)
                .transition(.scale.combined(with: .opacity))
            }
            if showsShutter, let y = slots.dropFirst(showsLight ? 1 : 0).first {
                GlassCircleButton(title: "Save picture", action: { model.pictureRequest += 1 }) {
                    Image(systemName: "camera.aperture").font(.title3).foregroundStyle(.white)
                }
                .disabled(model.pictureState == .saving)
                .position(x: x, y: y)
                .transition(.scale.combined(with: .opacity))
            }
            // No room for it in landscape on a phone: the layers menu has it too.
            if showsLoupe, let y = slots.dropFirst((showsLight ? 1 : 0) + (showsShutter ? 1 : 0)).first {
                let isOn = model.showsLoupe
                let glass: Glass = isOn ? Glass.regular.tint(.white.opacity(0.35)) : Glass.regular
                GlassCircleButton(title: isOn ? "Hide loupe" : "Show loupe", glass: glass,
                                  action: { model.showsLoupe.toggle() }) {
                    Image(systemName: "scope").font(.title3)
                        .foregroundStyle(isOn ? Color.black.opacity(0.85) : Color.primary)
                }
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .position(x: x, y: y)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.smooth, value: showsLight)
        .animation(.smooth, value: showsShutter)
    }

    /// A picture needs something to show: a computed view.
    private var showsShutter: Bool {
        model.horizonStore.horizon != nil && !model.horizonStore.noDataHere
    }

    private var showsLoupe: Bool { !model.horizonStore.noDataHere }

    /// The light only matters for the 3D terrain (over the camera the outlines are drawn).
    private var showsLight: Bool {
        model.settings.finderStyle == .terrain && !model.showsCamera && !model.horizonStore.noDataHere
    }
}

/// A picture of the view being saved: a short white flash for the shutter, then "Saved to Photos" or why not.
private struct PictureFeedback: View {
    @Environment(AppModel.self) private var model
    @State private var flash = 0.0

    var body: some View {
        ZStack(alignment: .top) {
            Color.white.opacity(flash).ignoresSafeArea().allowsHitTesting(false)
            if let message {
                Label(message.text, systemImage: message.icon)
                    .font(.callout.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.horizontal, 24)
                    .padding(.top, 110)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.smooth, value: model.pictureState)
        .onChange(of: model.pictureRequest) {
            flash = 0.7
            withAnimation(.easeOut(duration: 0.35)) { flash = 0 }
        }
    }

    private var message: (text: String, icon: String)? {
        switch model.pictureState {
        case .idle, .saving: nil
        case .saved: (String(localized: "Saved to Photos"), "checkmark.circle.fill")
        case .failed(let reason): (reason, "exclamationmark.triangle.fill")
        }
    }
}

/// While the interface is hidden: one small button in the top corner that brings it back.
struct ShowInterfaceButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.hidesInterface = false } label: {
            Image(systemName: "eye")
                .font(.callout.weight(.semibold))
                .frame(width: 36, height: 36)
                .contentShape(Circle())
                .glassEffect(.regular, in: .circle)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Show interface")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(.top, 4)
        .padding(.trailing, 16)
        .transition(.opacity)
    }
}

// MARK: - Banners

private struct StatusBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.horizonStore.noDataHere {
                EmptyView()  // the card in the middle says so
            } else if model.pickedViewpoint != nil {
                Button { withAnimation(.smooth) { model.choose(nil) } } label: {
                    banner(icon: "mappin.and.ellipse",
                           text: "Panorama of a place on the map, without the camera. Tap to go back to your position.")
                }
                .buttonStyle(PressScaleStyle())
            } else if let h = model.horizonStore.horizon, h.missingFraction > 0.25 {
                banner(icon: "square.dashed", text: "Part of the view is outside the offline data.")
            } else if model.isFollowingDevice && model.motion.isCompassUncertain {
                banner(icon: "exclamationmark.triangle", text: "Compass is inaccurate. Move the phone in a figure 8.")
            } else if model.fixedViewpoint == nil && model.location.isDenied {
                banner(icon: "location.slash", text: "Location access is off. Allow it in Settings › Peaker, or pick a viewpoint in Peaker's settings.")
            } else if model.camera.isDenied && model.showsCamera {
                banner(icon: "camera", text: "Camera access is off. Allow it in Settings › Peaker.")
            }
        }
        .transition(.move(edge: .top).combined(with: .opacity))
        .animation(.smooth, value: model.horizonStore.noDataHere)
        .animation(.smooth, value: model.pickedViewpoint)
    }

    private func banner(icon: String, text: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
            Text(text)
                .font(.footnote.weight(.medium))
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(.rect(cornerRadius: 20))
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }
}

/// No offline data for the viewpoint: nothing to show, so a card in the middle that can't be closed. Download the
/// country, or look at the panorama of a place already downloaded (picked on the map; the camera stays off).
private struct NoDataCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let hasData = !model.packs.installed.isEmpty
        let elsewhere = model.isUsingDemoViewpoint
        VStack(spacing: 14) {
            Image(systemName: "mountain.2")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            VStack(spacing: 4) {
                Text(elsewhere ? "No offline data for this place" : "No offline data here")
                    .font(.headline)
                Text(hasData
                     ? "Download this country to see the mountains around you, or look at the view from a place you have downloaded."
                     : "Download this country to see the mountains around you.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 10) {
                Button { model.showDownloads = true } label: {
                    Label("Download Offline Data", systemImage: "arrow.down.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(Color.alpine)
                if hasData {
                    Button { model.startPickingViewpoint() } label: {
                        Label("Pick a Place on the Map", systemImage: "mappin.and.ellipse")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }
                if elsewhere {
                    Button { model.choose(nil) } label: {
                        Label("Back to My Position", systemImage: "location")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                }
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(maxWidth: 400)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .transition(.scale(scale: 0.95).combined(with: .opacity))
    }
}

/// Standing on a summit (GPS): offer to record the climb, once per peak and day.
private struct SummitPrompt: View {
    @Environment(AppModel.self) private var model
    @State private var failed = false
    @State private var recorded = 0

    var body: some View {
        Group {
            if let summit = model.summitToRecord {
                HStack(spacing: 12) {
                    Image(systemName: "flag.fill")
                        .font(.title3)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("On \(summit.displayName(language: model.settings.peakLanguage))")
                            .font(.subheadline.weight(.semibold))
                        Text(failed ? "Couldn't save. Try again from the peak's details." : "Mark it as climbed today?")
                            .font(.caption)
                            .foregroundStyle(failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    }
                    Spacer(minLength: 4)
                    Button("Climbed") { record(summit) }
                        .buttonStyle(.glassProminent)
                        .tint(.green)
                    Button { withAnimation(.smooth) { model.dismissSummitPrompt() } } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.bold))
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Not now")
                }
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: model.summitToRecord?.id)
        .sensoryFeedback(.success, trigger: recorded)
    }

    private func record(_ summit: PeakInfo) {
        do {
            _ = try withAnimation(.smooth) {
                try model.peakBook.markClimbed(summit, on: DayDate(Date()), language: model.settings.peakLanguage)
            }
            failed = false
            recorded += 1
        } catch {
            failed = true
        }
    }
}

/// While the camera is shown, the lines are aligned with the image (compass error): by themselves where the skyline
/// is clear, else by dragging.
private struct CalibrationHint: View {
    @Environment(AppModel.self) private var model

    private var isMatched: Bool { model.skylineAligner.isMatched && !model.isAlignedByHand }

    private var message: LocalizedStringKey {
        if model.isAlignedByHand { return "Aligned by hand." }
        if isMatched { return "Lined up with the skyline." }
        return "Lines off? Drag to line them up with the mountains."
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isMatched ? "checkmark.circle.fill" : "hand.draw")
                .font(.title3)
                .foregroundStyle(isMatched ? Color.green : Color.primary)
            Text(message)
                .font(.footnote.weight(.medium))
            if model.isAlignedByHand {
                Button("Reset") { model.resetAlignment() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .transition(.blurReplace)
    }
}

/// The peak picked in search: which way to turn, tap for details, ✕ to stop highlighting it.
private struct SearchTargetChip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let target = model.searchTarget {
            HStack(spacing: 10) {
                Button { model.selectedPeak = target } label: {
                    HStack(spacing: 10) {
                        Image(systemName: icon)
                            .font(.title3)
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(target.peak.displayName(language: model.settings.peakLanguage))
                                .font(.subheadline.weight(.semibold))
                            Text(hint)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button { withAnimation(.smooth) { model.clearSearchTarget() } } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop highlighting")
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .transition(.blurReplace)
        }
    }

    /// Within this many degrees the peak counts as straight ahead.
    private static let aheadTolerance = 10.0

    private var turn: Double { model.turnToSearchTarget ?? 0 }

    private var icon: String {
        if abs(turn) <= Self.aheadTolerance { return "scope" }
        return turn > 0 ? "arrow.turn.up.right" : "arrow.turn.up.left"
    }

    private var hint: String {
        if abs(turn) <= Self.aheadTolerance { return String(localized: "Ahead") }
        let degrees = Int(abs(turn).rounded())
        return turn > 0 ? String(localized: "Turn \(degrees)° right") : String(localized: "Turn \(degrees)° left")
    }
}

// MARK: - Eye height

/// Eye height above the ground, on the right edge: a vertical slider from the ground up to 10 km (from there the
/// horizon is already beyond the longest view distance, so higher shows nothing more). Logarithmic, so the first
/// metres are as easy to set as kilometres. Dragging moves the knob relative to where it was (no jump on touch).
private struct EyeHeightSlider: View {
    @Environment(AppModel.self) private var model
    @State private var dragStart: Double?

    static let maxHeight = 10_000.0
    private static let scale = log(maxHeight + 1)
    private static let knob: CGFloat = 22

    /// Height (m) ⇄ slider position 0…1.
    static func position(_ metres: Double) -> Double { log(max(0, metres) + 1) / scale }
    static func height(_ position: Double) -> Double {
        let h = exp(min(max(position, 0), 1) * scale) - 1
        let step: Double = h < 10 ? 0.1 : h < 100 ? 1 : h < 1000 ? 10 : 100
        return min(maxHeight, (h / step).rounded() * step)
    }

    var body: some View {
        let position = Self.position(model.settings.eyeHeight)
        VStack(spacing: 8) {
            Image(systemName: "arrow.up.and.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            GeometryReader { geo in
                let travel = Swift.max(1, geo.size.height - Self.knob)
                let lift = Self.knob / 2 + travel * position
                ZStack(alignment: .bottom) {
                    Capsule().fill(.white.opacity(0.22)).frame(width: 4)
                    Capsule().fill(.white).frame(width: 4, height: lift)
                    Circle()
                        .fill(.white)
                        .frame(width: Self.knob, height: Self.knob)
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .offset(y: -(lift - Self.knob / 2))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let start = dragStart ?? position
                            if dragStart == nil { dragStart = start }
                            set(Self.height(start - value.translation.height / travel))
                        }
                        .onEnded { _ in dragStart = nil }
                )
            }
            Text(label)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 4)
        .frame(width: 50, height: 240)
        .glassEffect(.regular, in: .capsule)
        .sensoryFeedback(.selection, trigger: model.settings.eyeHeight == 0 || model.settings.eyeHeight == Self.maxHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Eye height")
        .accessibilityValue(label)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(Self.height(position + 0.05))
            case .decrement: set(Self.height(position - 0.05))
            @unknown default: break
            }
        }
    }

    private func set(_ metres: Double) {
        if metres != model.settings.eyeHeight { model.settings.eyeHeight = metres }
    }

    private var label: String {
        let h = model.settings.eyeHeight
        if model.settings.units == .metric {
            if h < 10 { return String(format: "%.1f m", h) }
            if h < 1000 { return "\(Int(h.rounded())) m" }
            return String(format: "%.1f km", h / 1000)
        }
        let feet = h / 0.3048
        return feet < 10_000 ? "\(Int(feet.rounded())) ft" : String(format: "%.1f mi", feet / 5280)
    }
}

// MARK: - Bottom controls

/// The camera's lenses, as in Apple's Camera: 1×, 2×, the telephoto and twice that. The one in use shows the exact
/// zoom, which pinching sets too.
private struct ZoomButtons: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let zoom = model.camera.zoom
        let factor = model.cameraZoomFactor
        let current = zoom.step(at: factor)
        HStack(spacing: 2) {
            ForEach(zoom.steps, id: \.self) { step in
                button(step, factor: factor, isCurrent: step == current)
            }
        }
        .padding(3)
        .glassEffect(.regular, in: .capsule)
        .sensoryFeedback(.selection, trigger: current)
        .transition(.opacity)
    }

    private func button(_ step: Double, factor: Double, isCurrent: Bool) -> some View {
        let shown: Double = isCurrent ? factor : step
        let label: String = shown.formatted(.number.precision(.fractionLength(0...1))) + (isCurrent ? "×" : "")
        return Button { model.setCameraZoom(step) } label: {
            Text(verbatim: label)
                .font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundStyle(isCurrent ? Color.yellow : Color.primary)
                .frame(width: 44, height: 36)
                .background(Capsule().fill(.black.opacity(isCurrent ? 0.35 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Zoom \(step.formatted())×")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// The peak finder's bottom bar: the phone-following (immersive) and camera toggles on the left; search and
/// settings in one pill on the right. The camera is off for a place other than your position.
private struct ControlBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GlassEffectContainer(spacing: 16) {
            // Three buttons and the three-part pill: 10 pt apart they fit a 393 pt wide phone.
            HStack(spacing: 10) {
                ToggleButton(title: model.isFollowingDevice ? "Stop following the phone" : "Follow the phone",
                             icon: "gyroscope", isOn: model.isFollowingDevice) {
                    model.setFollowing(!model.isFollowingDevice)
                }
                .disabled(!model.motion.isAvailable)

                if !model.isUsingDemoViewpoint {
                    ToggleButton(title: model.showsCamera ? "Hide camera" : "Show camera",
                                 icon: model.showsCamera ? "camera.fill" : "camera", isOn: model.showsCamera) {
                        model.setCamera(!model.showsCamera)
                    }
                    .transition(.scale.combined(with: .opacity))
                }

                // The drawn view's style; over the camera the outlines are always drawn.
                if !model.showsCamera {
                    let terrain = model.settings.finderStyle == .terrain
                    ToggleButton(title: terrain ? "Show outlines" : "Show 3D terrain",
                                 icon: terrain ? "mountain.2.fill" : "mountain.2", isOn: terrain) {
                        model.settings.finderStyle = terrain ? .outline : .terrain
                    }
                    .transition(.scale.combined(with: .opacity))
                }
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    pillButton("Find a peak", icon: "magnifyingglass") { model.showSearch = true }
                    Divider().frame(height: 28)
                    MapStyleMenu(isFinder: true, height: 52)
                    Divider().frame(height: 28)
                    pillButton("Settings", icon: "gearshape") { model.showSettings = true }
                }
                .glassEffect(.regular, in: .capsule)
            }
        }
        .animation(.smooth, value: model.isUsingDemoViewpoint)
        .animation(.smooth, value: model.isFollowingDevice)
        .animation(.smooth, value: model.showsCamera)
        .animation(.smooth, value: model.settings.finderStyle)
    }
}

extension ControlBar {
    private func pillButton(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title3)
                .frame(width: 52, height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(title)
    }
}

/// Round 52 pt glass button.
///
/// The glass and the hit area are part of the button's label: with the glass applied outside the button,
/// only the small icon itself reacted to taps and taps on the rest of the circle went to the glass.
/// Press feedback comes from the button style instead of interactive glass, which handles touches itself.
struct GlassCircleButton<Icon: View>: View {
    let title: LocalizedStringKey
    var glass: Glass = .regular
    let action: () -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        Button(action: action) {
            icon()
                .frame(width: 52, height: 52)
                .contentShape(Circle())
                .glassEffect(glass, in: .circle)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel(title)
    }
}

/// Shrinks the label slightly while pressed.
struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

private struct ToggleButton: View {
    let title: LocalizedStringKey
    let icon: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        // On: a light, neutral glass and the filled symbol (no colour in the bottom bar).
        GlassCircleButton(title: title, glass: isOn ? Glass.regular.tint(.white.opacity(0.35)) : Glass.regular,
                          action: action) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(isOn ? Color.black.opacity(0.85) : Color.primary)
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
