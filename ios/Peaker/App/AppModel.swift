import CoreLocation
import UIKit
import Foundation
import Observation
import PeakerKit

@MainActor
@Observable
final class AppModel {
    let settings = AppSettings()
    let packs = PackStore()
    let location = LocationService()
    let motion = MotionService()
    let camera = CameraService()
    let network = NetworkMonitor()
    let countryLocator = CountryLocator()
    /// Horizon, visible peaks and sun for the current viewpoint.
    let horizonStore: HorizonStore
    /// Climbed peaks, wishlist and diary entries (Markdown files in Documents).
    let peakBook = PeakBook()
    /// Keeps the peak book in line with iCloud Drive (with the setting on).
    let peakBookSync = PeakBookSync()
    let power = PowerState()
    /// What earlier imports read, and the automatic check for new Apple Health workouts.
    let imports = TourImports()
    /// The 3D map (kept while closed, so reopening shows the same place at once).
    let map: MapModel
    /// The peak book's tracks, simplified for the map.
    let mapTracks = MapTracks()
    /// Copies of the library photos that entries link to (with the setting on).
    let offlinePhotos = OfflinePhotos()
    /// Countries and mountain regions for the filters of the tour lists.
    let tourPlaces = TourPlaces()
    /// The huts around the map's middle.
    let mapHuts = MapHuts()
    /// The peak finder's terrain in 3D (the "3D terrain" style), built around the viewpoint.
    @ObservationIgnored private(set) lazy var finderScene = FinderScene(loader: horizonStore.tileLoader, map: map)
    /// 3D pictures of the peak book's peaks, rendered from the downloaded elevation data (or tiles fetched for them).
    @ObservationIgnored private(set) lazy var portraits = PeakPortraits(
        tileLoader: horizonStore.tileLoader, landCover: map.landCover, packs: packs,
        allowsMobileData: { [settings] in settings.allowsMobileDataDownloads })

    init() {
        // One cache of decoded elevation tiles for the finder, its 3D terrain, the map and the peak portraits:
        // separate caches held the same tiles twice (up to ~400 MB each with 30 m tiles).
        let tiles = TileLoader()
        horizonStore = HorizonStore(tileLoader: tiles)
        map = MapModel(tileLoader: tiles)
    }

    /// iOS is low on memory: drop what is rebuilt on demand (decoded tiles and land cover, the finder's 3D terrain
    /// or the map's layers, whichever isn't shown).
    func releaseMemory() {
        if screen == .finder { map.release() } else { finderScene.release() }
        Task { await releaseCaches() }
    }

    private func releaseCaches() async {
        await horizonStore.tileLoader.releaseMemory()
        await map.landCover.releaseMemory()
        await map.overviewTiles.releaseMemory()
    }

    @ObservationIgnored private var backgroundRelease: Task<Void, Never>?

    /// In the background: free the finder's 3D terrain, the map's layers if the finder is open, and the caches, so
    /// iOS is less likely to end the suspended app. Only after a moment: coming right back (a message, a look at
    /// another app) finds everything as it was.
    func enteredBackground() {
        guard backgroundRelease == nil else { return }
        let time = BackgroundTime(name: "Free memory") { [weak self] in self?.finderScene.release() }
        backgroundRelease = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled {
                finderScene.release()
                if screen == .finder { map.release() }
                await releaseCaches()
            }
            time.end()
        }
    }

    /// Back in the foreground: what was freed is built again if it's on screen.
    func leftBackground() {
        backgroundRelease?.cancel()
        backgroundRelease = nil
        updateFinderScene()
        // A layer iOS didn't let the GPU draw in the background.
        if screen == .map, map.mode == .flat { refreshMap() }
    }

    /// The map was opened and has layers to build: the finder's 3D terrain (~400 MB) goes first, both together made
    /// the app's highest memory peak. Without a build it is kept, so switching back is instant.
    func makeRoomForMap() {
        if screen == .map, map.isBuilding || map.sceneEntities.isEmpty { finderScene.release() }
    }

    /// Current interface orientation (portrait, or landscape for the wide panorama view).
    private(set) var interfaceOrientation: UIInterfaceOrientation = .portrait

    /// Read the orientation from the window scene (called when the view's size changes).
    func updateInterfaceOrientation() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let orientation = scene?.effectiveGeometry.interfaceOrientation ?? .portrait
        if orientation != .unknown, orientation != interfaceOrientation { interfaceOrientation = orientation }
        // From one landscape straight to the other the views keep their size: the scene tells.
        if sceneGeometry == nil, let scene {
            sceneGeometry = scene.observe(\.effectiveGeometry) { [weak self] _, _ in
                Task { @MainActor in self?.updateInterfaceOrientation() }
            }
        }
    }
    @ObservationIgnored private var sceneGeometry: NSKeyValueObservation?

    /// The screen's top edge in device coordinates, for turning the device attitude into the view.
    private var screenUp: Vec3 {
        switch interfaceOrientation {
        case .landscapeRight: Vec3(1, 0, 0)  // home side right: the device's +x points up
        case .landscapeLeft: Vec3(-1, 0, 0)
        case .portraitUpsideDown: Vec3(0, -1, 0)
        default: Vec3(0, 1, 0)
        }
    }

    /// Rotation for the camera preview so the image is upright in the current orientation.
    var cameraRotationAngle: CGFloat {
        switch interfaceOrientation {
        case .landscapeRight: 0
        case .landscapeLeft: 180
        case .portraitUpsideDown: 270
        default: 90
        }
    }

    /// Direction follows the device (gyro + compass). Off = the user drags the view.
    private(set) var isFollowingDevice = false
    /// Live camera behind the lines (only while following the device).
    private(set) var showsCamera = false

    // Manual view direction.
    var touchYaw: Double = 255
    var touchPitch: Double = 3
    /// Zoom, shared by the drawn and the camera view: field of view across the screen's long side (degrees).
    /// In portrait that's the height, in landscape the width, so rotating keeps the same scale.
    /// Starts at the camera's native angle so both views show the same framing; pinch changes it.
    /// While the camera is shown it is limited to what the lens can do (no wider than its native angle).
    private(set) var fieldOfView: Double = 65
    /// The user pinched: don't reset the zoom to the camera's native angle any more.
    var hasZoomed = false

    /// Correction on top of the sensors (compass error): found from the skyline in the camera image
    /// (`SkylineAligner`), or dragged by hand while the camera is shown, which then has the last word.
    var headingOffset: Double = 0
    var pitchOffset: Double = 0
    var isAlignedByHand = false
    let skylineAligner = SkylineAligner()
    /// The skyline in the camera image can correct the compass now.
    var canAlignToSkyline: Bool {
        settings.alignsToCamera && showsCamera && camera.isRunning && !isAlignedByHand && horizonStore.horizon != nil
            && settings.eyeHeight <= 10  // from higher up, the camera sees another skyline than the computed one
    }

    /// The loupe with its crosshair in the middle of the finder's view (`FinderLoupe`).
    var showsLoupe = false
    @ObservationIgnored private var aimedID: String?
    /// The peak the loupe points at (none while it is off): close to the middle of the view, closer zoomed in.
    func aimPeak() -> VisiblePeak? {
        guard showsLoupe else { return nil }
        let peak = Aim.nearest(horizonStore.visiblePeaks, to: cameraPose(size: Self.headingProbeSize).forward,
                               within: fieldOfView * 0.025, current: aimedID)
        aimedID = peak?.id
        return peak
    }

    /// A peak tapped in the peak finder: its details as a sheet there. (On the map, peaks open in the book sheet.)
    var selectedPeak: VisiblePeak?
    /// The hut tapped in the finder: its page.
    var selectedHut: HutInfo?
    var showDownloads = false
    var downloadCountryCode: String?
    var showSettings = false
    /// The peak finder's search.
    var showSearch = false
    /// The peak finder's light controls (date and time the 3D terrain is lit for).
    var showFinderLight = false
    /// All controls hidden (layers menu › Hide interface), in the finder and on the map, except one small button
    /// that brings them back; the view itself (labels, sun, the layers' settings) stays as it is.
    var hidesInterface = false
    /// A picture of the finder's view to save (R-6): counted up by the shutter button, made by `PanoramaView`.
    var pictureRequest = 0
    enum PictureState: Equatable { case idle, saving, saved, failed(String) }
    /// Where the last picture got to (the confirmation or the error shows for a moment).
    var pictureState = PictureState.idle
    /// The app's two modes: the 3D map (start screen) and the peak finder (camera / panorama).
    enum Screen { case map, finder }
    var screen = Screen.map

    /// The sheet that always lies on the map: the peak book, peak cards and search. Collapsed to a search bar,
    /// a card with the stats, or the whole book.
    enum BookDetent { case bar, peek, full }
    var bookDetent = BookDetent.peek
    /// What the book sheet shows on top of the book.
    enum BookRoute: Hashable {
        case entry(String)
        case editor(String)
        case peak(VisiblePeak)
        case hut(HutInfo)
        case search

        /// Peak cards and search are replaced by the next peak card instead of piling up.
        var isTransient: Bool {
            switch self {
            case .peak, .hut, .search: true
            case .entry, .editor: false
            }
        }
    }
    var bookPath: [BookRoute] = []
    /// Asks the peak book for a new entry (keyboard shortcut); it resets this.
    var wantsNewEntry = false

    /// The peak book's search page, at full height.
    func openBookSearch() {
        if bookPath.last != .search { bookPath.append(.search) }
        bookDetent = .full
    }

    /// Top edge of the book sheet on screen (global coordinates), for the peak finder button riding on it.
    var bookSheetTop: CGFloat?
    /// Where the map's peak finder button last was (its centre, as a fraction of the screen height): the
    /// finder's map button sits at the same place, so the two modes swap with taps on one spot.
    var finderButtonFraction: CGFloat?

    /// A place picked on the map whose panorama the finder shows instead of the GPS position (e.g. when there is
    /// no offline data where you are). Not kept across launches; the camera is off while it is used.
    private(set) var pickedViewpoint: GeoCoordinate?
    /// The map is open to pick that place (a crosshair in the middle of the map).
    private(set) var isPickingViewpoint = false

    /// What the map says after "My position" while there is no position to go to (`showMyPosition`).
    enum PositionNotice { case locating, denied, notFound }
    var positionNotice: PositionNotice?
    /// Waits for the position to go to, or for the notice to have been read.
    @ObservationIgnored var positionTask: Task<Void, Never>?

    @ObservationIgnored private var startViewShown = false

    /// Close the finder's peak and hut pages and its search.
    private func closeFinderSheets() {
        selectedPeak = nil
        selectedHut = nil
        showSearch = false
    }

    /// Show a place on the map (a peak: always labelled). Closes the finder's sheets, switches to the map.
    /// - Parameter distance: of the camera (km); nil: as it is, closer for a peak.
    func showOnMap(coordinate: GeoCoordinate, peakID: String?, distance: Float? = nil) {
        map.stopCinematic()
        map.pinnedPeakID = peakID
        mapHuts.highlighted = nil
        closeFinderSheets()
        showSettings = false
        showDownloads = false
        screen = .map
        map.focus(on: coordinate, distance: distance ?? (peakID == nil ? nil : 9), settings: settings, packs: packs.snapshot(),
                  packVersion: packs.version)
    }

    /// An entry's "Show on map": switch to the map, lower the book sheet so the map shows, and circle the peak
    /// (cinematic view). The entry stays open in the sheet.
    func circleOnMap(_ peak: PeakEntry.Peak, resolvedID: String? = nil) {
        guard let info = peakInfo(peak, resolvedID: resolvedID) else { return }
        closeFinderSheets()
        screen = .map
        if bookDetent == .full { bookDetent = .peek }
        mapHuts.highlighted = nil
        map.stopCinematic()
        map.startCinematic(around: info, settings: settings, packs: packs.snapshot(), packVersion: packs.version)
    }

    /// An entry's peak as installed peak data (names, prominence, Wikipedia), else from what the entry stores.
    func peakInfo(_ peak: PeakEntry.Peak, resolvedID: String? = nil) -> PeakInfo? {
        guard let coordinate = peak.coordinate else { return nil }
        let id = resolvedID ?? peak.id
        return id.flatMap { PeakDatabase.peaks(ids: [$0], in: packs.snapshot().peakDatabases, includeWorld: true)[$0] }
            ?? PeakInfo(id: id ?? "\(coordinate.latitude),\(coordinate.longitude)", name: peak.displayName,
                        coordinate: coordinate, elevation: peak.elevation, importance: 1)
    }

    /// An entry's "Show on map" when it has a track but no peak: switch to the map, lower the book sheet and
    /// look at the track from its start, far enough out for the whole tour to fit.
    func showTrackOnMap(_ path: String) {
        let url = peakBook.trackURL(path)
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> (start: GeoCoordinate, span: Double)? in
                guard let data = try? Data(contentsOf: url),
                      let track = try? ActivityFile.parse(data).withoutJumps(),
                      let start = track.segments.first?.first?.coordinate, let b = track.bounds else { return nil }
                let span = Geo.distance(GeoCoordinate(latitude: b.south, longitude: b.west),
                                        GeoCoordinate(latitude: b.north, longitude: b.east))
                return (start, span)
            }.value
            guard let found else { return }
            map.stopCinematic()
            map.pinnedPeakID = nil
            mapHuts.highlighted = nil
            closeFinderSheets()
            screen = .map
            if bookDetent == .full { bookDetent = .peek }
            // Camera distance in km: about the track's extent, so it fits above the sheet.
            map.focus(on: found.start, distance: Float(min(80, max(3, found.span / 1000 * 1.4))),
                      settings: settings, packs: packs.snapshot(), packVersion: packs.version)
        }
    }

    /// A peak as seen from where you are (direction and distance; on the horizon until the view computes it).
    func visiblePeak(_ peak: PeakInfo) -> VisiblePeak {
        let from = herePosition ?? peak.coordinate
        return VisiblePeak(peak: peak, azimuth: Geo.bearing(from: from, to: peak.coordinate), altitude: 0,
                           distance: Geo.distance(from, peak.coordinate))
    }

    /// A peak tapped on the map or found in its search: its card in the book sheet. Found peaks are also circled
    /// on the map (`circle`); a tapped one is already in view.
    func showPeakCard(_ peak: PeakInfo, circle: Bool) {
        mapHuts.highlighted = nil
        let visible = visiblePeak(peak)
        while let last = bookPath.last, last.isTransient { bookPath.removeLast() }
        bookPath.append(.peak(visible))
        screen = .map
        bookDetent = .peek
        if circle {
            map.stopCinematic()
            map.startCinematic(around: peak, settings: settings, packs: packs.snapshot(), packVersion: packs.version)
        } else {
            map.pinnedPeakID = peak.id
        }
    }

    /// A hut tapped on the map: its page in the book sheet.
    func showHutCard(_ hut: HutInfo) {
        while let last = bookPath.last, last.isTransient { bookPath.removeLast() }
        bookPath.append(.hut(hut))
        bookDetent = .peek
        map.pinnedPeakID = nil
        mapHuts.highlighted = hut
    }

    /// A hut page's "Show on map": the map around the hut, which is marked (also with the huts switched off).
    func showHutOnMap(_ hut: HutInfo) {
        showOnMap(coordinate: hut.coordinate, peakID: nil, distance: 5)
        if bookDetent == .full { bookDetent = .peek }
        mapHuts.highlighted = hut
    }

    /// A hut of an entry as installed data (kind, operator, website), else from what the entry stores; nil for one
    /// typed by hand.
    func hutInfo(_ hut: PeakEntry.Peak) -> HutInfo? {
        if let id = hut.id, let found = HutDatabase.hut(id: id, in: packs.snapshot().peakDatabases) { return found }
        guard let coordinate = hut.coordinate else { return nil }
        return HutInfo(id: hut.id ?? "\(coordinate.latitude),\(coordinate.longitude)", name: hut.displayName, names: [:],
                       coordinate: coordinate, elevation: hut.elevation, kind: .hut, operatorName: nil, website: nil,
                       beds: nil)
    }

    /// From the finder to the map around your position (or the start view, the first time). After the panorama of a
    /// place picked on the map or a summit: the map as it was, and the finder is back at your position.
    func openMap() {
        screen = .map
        if pickedViewpoint != nil {
            leavePickedPlace()
        } else if let here = ownPosition, startViewShown {
            map.focus(on: here, settings: settings, packs: packs.snapshot(), packVersion: packs.version)
        }
    }

    /// From the map to the peak finder: always at your position (or the viewpoint chosen in Settings), also when a
    /// picked place was left by another way than the finder's map button ("Show on map").
    func openFinder() {
        if pickedViewpoint != nil { leavePickedPlace() }
        screen = .finder
    }

    private func leavePickedPlace() {
        pickedViewpoint = nil
        clearSearchTarget()  // its direction was from that place
        horizonStore.clear()  // not that summit's view (and "mark as climbed") until yours is computed
        Task { await recompute(force: true) }
    }

    /// The start view: the camera circles your most recently climbed peak (wherever it is). Without climbs, the
    /// highest mountain of the country you are in, once its data is downloaded; without it, the map offers the
    /// download. Waits up to ~10 s for a first position; without one, the globe.
    /// The last start's peak is remembered, so the map starts there at once, without waiting for the peak book; a
    /// newer climb found in it then takes over.
    func showStartView() async {
        guard !startViewShown else { return }
        startViewShown = true
        defer { if Task.isCancelled && canChooseStartView { startViewShown = false } }
        guard !Task.isCancelled, canChooseStartView else { return }
        map.preload()
        let remembered = StartPeak.saved
        if let remembered {
            map.startCinematic(around: remembered.info, settings: settings, packs: packs.snapshot(), packVersion: packs.version)
        }
        let moves = map.userMoves
        // The peak book must be read first to know the most recent climb.
        for _ in 0..<50 where !peakBook.isLoaded {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        if remembered != nil {
            guard peakBook.isLoaded else { return }
            let peak = lastClimbedPeak()
            StartPeak.saved = peak.map(StartPeak.init)
            // Another peak now, and the view is still the one the app started with.
            if let peak, peak.id != remembered?.id, map.isCinematic, map.userMoves == moves {
                map.startCinematic(around: peak, settings: settings, packs: packs.snapshot(), packVersion: packs.version)
            }
            return
        }
        guard canChooseStartView else { return }
        if let peak = lastClimbedPeak() {
            StartPeak.saved = StartPeak(peak)
            map.startCinematic(around: peak, settings: settings, packs: packs.snapshot(), packVersion: packs.version)
            return
        }
        var here = ownPosition ?? currentViewpoint
        for _ in 0..<50 {
            if here != nil || location.isDenied { break }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            here = ownPosition ?? currentViewpoint
        }
        guard !Task.isCancelled, canChooseStartView else { return }
        guard let here else {
            map.showGlobe(center: map.globe.center, altitude: map.globe.altitude, settings: settings,
                          packs: packs.snapshot(), packVersion: packs.version)
            return
        }
        var code = await map.countryCode(at: here)
        if code == nil { code = await countryLocator.countryCode(at: here) }
        guard !Task.isCancelled, canChooseStartView else { return }
        guard let code = code?.uppercased(), packs.isDownloaded(code) else {
            map.focus(on: here, distance: 300, settings: settings, packs: packs.snapshot(), packVersion: packs.version)
            return
        }
        let peak = await highestPeak(country: code, box: catalogEntry(code).flatMap(Self.box))
        guard !Task.isCancelled, canChooseStartView else { return }
        if let peak {
            map.startCinematic(around: peak, settings: settings, packs: packs.snapshot(), packVersion: packs.version)
        } else {
            map.focus(on: here, settings: settings, packs: packs.snapshot(), packVersion: packs.version)
        }
    }

    /// Until the map shows its terrain, the finder's view waits: both together took much longer. Not for long, and not
    /// once the finder is open.
    private func waitForMapStart() async {
        while screen == .map, map.isStarting, Date.now < launched.addingTimeInterval(5) {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }

    @ObservationIgnored private let launched = Date.now

    private var canChooseStartView: Bool { map.frame == nil && map.mode == .flat }

    private func catalogEntry(_ code: String) -> Catalog.CountryEntry? {
        packs.catalog?.countries.first { $0.code.caseInsensitiveCompare(code) == .orderedSame }
    }

    /// The first peak of the most recent climb (from the peak database when installed, else the entry's own).
    private func lastClimbedPeak() -> PeakInfo? {
        let databases = packs.snapshot().peakDatabases
        for stored in peakBook.entries where stored.entry.status == .summited {  // newest first
            for (peak, resolved) in zip(stored.entry.peaks, stored.resolvedIDs) {
                guard let coordinate = peak.coordinate else { continue }
                if let id = resolved ?? peak.id, let info = PeakDatabase.peaks(ids: [id], in: databases)[id] { return info }
                return PeakInfo(id: peak.id ?? "entry:\(stored.fileName)", name: peak.displayName,
                                coordinate: coordinate, elevation: peak.elevation, importance: 1)
            }
        }
        return nil
    }

    /// The country's highest mountain (inside its outline, border summits included).
    private func highestPeak(country: String, box: GeoBox?) async -> PeakInfo? {
        guard let box else { return nil }
        let databases = packs.snapshot().peakDatabases
        let candidates = await Task.detached { PeakDatabase.highestPeaks(in: databases, box: box) }.value
        for peak in candidates {
            if await isIn(country, peak.coordinate) { return peak }
        }
        return nil
    }

    /// In the country, or within ~3 km of it: summits on a border (Everest, Matterhorn, Mont Blanc) belong to
    /// both countries, and the simplified outlines can put the summit point just across.
    private func isIn(_ country: String, _ c: GeoCoordinate) async -> Bool {
        let d = 0.03
        for (dLat, dLon) in [(0.0, 0.0), (d, 0), (-d, 0), (0, d), (0, -d)] {
            let p = GeoCoordinate(latitude: c.latitude + dLat, longitude: c.longitude + dLon / cos(c.latitude * .pi / 180))
            if await map.countryCode(at: p) == country { return true }
        }
        return false
    }

    private static func box(_ entry: Catalog.CountryEntry) -> GeoBox? {
        guard entry.bbox.count == 4 else { return nil }
        return GeoBox(south: entry.bbox[1], north: entry.bbox[3], west: entry.bbox[0], east: entry.bbox[2])
    }

    /// Packs were installed or removed: recompute the view and re-match the peak book.
    func packsChanged() {
        Task { await recompute() }
        Task { await peakBook.setDatabases(packs.snapshot().peakDatabases, version: packs.version) }
    }

    /// The peak picked in search: highlighted in the view, with a marker at the screen edge while it is off screen.
    private(set) var searchTarget: VisiblePeak?

    /// Highlight a peak found by search. In touch mode the view turns to it; while following the phone the
    /// marker shows which way to turn.
    func find(_ peak: VisiblePeak) {
        searchTarget = peak
        if !isFollowingDevice {
            touchYaw = peak.azimuth
            touchPitch = max(-45, min(45, peak.altitude))
        }
    }

    func clearSearchTarget() { searchTarget = nil }

    /// The peak finder from the summit of `peak` (the peak page's and the entry page's binoculars): its panorama,
    /// drawn (the camera doesn't show that place), as on a place picked on the map. Turn the phone or drag to look
    /// around; the map button leaves it.
    func viewFromSummit(_ peak: PeakInfo) {
        selectedPeak = nil
        selectedHut = nil
        pickViewpoint(peak.coordinate)
    }

    /// After a recompute: the target's new direction when it is visible; a peak found although it isn't
    /// visible (too far, hidden) keeps its direction from where it was searched.
    func refreshSearchTarget() {
        guard let target = searchTarget else { return }
        if let visible = horizonStore.visiblePeaks.first(where: { $0.id == target.id }) {
            searchTarget = visible
        } else if let here = currentViewpoint {
            searchTarget = VisiblePeak(peak: target.peak, azimuth: Geo.bearing(from: here, to: target.peak.coordinate),
                                       altitude: target.altitude, distance: Geo.distance(here, target.peak.coordinate))
        }
    }

    /// Degrees to turn right (negative: left) to face the search target.
    var turnToSearchTarget: Double? {
        searchTarget.map { Geo.angleDifference($0.azimuth, heading) }
    }

    /// The place picked on the map, else the fixed viewpoint chosen in Settings, if any (else GPS).
    var fixedViewpoint: Viewpoint? {
        if let c = pickedViewpoint {
            return Viewpoint(id: "picked", name: String(localized: "Chosen place"), region: String(format: "%.4f°, %.4f°", c.latitude, c.longitude),
                             coordinate: c, initialYaw: touchYaw)
        }
        return Viewpoint.with(id: settings.fixedViewpointID)
    }

    /// Open the map to pick a place for the finder's panorama: the sheet goes down so the crosshair is free.
    func startPickingViewpoint() {
        closeFinderSheets()
        isPickingViewpoint = true
        bookDetent = .bar
        screen = .map
    }

    /// Back to the finder without picking a place.
    func cancelPickingViewpoint() {
        isPickingViewpoint = false
        screen = .finder
    }

    /// The panorama from `coordinate`, in the finder (without the camera: it doesn't show that place).
    func pickViewpoint(_ coordinate: GeoCoordinate) {
        setCamera(false)
        pickedViewpoint = coordinate
        isPickingViewpoint = false
        clearSearchTarget()
        horizonStore.clear()  // not the previous place's view under this one's name
        screen = .finder
        Task { await recompute(force: true) }
    }

    var isUsingDemoViewpoint: Bool { fixedViewpoint != nil }

    /// Top chip: the fixed viewpoint, else the summit you're on, else the coordinates.
    var viewpointName: String {
        if let v = fixedViewpoint, pickedViewpoint == nil { return v.name }
        if let summit = horizonStore.summit { return summit.displayName(language: settings.peakLanguage) }
        if let v = fixedViewpoint { return v.name }
        guard let c = horizonStore.observer else { return String(localized: "Locating…") }
        return String(format: "%.4f°, %.4f°", c.latitude, c.longitude)
    }

    /// The viewpoint is a summit (fixed viewpoint or GPS on a peak): the chip shows a mountain.
    var isOnSummit: Bool { fixedViewpoint != nil || horizonStore.summit != nil }

    /// The summit you're standing on (GPS, not a fixed viewpoint), if it isn't recorded as climbed today and the
    /// prompt wasn't closed today: the viewer offers to mark it as climbed.
    var summitToRecord: PeakInfo? {
        guard fixedViewpoint == nil, let summit = horizonStore.summit else { return nil }
        let today = DayDate(Date())
        if settings.dismissedSummitPrompt == "\(summit.id)|\(today)" { return nil }
        let recorded = peakBook.entries(forPeak: summit.id).contains {
            $0.entry.status == .summited && $0.entry.date == today
        }
        return recorded ? nil : summit
    }

    func dismissSummitPrompt() {
        guard let summit = horizonStore.summit else { return }
        settings.dismissedSummitPrompt = "\(summit.id)|\(DayDate(Date()))"
    }

    /// Accuracy (metres) of the GPS position in use; nil for fixed viewpoints.
    var positionAccuracy: Double? {
        fixedViewpoint == nil ? location.location?.horizontalAccuracy : nil
    }

    /// GPS position is still rough (typical right after launch); the view updates once it improves.
    var isPositionRough: Bool { (positionAccuracy ?? 0) > 50 }

    /// Second line of the location chip.
    var viewpointDetail: String? {
        let height = horizonStore.observerGround.map { settings.elevation($0) }
        if let v = fixedViewpoint {
            let parts: [String?] = [v.region, height]
            return parts.compactMap { $0 }.joined(separator: " · ")
        }
        guard let accuracy = positionAccuracy else { return height }
        let precision = "±" + settings.elevation(accuracy)
        let parts: [String?] = [height, precision]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    /// Get a fresh GPS fix and recompute from it, even if the position barely changed.
    func updatePositionNow() {
        location.refresh()
        Task { await recompute(force: true) }
    }

    func choose(_ viewpoint: Viewpoint?) {
        let wasPicked = pickedViewpoint != nil
        pickedViewpoint = nil
        if let viewpoint {
            setCamera(false)  // the camera doesn't show that place
            settings.fixedViewpointID = viewpoint.id
            touchYaw = viewpoint.initialYaw
            touchPitch = 3
        } else {
            settings.fixedViewpointID = ""
            location.requestAndStart()
        }
        if wasPicked {
            horizonStore.clear()
            Task { await recompute(force: true) }
        }
    }

    func start() async {
        // UI tests (PeakerUITests) start in the peak book, with the finder's Light sheet, or picking a place on the
        // map (whose buttons need offline data, which the simulator doesn't have).
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UITestOpenPeakBook") { bookDetent = .full }
        if arguments.contains("-UITestFinderLight") {
            screen = .finder
            showFinderLight = true
        }
        #if DEBUG
        if arguments.contains("-UITestCamera") {
            screen = .finder
            showsCamera = true
            camera.pretendToRun()
        }
        #endif
        if arguments.contains("-UITestPickPlace") { startPickingViewpoint() }
        if arguments.contains("-UITestPickedPlace") { pickViewpoint(GeoCoordinate(latitude: 45.9835, longitude: 7.7847)) }
        location.onUpdate = { [weak self] _ in
            Task { await self?.recompute() }
        }
        location.requestAndStart()
        // Configure the camera ahead of time so switching it on is quick; once the real lens angle is
        // known, start with exactly the camera's framing (and keep zoom/camera in sync).
        camera.onConfigured = { [weak self] in
            guard let self else { return }
            if !self.hasZoomed { self.fieldOfView = self.camera.fieldOfView }
            self.setFieldOfView(self.fieldOfView)
        }
        camera.prepare()
        setFieldOfView(fieldOfView)
        setFollowing(true)  // the peak finder starts with automatic direction when the device has the sensors
        setActive(screen == .finder)  // sensors run only in the peak finder (the app starts on the map)
        // Catalog and first view at the same time (the catalog only needs the network).
        async let catalog: Void = packs.refreshCatalog()
        async let book: Void = peakBook.setDatabases(packs.snapshot().peakDatabases, version: packs.version)
        await recompute(force: true)
        await catalog
        await book
        imports.checkAutomatically(app: self)
        updatePacksAutomatically()
    }

    /// A track opened in Peaker from another app or Files (GPX, KML, TCX, FIT; H-11): read like the history import
    /// and shown for review, even if an earlier import read it (the review says when it's already in the peak book).
    func openTrackFile(_ url: URL) {
        let importer = HistoryImporter(isOpenedFile: true)
        importer.skipsSeen = false
        // Copies handed over by other apps land in an "Inbox" folder: not needed once read.
        importer.onScanFinished = { _ in
            if url.pathComponents.contains(where: { $0.hasSuffix("Inbox") }) {
                try? FileManager.default.removeItem(at: url)
            }
        }
        Task {
            // Opened at launch: the peak book's entries first, so the review knows what's in it already.
            if !peakBook.isLoaded {
                await peakBook.setDatabases(packs.snapshot().peakDatabases, version: packs.version)
            }
            importer.scanFiles([url], app: self)
            // Shown while it reads (not its empty start page).
            imports.pending?.cancel()
            imports.pending = importer
        }
    }

    /// Look for newer data of the downloaded countries (at most every few hours) and, with the setting on and on
    /// Wi-Fi, update them in the background (O-7). Otherwise Offline data offers the updates.
    func updatePacksAutomatically() {
        Task {
            await packs.refreshCatalogIfStale()
            guard settings.autoUpdatePacks, network.isUnmetered else { return }
            packs.installUpdates()
        }
    }

    /// Load or remove copies of the entries' library photos, as the setting says. Downloads only over Wi-Fi, unless
    /// mobile data is allowed for downloads.
    func updateOfflinePhotos() {
        offlinePhotos.update(book: peakBook, keepsCopies: settings.loadsLibraryPhotos,
                             canLoad: network.isUnmetered || (network.isConnected && settings.allowsMobileDataDownloads))
    }

    /// Turn automatic direction (gyro + compass) on or off. Turning it off keeps the current view.
    func setFollowing(_ on: Bool) {
        guard on != isFollowingDevice else { return }
        if on {
            guard motion.isAvailable else { return }
            motion.start()
            isFollowingDevice = true
        } else {
            if let pose = currentDevicePose(size: Self.headingProbeSize) {
                touchYaw = pose.azimuth
                touchPitch = max(-45, min(45, pose.pitch))
            }
            setCamera(false)
            isFollowingDevice = false
            motion.stop()
        }
    }

    /// Show or hide the live camera. The camera needs automatic direction, so it turns that on.
    func setCamera(_ on: Bool) {
        guard on != showsCamera else { return }
        if on {
            guard !isUsingDemoViewpoint else { return }  // the camera shows where you are, not that place
            setFollowing(true)
            guard isFollowingDevice else { return }
            showsCamera = true
            settings.eyeHeight = AppSettings.standingEyeHeight  // the camera sees from where you stand
            setFieldOfView(fieldOfView)  // clamp to the lens and apply the matching camera zoom
            camera.start()
        } else {
            camera.stop()
            showsCamera = false
        }
    }

    /// Range of fields of view the camera can show: from its widest lens to its closest zoom.
    var cameraFieldOfViewRange: ClosedRange<Double> {
        let zoom = camera.zoom
        return zoom.fieldOfView(factor: zoom.maximum)...zoom.fieldOfView(factor: zoom.minimum)
    }

    /// The camera's zoom, 1 = its main lens.
    var cameraZoomFactor: Double { camera.zoom.factor(fieldOfView: fieldOfView) }

    /// A zoom button (0.5×, 1×, 2×, 4×, 8×).
    func setCameraZoom(_ factor: Double) {
        hasZoomed = true
        setFieldOfView(camera.zoom.fieldOfView(factor: factor))
    }

    /// Set the zoom (field of view across the screen's long side, degrees) for whichever view is showing.
    func setFieldOfView(_ value: Double) {
        if showsCamera && camera.isConfigured {  // before that, the lenses aren't known: keep the wish
            let range = cameraFieldOfViewRange
            fieldOfView = min(max(value, range.lowerBound), range.upperBound)
            camera.setZoom(cameraZoomFactor)
        } else {
            fieldOfView = min(max(value, 5), 120)
        }
        // About one pixel: the long side has ~2,000–2,900 of them.
        motion.tolerance = fieldOfView / 2000 * .pi / 180
    }

    /// App became active / inactive: pause or resume camera and motion sensors without changing the modes.
    func setActive(_ active: Bool) {
        if active {
            if isFollowingDevice { motion.start() }
            if showsCamera { camera.start() }
            finderScene.refreshLightDay()
            horizonStore.refreshSun()
            // Entries may have been edited in the Files app meanwhile.
            if peakBook.isLoaded { Task { await peakBook.reload() } }
        } else {
            camera.stop()
            motion.stop()
        }
    }

    func resetAlignment() {
        headingOffset = 0
        pitchOffset = 0
        isAlignedByHand = false
        skylineAligner.reset()
    }

    // MARK: - Camera pose

    /// Any screen size works for the direction alone (it doesn't depend on the screen's size).
    private static let headingProbeSize = CGSize(width: 400, height: 800)

    /// Compass heading of the view centre (degrees), for the compass ribbon.
    var heading: Double { cameraPose(size: Self.headingProbeSize).azimuth }

    func cameraPose(size: CGSize) -> CameraPose {
        if isFollowingDevice, let pose = currentDevicePose(size: size) {
            return pose
        }
        let focal = CameraPose.focalLength(fieldOfView: fieldOfView, pixelsAcross: max(size.width, size.height))
        return CameraPose(yaw: touchYaw, pitch: touchPitch, focalLength: focal,
                          centerX: size.width / 2, centerY: size.height / 2)
    }

    private func currentDevicePose(size: CGSize) -> CameraPose? {
        guard let q = motion.attitude else { return nil }
        // Same projection for both views. The aspect-filled camera preview puts the sensor's long side (the lens
        // angle, narrowed by the zoom factor set in setFieldOfView) along the screen's long side.
        // On screens less long than the camera's 16:9 (iPad) the preview fills the short side and is cut at the ends.
        // An iPad window may be upright while the image lies on its side, so the image's direction counts.
        var across = max(size.width, size.height)
        if showsCamera {
            let liesFlat = cameraRotationAngle.truncatingRemainder(dividingBy: 180) == 0
            let (along, other) = liesFlat ? (size.width, size.height) : (size.height, size.width)
            across = max(along, other * 16 / 9)
        }
        let focal = CameraPose.focalLength(fieldOfView: fieldOfView, pixelsAcross: across)
        return CameraPose(deviceAttitude: q, screenUp: screenUp, focalLength: focal, centerX: size.width / 2, centerY: size.height / 2)
            .rotatedYaw(by: headingOffset)
            .pitched(by: pitchOffset)
    }

    // MARK: - Horizon

    /// Where the finder looks from: the picked or fixed viewpoint, else the GPS position; nil until the first fix.
    /// Not "where you are": that is `ownPosition`.
    var currentViewpoint: GeoCoordinate? {
        if let v = fixedViewpoint { return v.coordinate }
        return location.location.map(Self.coordinate)
    }

    /// Where you really are (GPS), whatever place the finder looks from; nil until the first fix.
    var ownPosition: GeoCoordinate? {
        guard let precise = location.location else { return location.roughLocation.map(Self.coordinate) }
        // A later rough fix counts once it shows that you have moved on.
        if let rough = location.roughLocation, rough.timestamp > precise.timestamp,
           rough.distance(from: precise) > rough.horizontalAccuracy { return Self.coordinate(rough) }
        return Self.coordinate(precise)
    }

    /// "Here" for distances and directions: in the finder the place it looks from, on the map your position.
    var herePosition: GeoCoordinate? { screen == .finder ? currentViewpoint : ownPosition }

    nonisolated private static func coordinate(_ location: CLLocation) -> GeoCoordinate {
        GeoCoordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }

    /// The finder shows the sun (path and disc) for the 3D terrain's light, its chosen day and time; over the
    /// outlines and the camera for now.
    func updateSunDate() {
        let terrain = settings.finderStyle == .terrain && !showsCamera
        horizonStore.showSun(at: terrain ? finderScene.lightDate : nil)
    }

    /// The viewpoint's time zone for the sun's times and the 3D terrain's light: the phone's for the GPS position,
    /// the place's for a fixed or picked one (Apple's geocoder; offline, whole hours from the longitude).
    func updateTimeZone() {
        guard let place = fixedViewpoint else { return applyTimeZone(.current) }
        if let zone = place.timeZone { return applyTimeZone(zone) }
        let c = place.coordinate
        Task {
            let zone = await countryLocator.timeZone(at: c) ?? Sun.approximateTimeZone(longitude: c.longitude)
            guard fixedViewpoint?.coordinate == c else { return }  // another place meanwhile
            applyTimeZone(zone)
        }
    }

    private func applyTimeZone(_ zone: TimeZone) {
        horizonStore.setTimeZone(zone)
        finderScene.setTimeZone(zone)
    }

    /// Build the finder's 3D terrain for the current result when the "3D terrain" style is chosen and the finder
    /// shows the drawn view (not the camera); drop it for the outline style.
    func updateFinderScene() {
        guard settings.finderStyle == .terrain else {
            finderScene.clear()
            return
        }
        finderScene.setLines(contours: settings.mapContours, rivers: settings.mapRivers)
        finderScene.setTracks(settings.mapTracks ? mapTracks.lines : nil, version: mapTracks.version,
                              eyeHeight: horizonStore.horizon?.observerHeight)
        guard screen == .finder, !showsCamera, let viewpoint = horizonStore.observer,
              let horizon = horizonStore.horizon else { return }
        finderScene.update(viewpoint: viewpoint, maxDistance: horizon.settings.maxDistance, style: settings.mapStyle,
                           packs: packs.snapshot(), packVersion: packs.version)
    }

    /// Recompute when the viewpoint moved noticeably or any input changed (see `HorizonStore.update`).
    /// Nothing to compute before the first GPS fix (unless a fixed viewpoint is chosen).
    func recompute(force: Bool = false) async {
        await waitForMapStart()
        updateTimeZone()
        guard let viewpoint = currentViewpoint else { return horizonStore.clear() }
        let request = HorizonStore.Request(viewpoint: viewpoint, accuracy: positionAccuracy,
                                           maxDistance: settings.maxDistanceKm * 1000, eyeHeight: settings.eyeHeight,
                                           packVersion: packs.version, shading: settings.finderShading)
        await horizonStore.update(request, packs: packs.snapshot(), force: force)
    }
}

/// The peak the map last started at (your most recent climb): the next start shows it at once.
private struct StartPeak: Codable {
    var id: String
    var name: String
    var coordinate: GeoCoordinate
    var elevation: Double?

    init(_ peak: PeakInfo) {
        id = peak.id
        name = peak.name
        coordinate = peak.coordinate
        elevation = peak.elevation
    }

    var info: PeakInfo { PeakInfo(id: id, name: name, coordinate: coordinate, elevation: elevation, importance: 1) }

    private static let key = "startPeak"

    static var saved: StartPeak? {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(StartPeak.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: key) }
    }
}
