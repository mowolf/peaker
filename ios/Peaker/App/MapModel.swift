import CoreGraphics
import Foundation
import Metal
import Observation
import os
import PeakerKit
import RealityKit

/// The 3D map's state: camera, the terrain layers and their RealityKit models, and what to highlight.
///
/// Two layers in one scene frame, the detailed one on top, cutting a hole into the other:
/// - detail: 120 km at full resolution (30 m in the middle where downloaded), closer than 220 km;
/// - regional: 160–2,000 km (growing with the zoom; the 90 m tiles up to 320 km, smaller versions beyond), with
///   countries without data in black.
/// Zoomed out further the map becomes the globe. Layers are rebuilt around the view in the background when it
/// moves or zooms far enough, already while a gesture is under way, with the tiles ahead of the motion decoded
/// in advance; nothing is swapped until the new layer is ready. Where the view has left a layer, a quick
/// version is shown first, then the full one (see `MapTerrain.Quality`).
@MainActor
@Observable
final class MapModel {
    var camera = MapCamera(target: .zero, distance: 16, heading: 0, pitch: 55)
    private(set) var frame: MapFrame?
    /// Built layers and their models, by level.
    private(set) var terrains: [MapTerrain.Level: MapTerrain] = [:]
    private(set) var entities: [MapTerrain.Level: ModelEntity] = [:]
    private(set) var isBuilding = false

    var detail: MapTerrain? { terrains[.detail] }
    var regional: MapTerrain? { terrains[.regional] }
    /// Peak that always has its label (search result, tapped, "Show on map").
    var pinnedPeakID: String?

    /// Flat map (terrain layers) or, zoomed out beyond the flat map's range, the globe.
    enum Mode { case flat, globe }
    private(set) var mode = Mode.flat
    var globe = GlobeCamera(center: GeoCoordinate(latitude: 46, longitude: 8), altitude: 6000)
    private(set) var globeEntity: ModelEntity?
    private var startupGlobe: ModelEntity?
    /// The app just started and the map has nothing good to show yet: a cover (`MapStartCover`) lies on it, so its first
    /// coarse steps don't show. Ends once the terrain (or the globe) in view is sharp, or `coarseStartLimit` after the
    /// first coarse terrain is ready.
    private(set) var isStarting = true
    /// "Map start": from launch until the cover goes.
    @ObservationIgnored private let startInterval = Signposts.begin("Map start")
    @ObservationIgnored private var startLimitTask: Task<Void, Never>?
    private static let coarseStartLimit: Duration = .seconds(2.5)
    @ObservationIgnored private var startupGlobeTask: Task<Void, Never>?
    /// The sharper piece of the globe around the view (zoomed in) and its model.
    private(set) var globePatchKey: GlobePatch.Key?
    private(set) var globePatchEntity: ModelEntity?

    /// Above this altitude (km) the world image alone is sharp enough.
    static let globePatchAltitude: Float = 7000

    /// The globe's models to show.
    var globeEntities: [ModelEntity] {
        var out = (globeEntity ?? startupGlobe).map { [$0] } ?? []
        let displayedKey = globeKey ?? globeRequest
        if globe.altitude < Self.globePatchAltitude, let globePatchEntity, let key = globePatchKey,
           key.style == displayedKey?.style, key.packVersion == displayedKey?.packVersion {
            out.append(globePatchEntity)
        }
        return out
    }

    /// Zooming out past the flat map's farthest distance shows the globe; zooming in below this leaves it.
    static let globeExitAltitude: Float = 700

    init(tileLoader: TileLoader) {
        loader = tileLoader
    }

    /// Each level is shown (and kept up to date) closer than this camera distance (km).
    static func showDistance(_ level: MapTerrain.Level) -> Float {
        switch level {
        case .near: 0  // the peak finder's alone
        case .detail: 220
        case .regional: .infinity
        }
    }
    /// Re-centre the frame when the view gets this far (km) from its centre.
    private static let frameRadius: Float = 1200

    func shows(_ level: MapTerrain.Level) -> Bool {
        camera.distance < Self.showDistance(level) && entities[level] != nil
    }

    /// Shown layers, finest first: to label, to test visibility against, and to draw.
    var layers: [MapTerrain] { MapTerrain.Level.allCases.filter(shows).compactMap { terrains[$0] } }

    /// Models of the shown layers.
    var sceneEntities: [ModelEntity] { MapTerrain.Level.allCases.filter(shows).compactMap { entities[$0] } }

    /// Decoded elevation tiles, shared with the peak finder (`AppModel.init`).
    @ObservationIgnored private let loader: TileLoader
    /// Smaller tiles for large regional squares and the globe's world image (shared with the peak finder's terrain).
    @ObservationIgnored let overviewTiles = OverviewTiles()
    /// Forest, rock, glaciers, … for the texture (shared with the peak finder's terrain).
    @ObservationIgnored let landCover = LandCoverLoader()
    @ObservationIgnored private var outlines: CountryOutlines?
    @ObservationIgnored private var relief: WorldRelief?
    @ObservationIgnored private var reliefLoaded = false
    @ObservationIgnored private var outlinesTask: Task<CountryOutlines?, Never>?
    @ObservationIgnored private var reliefTask: Task<WorldRelief?, Never>?
    @ObservationIgnored private var globePatchTask: Task<Void, Never>?
    @ObservationIgnored private var globePatchRequest: GlobePatch.Key?
    /// The request being built per level and its build.
    @ObservationIgnored private var requested: [MapTerrain.Level: MapTerrain.Request] = [:]
    @ObservationIgnored private var tasks: [MapTerrain.Level: Task<Void, Never>] = [:]
    /// The latest request per level that arrived while a build for a nearby area ran: started when that one is
    /// done, instead of cancelling it (panning steadily would otherwise cancel every build before it finished,
    /// and nothing new would show until the finger stops).
    @ObservationIgnored private var queued: [MapTerrain.Level: MapTerrain.Request] = [:]
    /// Per layer: the finer layer its current hole was cut for (nil: no hole).
    private struct HoleKey: Equatable {
        var layer: UUID
        var finer: UUID?
    }
    @ObservationIgnored private var holeFor: [MapTerrain.Level: HoleKey] = [:]
    @ObservationIgnored private var holeRequested: [MapTerrain.Level: HoleKey] = [:]
    @ObservationIgnored private var holeTasks: [MapTerrain.Level: Task<Void, Never>] = [:]
    @ObservationIgnored private var packs: PackSnapshot?
    private struct GlobeKey: Equatable {
        var style: MapStyleChoice
        var packVersion: Int
    }
    private var globeKey: GlobeKey?
    private var globeRequest: GlobeKey?
    @ObservationIgnored private var globeTask: Task<Void, Never>?

    // MARK: - Showing places

    /// Show the area around `coordinate` (opening the map, "Show on map", a search result).
    func focus(on coordinate: GeoCoordinate, distance: Float? = nil, settings: AppSettings, packs: PackSnapshot,
               packVersion: Int) {
        mode = .flat  // a place to look at closely: always on the flat map
        let exaggeration = Float(settings.mapExaggeration)
        if frame == nil || frame?.exaggeration != exaggeration
            || length(frame!.point(coordinate, height: 0)) > Self.frameRadius {
            resetFrame(center: coordinate, exaggeration: exaggeration)
        }
        guard let frame else { return }
        var target = frame.point(coordinate, height: 0)
        target.y = groundHeight(x: target.x, z: target.z) ?? camera.target.y
        camera.target = target
        if let distance { camera.distance = distance }
        camera = camera.clamped()
        update(settings: settings, packs: packs, packVersion: packVersion)
    }

    /// After a gesture or a change of settings or packs: rebuild the layers that no longer fit the view.
    /// `moving`: called during a gesture (throttled, see `updateWhileMoving`): layers are built ahead while the
    /// finger is still down, but the frame is not re-centred under it (that moves the camera).
    func update(settings: AppSettings, packs: PackSnapshot, packVersion: Int, moving: Bool = false) {
        self.packs = packs
        guard var frame else { return }
        let exaggeration = Float(settings.mapExaggeration)
        let here = frame.coordinate(x: camera.target.x, z: camera.target.z)
        if !moving,
           frame.exaggeration != exaggeration || length(SIMD3(camera.target.x, 0, camera.target.z)) > Self.frameRadius {
            // New frame around the view: the target is its centre; its height follows when a layer is ready.
            resetFrame(center: here, exaggeration: exaggeration)
            frame = self.frame!
            camera.target = SIMD3(0, 0, 0)
        }
        func stale(_ layer: MapTerrain?) -> Bool {
            guard let layer else { return true }
            return layer.style != settings.mapStyle || layer.packVersion != packVersion || layer.frame != frame
        }
        // Regional: rebuilt when the view leaves its middle or the zoom changed a lot.
        let regional = Self.regionalSize(distance: camera.distance)
        if stale(terrains[.regional]) || terrains[.regional]!.offCentre(camera.target) > Self.rebuildOffCentre[.regional]!
            || !(0.6...1.6).contains(terrains[.regional]!.size / regional)
            // Only a coarse step of it arrived (the build failed: iOS lets nobody draw in the background).
            || (terrains[.regional]!.quality != .full && tasks[.regional] == nil) {
            build(.init(level: .regional, frame: frame, center: here, size: regional, style: settings.mapStyle,
                        packVersion: packVersion))
        }
        if camera.distance < Self.showDistance(.detail),
           stale(detail) || detail!.offCentre(camera.target) > Self.rebuildOffCentre[.detail]! {
            build(.init(level: .detail, frame: frame, center: here, size: MapTerrain.detailSize, style: settings.mapStyle,
                        packVersion: packVersion))
        }
        updateHoles()
        if moving {
            prefetchAhead(frame: frame, style: settings.mapStyle, packVersion: packVersion)
        } else {
            motion = nil
        }
    }

    /// While a gesture moves the view: `update` at most every `movingInterval`, so new terrain is on its way
    /// before the finger lifts instead of after.
    func updateWhileMoving(settings: AppSettings, packs: @autoclosure () -> PackSnapshot, packVersion: Int) {
        guard mode == .flat else { return }
        let now = Date.now
        guard now.timeIntervalSince(lastMovingUpdate) >= Self.movingInterval else { return }
        lastMovingUpdate = now
        update(settings: settings, packs: packs(), packVersion: packVersion, moving: true)
    }

    private static let movingInterval: TimeInterval = 0.1
    @ObservationIgnored private var lastMovingUpdate = Date.distantPast

    /// Side (metres) of the regional layer: 4× the camera distance (zoomed out the view looks down steeply, so
    /// that covers the screen), at least 160 km: well beyond the detailed layer, so panning at close range finds
    /// terrain under it while that is rebuilt.
    static func regionalSize(distance: Float) -> Double { Double(min(2000, max(160, distance * 4))) * 1000 }

    /// A layer is rebuilt around the view when the view is this far off its centre (fraction of its side).
    private static let rebuildOffCentre: [MapTerrain.Level: Float] = [.detail: 0.3, .regional: 0.22]

    // MARK: - Prefetching

    /// Where the view was at the last update while moving, and how fast it moves (scene km per second).
    @ObservationIgnored private var motion: (target: SIMD3<Float>, time: Date, velocity: SIMD3<Float>)?
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?
    /// The last area prefetched per level.
    @ObservationIgnored private var prefetched: [MapTerrain.Level: MapTerrain.Request] = [:]
    /// How far ahead (seconds of the current motion) tiles are loaded.
    private static let prefetchLead: Float = 1.5

    /// Decode the tiles where the view is heading into the loaders' caches, so the build there only has to draw.
    private func prefetchAhead(frame: MapFrame, style: MapStyleChoice, packVersion: Int) {
        let now = Date.now
        let target = SIMD3(camera.target.x, 0, camera.target.z)
        guard let last = motion else {
            motion = (target, now, .zero)
            return
        }
        let dt = Float(now.timeIntervalSince(last.time))
        guard dt > 0.02 else { return }
        // Smoothed: one jerky update shouldn't send the prefetch somewhere else.
        let velocity = last.velocity * 0.4 + (target - last.target) / dt * 0.6
        motion = (target, now, velocity)
        guard prefetchTask == nil, let packs else { return }
        let regional = Self.regionalSize(distance: camera.distance)
        // At most half a regional layer ahead: further, the prediction is a guess and the tiles may not fit.
        var ahead = velocity * Self.prefetchLead
        let maxAhead = Float(regional / 1000) * 0.5
        if length(ahead) > maxAhead { ahead *= maxAhead / length(ahead) }
        guard length(ahead) > Float(MapTerrain.detailSize / 1000) * 0.1 else { return }
        let point = target + ahead
        let center = frame.coordinate(x: point.x, z: point.z)
        var requests = [MapTerrain.Request(level: .regional, frame: frame, center: center, size: regional,
                                           style: style, packVersion: packVersion)]
        if camera.distance < Self.showDistance(.detail) {
            requests.insert(.init(level: .detail, frame: frame, center: center, size: MapTerrain.detailSize,
                                  style: style, packVersion: packVersion), at: 0)
        }
        // Skip areas already prefetched (or covered by a layer or a build) close to there.
        requests.removeAll { request in
            [prefetched[request.level], requested[request.level]].contains { done in
                guard let done, done.frame == request.frame, done.packVersion == request.packVersion else { return false }
                let offset = frame.point(request.center, height: 0) - frame.point(done.center, height: 0)
                return max(abs(offset.x), abs(offset.z)) < Float(done.size / 1000) * 0.15
            }
        }
        guard !requests.isEmpty else { return }
        for request in requests { prefetched[request.level] = request }
        let loader = loader, overviewTiles = overviewTiles, landCover = landCover
        prefetchTask = Task(priority: .utility) {
            for request in requests where !Task.isCancelled {
                await MapTerrain.prefetch(request, packs: packs, loader: loader, overview: overviewTiles,
                                          landCover: landCover)
            }
            if !Task.isCancelled { self.prefetchTask = nil }  // cancelled: already replaced
        }
    }

    private func resetFrame(center: GeoCoordinate, exaggeration: Float) {
        dropLayers()
        frame = MapFrame(center: center, exaggeration: exaggeration)
    }

    /// Stop all builds and drop the flat map's layers.
    private func dropLayers() {
        for task in tasks.values { task.cancel() }
        tasks = [:]
        requested = [:]
        queued = [:]
        prefetchTask?.cancel()
        prefetchTask = nil
        prefetched = [:]
        motion = nil
        isBuilding = false
        terrains = [:]
        entities = [:]
        holeFor = [:]
        for task in holeTasks.values { task.cancel() }
        holeTasks = [:]
        holeRequested = [:]
    }

    /// Drop the layers and the globe, to free memory while the map isn't on screen. The view stays where it is; the
    /// map builds them again when it opens. The small startup globe stays: it is made only once. Meshes and textures
    /// go at once, even if something still holds the entities.
    func release() {
        let old = Array(entities.values) + [globeEntity, globePatchEntity].compactMap { $0 }
        dropLayers()
        globeTask?.cancel()
        globeTask = nil
        globeRequest = nil
        globeKey = nil
        globeEntity = nil
        globePatchTask?.cancel()
        globePatchTask = nil
        globePatchRequest = nil
        globePatchKey = nil
        globePatchEntity = nil
        for entity in old { entity.model = nil }
    }

    /// Ground height under a scene position from the finest layer that covers it.
    func groundHeight(x: Float, z: Float) -> Float? {
        for layer in MapTerrain.Level.allCases.compactMap({ terrains[$0] }) {
            if let h = layer.groundHeight(x: x, z: z) { return h }
        }
        return nil
    }

    /// After panning or zooming: the camera's target back onto the ground, without moving the picture.
    func settleOnGround() {
        guard mode == .flat, !isCinematic else { return }
        let settled = camera.settled { groundHeight(x: $0, z: $1) }
        if settled != camera { camera = settled }
    }

    // MARK: - Cinematic view

    /// The camera slowly circles a summit (start screen). Any touch stops it.
    private(set) var isCinematic = false
    @ObservationIgnored private var cinematicTask: Task<Void, Never>?

    /// Circle the summit of `peak` from close by, once around every two minutes.
    func startCinematic(around peak: PeakInfo, settings: AppSettings, packs: PackSnapshot, packVersion: Int) {
        pinnedPeakID = peak.id
        camera.pitch = 30
        camera.heading = 200
        focus(on: peak.coordinate, distance: 7, settings: settings, packs: packs, packVersion: packVersion)
        // Look at the summit itself, not the ground below the coordinate.
        if let frame, let elevation = peak.elevation {
            camera.target.y = frame.point(peak.coordinate, height: elevation).y
        }
        isCinematic = true
        cinematicTask?.cancel()
        cinematicTask = Task {
            var last = Date()
            while !Task.isCancelled, self.isCinematic {
                try? await Task.sleep(for: .milliseconds(33))
                let now = Date()
                var camera = self.camera
                camera.heading += Float(now.timeIntervalSince(last)) * 3  // degrees per second
                last = now
                if self.pausesCinematic || self.isStarting { continue }
                self.camera = camera.clamped()
            }
        }
    }

    /// The start animation stands still (it saves power) until this is off again.
    @ObservationIgnored var pausesCinematic = false

    func stopCinematic() {
        userMoves += 1
        endCinematic()
    }

    /// Counts what the user does with the view (every gesture, search result or "Show on map" stops the animation):
    /// a view that is still on its way, such as your position, doesn't take over after that.
    @ObservationIgnored private(set) var userMoves = 0

    private func endCinematic() {
        guard isCinematic else { return }
        isCinematic = false
        cinematicTask?.cancel()
        cinematicTask = nil
    }

    /// Show the globe above a place (no position yet, or no data to show close up).
    func showGlobe(center: GeoCoordinate, altitude: Float, settings: AppSettings, packs: PackSnapshot,
                   packVersion: Int) {
        endCinematic()
        globe = GlobeCamera(center: center, altitude: altitude).clamped()
        mode = .globe
        buildGlobe(style: settings.mapStyle, packs: packs, packVersion: packVersion)
    }

    /// The country a coordinate lies in (ISO code), from the shipped outlines; works offline.
    func countryCode(at coordinate: GeoCoordinate) async -> String? {
        let outlines = await loadOutlines()
        return await Self.resolveCountry(at: coordinate, in: outlines)
    }

    @concurrent
    private static func resolveCountry(at coordinate: GeoCoordinate, in outlines: CountryOutlines?) async -> String? {
        guard !Task.isCancelled else { return nil }
        return outlines?.country(at: coordinate)
    }

    func peakSearchPlace(for peak: PeakInfo, locale: Locale) async -> String? {
        let outlines = await loadOutlines()
        guard !Task.isCancelled else { return nil }
        return await PeakSearchPlaces.label(for: peak, locale: locale, outlines: outlines)
    }

    // MARK: - Globe

    var renderedEntities: [ModelEntity] {
        mode == .globe ? globeEntities : sceneEntities
    }

    /// Read what every layer needs (outlines, world relief) at once, before it is known which place the map starts at.
    func preload() {
        Task { _ = await loadOutlines() }
        Task { _ = await loadRelief() }
        _ = MapLayerRenderer.shared  // compiles its kernels meanwhile
    }

    /// The start is over as soon as what the view shows is sharp, or nothing better is on its way (a build failed).
    private func endStartIfReady() {
        guard isStarting else { return }
        let ready = switch mode {
        case .globe: globeEntity != nil || globeTask == nil
        case .flat:
            tasks.isEmpty || (camera.distance < Self.showDistance(.detail) ? entities[.detail] != nil
                : entities[.regional] != nil && regional?.quality == .full)
        }
        if ready { return endStart() }
        guard startLimitTask == nil, !renderedEntities.isEmpty else { return }
        startLimitTask = Task {
            try? await Task.sleep(for: Self.coarseStartLimit)
            if !Task.isCancelled { self.endStart() }
        }
    }

    private func endStart() {
        guard isStarting else { return }
        startLimitTask?.cancel()
        isStarting = false
        startInterval.end()
    }

    /// A simple globe made from the bundled outlines alone: the globe's placeholder until the full one is built.
    /// Made after the start, so zooming out for the first time has something to show.
    func prepareStartupGlobe(style: MapStyleChoice) {
        guard startupGlobe == nil, startupGlobeTask == nil, globeEntity == nil else { return }
        startupGlobeTask = Task(priority: .utility) {
            defer { self.startupGlobeTask = nil }
            guard let outlines = await self.loadOutlines() else { return }
            let pixels = await WorldImage.startup(style: style, outlines: outlines)
            guard self.globeEntity == nil else { return }
            let width = WorldImage.startupWidth
            let entity = try? await Self.makeEntity(mesh: Globe.mesh(columns: 48, rows: 24), texture: pixels,
                                                    width: width, height: width / 2, indices: nil)
            guard self.globeEntity == nil else { return }
            self.startupGlobe = entity
        }
    }

    /// What the scene's camera does: the flat map's camera, or the globe's.
    var sceneCamera: SceneCamera {
        switch mode {
        case .flat:
            return SceneCamera(eye: camera.eye, target: camera.target, up: camera.up, fieldOfView: camera.fieldOfView,
                               near: 0.05, far: 8000)
        case .globe:
            return SceneCamera(eye: globe.eye, target: globe.target, up: globe.up,
                               fieldOfView: globe.fieldOfView, near: max(1, globe.altitude * 0.05),
                               far: globe.altitude + 2 * Globe.radius)
        }
    }

    /// Switch to the globe above the place the flat map shows.
    func enterGlobe(settings: AppSettings, packs: PackSnapshot, packVersion: Int) {
        guard mode == .flat else { return }
        let center = frame?.coordinate(x: camera.target.x, z: camera.target.z) ?? globe.center
        globe = GlobeCamera(center: center, altitude: MapCamera.distanceRange.upperBound + 50, heading: camera.heading)
            .clamped()
        mode = .globe
        buildGlobe(style: settings.mapStyle, packs: packs, packVersion: packVersion)
    }

    /// Back to the flat map at the globe's centre.
    func leaveGlobe(settings: AppSettings, packs: PackSnapshot, packVersion: Int) {
        guard mode == .globe else { return }
        mode = .flat
        camera.heading = globe.heading
        focus(on: globe.center, distance: MapCamera.distanceRange.upperBound * 0.9, settings: settings, packs: packs,
              packVersion: packVersion)
    }

    /// The globe's model: built once per style and set of downloads.
    func buildGlobe(style: MapStyleChoice, packs: PackSnapshot, packVersion: Int) {
        updateGlobePatch(style: style, packs: packs, packVersion: packVersion)
        let key = GlobeKey(style: style, packVersion: packVersion)
        guard globeRequest != key else { return }
        globeTask?.cancel()
        if globeKey == key, globeEntity != nil {
            globeRequest = nil
            globeTask = nil
            isBuilding = !tasks.isEmpty
            return
        }
        globeRequest = key
        isBuilding = true
        let overviewTiles = overviewTiles, landCover = landCover
        globeTask = Task {
            let outlines = await self.loadOutlines()
            let relief = await self.loadRelief()
            guard !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self.globeTask = nil
                    self.globeRequest = nil
                    self.isBuilding = !self.tasks.isEmpty
                    self.endStartIfReady()
                }
            }
            let image = await WorldImage.build(style: style, packs: packs, overview: overviewTiles, landCover: landCover,
                                               outlines: outlines, relief: relief)
            guard !Task.isCancelled, let image else { return }
            let entity = try? await Self.makeEntity(mesh: Globe.mesh(), texture: image, width: WorldImage.width,
                                                    height: WorldImage.width / 2, indices: nil)
            guard !Task.isCancelled, self.globeRequest == key, let entity else { return }
            self.globeEntity = entity
            self.globeKey = key
        }
    }

    /// Rebuild the sharp patch when the globe is zoomed in and the view left its middle or zoomed a lot.
    private func updateGlobePatch(style: MapStyleChoice, packs: PackSnapshot, packVersion: Int) {
        let altitude = globe.altitude
        guard altitude < Self.globePatchAltitude else {
            globePatchTask?.cancel()
            globePatchTask = nil
            globePatchRequest = nil
            return
        }
        let span = GlobePatch.span(altitude: altitude)
        func fits(_ key: GlobePatch.Key?) -> Bool {
            guard let key, key.style == style, key.packVersion == packVersion,
                  (0.65...1.5).contains(key.span / span) else { return false }
            let dLat = abs(key.center.latitude - globe.center.latitude)
            var dLon = abs(key.center.longitude - globe.center.longitude)
            if dLon > 180 { dLon = 360 - dLon }
            dLon *= cos(globe.center.latitude * .pi / 180)
            return max(dLat, dLon) < key.span * 0.2
        }
        if fits(globePatchRequest) { return }
        if fits(globePatchKey) {
            globePatchTask?.cancel()
            globePatchTask = nil
            globePatchRequest = nil
            return
        }
        let key = GlobePatch.Key(center: globe.center, span: span, style: style, packVersion: packVersion)
        globePatchRequest = key
        globePatchTask?.cancel()
        let overviewTiles = overviewTiles, landCover = landCover
        globePatchTask = Task {
            let outlines = await self.loadOutlines()
            let relief = await self.loadRelief()
            guard !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self.globePatchTask = nil
                    self.globePatchRequest = nil
                }
            }
            let patch = await GlobePatch.build(key, altitude: altitude, packs: packs, overview: overviewTiles,
                                               landCover: landCover, outlines: outlines, relief: relief)
            guard !Task.isCancelled, let patch, self.globePatchRequest == key else { return }
            let entity = try? await Self.makeEntity(mesh: patch.mesh, texture: patch.texture,
                                                    width: GlobePatch.textureSize, height: GlobePatch.textureSize,
                                                    indices: nil)
            guard !Task.isCancelled, self.globePatchRequest == key, let entity else { return }
            self.globePatchKey = patch.key
            self.globePatchEntity = entity
        }
    }

    // MARK: - Building

    /// Start building a layer, or queue it behind the build that runs for the level.
    ///
    /// A running build for a nearby area (same frame, style and packs; its square still covers much of the new
    /// view) is not cancelled: its result is shown and the newest request is built after it, so terrain keeps
    /// arriving while the view moves. A running build that has become useless (another frame or style, or an
    /// area the view has left) is cancelled. Only the latest request's result is shown: an abandoned or slow build
    /// can never block the map.
    private func build(_ request: MapTerrain.Request) {
        let level = request.level
        if let pending = requested[level], tasks[level] != nil {
            let compatible = pending.frame == request.frame && pending.style == request.style
                && pending.packVersion == request.packVersion
            let offset = pending.frame.point(request.center, height: 0) - pending.frame.point(pending.center, height: 0)
            let distance = max(abs(offset.x), abs(offset.z)) / Float(pending.size / 1000)
            let sameZoom = (0.6...1.6).contains(pending.size / request.size)
            if compatible, sameZoom, distance < 0.2 {
                queued[level] = nil  // the running build fits
                return
            }
            if compatible, distance < 0.45, (0.4...2.5).contains(pending.size / request.size) {
                queued[level] = request
                return
            }
        }
        if requested[level] == request, entities[level] != nil { return }
        start(request)
    }

    /// Whether a layer covers the middle of the area a request is for (else the request is shown in steps).
    private func covers(_ layer: MapTerrain?, _ request: MapTerrain.Request) -> Bool {
        guard let layer, layer.frame == request.frame, layer.style == request.style,
              layer.packVersion == request.packVersion else { return false }
        let offset = layer.frame.point(request.center, height: 0) - layer.frame.point(layer.center, height: 0)
        let half = Float(layer.size / 2000), needed = Float(request.size / 1000) * 0.3
        return max(abs(offset.x), abs(offset.z)) + needed <= half
    }

    private func start(_ request: MapTerrain.Request) {
        guard let packs else { return }
        let level = request.level
        queued[level] = nil
        requested[level] = request
        tasks[level]?.cancel()
        isBuilding = true
        // Progressive: with nothing (useful) to show for the area yet, a quick layer first, then the full one.
        // The detailed layer has the regional one under it, which is enough meanwhile.
        let first = entities[level] == nil
        let quick = level == .regional && !first && !covers(terrains[level], request)
        let loader = loader, overviewTiles = overviewTiles, landCover = landCover
        tasks[level] = Task {
            let outlines = await self.loadOutlines()
            let relief = await self.loadRelief()
            guard !Task.isCancelled else { return }
            // The very first paint: small overview tiles and a small mesh/texture.
            if level == .regional, first,
               let preview = await MapTerrain.sources(request, packs: packs, loader: loader, overview: overviewTiles,
                                                     landCover: landCover, preview: true) {
                await self.show(request, preview, .preview, packs: packs, outlines: outlines, relief: relief)
            }
            // The detailed layer fills the view: it gets all cores first, the full surroundings follow.
            if level == .regional, first, let detail = self.tasks[.detail] { await detail.value }
            // What doesn't need the tiles, while they are unpacked.
            async let ground = Self.ground(request, quality: .full, packs: packs, outlines: outlines)
            guard !Task.isCancelled,
                  let sources = await MapTerrain.sources(request, packs: packs, loader: loader,
                                                         overview: overviewTiles, landCover: landCover) else {
                self.finish(request, installed: false)
                return
            }
            if quick { await self.show(request, sources, .quick, packs: packs, outlines: outlines, relief: relief) }
            guard !Task.isCancelled else { return }
            let prepared = await ground
            let drawn = await Signposts.measure(level == .detail ? "Map draw: detail" : "Map draw: regional") {
                await Self.draw(request, sources: sources, ground: prepared, quality: .full, packs: packs,
                                outlines: outlines, relief: relief)
            }
            var terrain = drawn.terrain
            var entity: ModelEntity?
            if let built = terrain, !Task.isCancelled {
                entity = try? await Signposts.measure(level == .detail ? "Map upload: detail" : "Map upload: regional") {
                    try await Self.makeEntity(built, mesh: drawn.mesh, textures: drawn.textures, lines: self.lineFlags)
                }
                // The pixels are on the GPU now.
                terrain?.texture = []
                terrain?.lines = []
            }
            guard !Task.isCancelled, self.requested[level] == request else { return }  // superseded meanwhile
            if let terrain, let entity, terrain.frame == self.frame {
                self.install(terrain, entity: entity)
                Signposts.logMemory("Map layer built")
                self.setLines(contours: self.lineFlags.contours, rivers: self.lineFlags.rivers)
                self.finish(request, installed: true)
            } else {
                self.finish(request, installed: false)
            }
        }
    }

    /// See `MapLayerRenderer.ground`; nil when that failed or was cancelled (`draw` then tries it again), or without a GPU
    /// renderer.
    @concurrent
    private static func ground(_ request: MapTerrain.Request, quality: MapTerrain.Quality, packs: PackSnapshot,
                               outlines: CountryOutlines?) async -> MapLayerRenderer.Ground? {
        guard let outlines, let renderer = await MapLayerRenderer.shared.value else { return nil }
        return try? await renderer.ground(request, quality: quality, packs: packs, outlines: outlines)
    }

    /// What `draw` makes of a layer.
    private struct Drawn {
        var terrain: MapTerrain?
        var mesh: MeshResource?
        var textures: MapLayerRenderer.Textures?
    }

    /// A layer's terrain and its mesh, and meanwhile its textures, drawn on the GPU. Without textures its pixels were drawn
    /// on the CPU: the small `preview`, or because the GPU couldn't. No terrain: cancelled, or to be tried again.
    @concurrent
    private static func draw(_ request: MapTerrain.Request, sources: MapTerrain.Sources, ground: MapLayerRenderer.Ground?,
                             quality: MapTerrain.Quality, packs: PackSnapshot, outlines: CountryOutlines?,
                             relief: WorldRelief?) async -> Drawn {
        if quality != .preview, let outlines, let relief, let renderer = await MapLayerRenderer.shared.value {
            async let shape = shape(request, sources: sources, quality: quality, packs: packs, outlines: outlines,
                                    relief: relief)
            do {
                let ground = if let ground { ground } else {
                    try await renderer.ground(request, quality: quality, packs: packs, outlines: outlines)
                }
                let textures = try await renderer.draw(request, sources: sources, relief: relief, ground: ground)
                let (terrain, mesh) = await shape
                return Drawn(terrain: terrain, mesh: mesh, textures: textures)
            } catch is CancellationError {
                return Drawn()
            } catch MapLayerRenderer.Failure.inBackground {
                return Drawn()
            } catch {
                Signposts.log("Map layer not drawn on the GPU: \(error)")
            }
        }
        return Drawn(terrain: await MapTerrain.build(request, sources: sources, quality: quality, packs: packs,
                                                     outlines: outlines, relief: relief))
    }

    /// A layer's terrain without pixels, and its mesh.
    @concurrent
    private static func shape(_ request: MapTerrain.Request, sources: MapTerrain.Sources, quality: MapTerrain.Quality,
                              packs: PackSnapshot, outlines: CountryOutlines, relief: WorldRelief) async
        -> (MapTerrain?, MeshResource?) {
        guard let terrain = await MapTerrain.build(request, sources: sources, quality: quality, packs: packs,
                                                   outlines: outlines, relief: relief, pixels: false),
              !Task.isCancelled else { return (nil, nil) }
        return (terrain, try? await RealityResources.makeMesh(terrain.mesh, indices: terrain.mesh.indices))
    }

    /// One of the quick steps of a build: made and shown, unless the build was superseded meanwhile.
    private func show(_ request: MapTerrain.Request, _ sources: MapTerrain.Sources, _ quality: MapTerrain.Quality,
                      packs: PackSnapshot, outlines: CountryOutlines?, relief: WorldRelief?) async {
        let level = request.level
        guard !Task.isCancelled else { return }
        let drawn = await Self.draw(request, sources: sources, ground: nil, quality: quality, packs: packs,
                                    outlines: outlines, relief: relief)
        guard var step = drawn.terrain, !Task.isCancelled, requested[level] == request,
              let color = try? await Self.colorTexture(step, drawn.textures),
              let entity = try? await Self.makeEntity(mesh: step.mesh, made: drawn.mesh, texture: color, indices: nil),
              !Task.isCancelled, requested[level] == request, step.frame == frame else { return }
        step.texture = []
        step.lines = []
        install(step, entity: entity)
    }

    /// A build ended: start the request queued behind it. Not a cancelled one: who cancelled it may have started another
    /// for the same request already.
    private func finish(_ request: MapTerrain.Request, installed: Bool) {
        let level = request.level
        guard !Task.isCancelled, requested[level] == request else { return }
        // A failed upload must remain retryable and must not cut a hole in the other layer.
        if !installed { requested[level] = nil }
        tasks[level] = nil
        if let next = queued.removeValue(forKey: level) {
            build(next)
        }
        isBuilding = !tasks.isEmpty
        endStartIfReady()
    }

    private func install(_ terrain: MapTerrain, entity: ModelEntity?) {
        let hadGround = groundHeight(x: camera.target.x, z: camera.target.z) != nil
        terrains[terrain.level] = terrain
        entities[terrain.level] = entity
        // The uploaded mesh starts without a hole; avoid generating it a second time on first paint.
        holeFor[terrain.level] = HoleKey(layer: terrain.id, finer: nil)
        if !hadGround, let h = groundHeight(x: camera.target.x, z: camera.target.z) { camera.target.y = h }
        updateHoles()
        endStartIfReady()
    }

    /// Each shown layer leaves out the cells under the next finer shown layer.
    private func updateHoles() {
        let shown = MapTerrain.Level.allCases.filter(shows)
        for (index, level) in shown.enumerated() {
            guard let layer = terrains[level], let entity = entities[level] else { continue }
            let finer = index > 0 ? terrains[shown[index - 1]] : nil
            let key = HoleKey(layer: layer.id, finer: finer?.id)
            if holeRequested[level] == key { continue }
            holeTasks[level]?.cancel()
            holeTasks[level] = nil
            holeRequested[level] = nil
            if holeFor[level] == key { continue }
            holeRequested[level] = key
            let source = layer.mesh, width = layer.grid.width, height = layer.grid.height
            let rect = finer?.sceneRect
            holeTasks[level] = Task {
                let indices = await Self.holeIndices(source, width: width, height: height, excluding: rect)
                guard !Task.isCancelled else { return }
                let mesh = try? await RealityResources.makeMesh(source, indices: indices)
                guard !Task.isCancelled, self.holeRequested[level] == key,
                      self.entities[level] === entity else { return }
                if let mesh {
                    entity.model?.mesh = mesh
                    self.holeFor[level] = key
                }
                self.holeRequested[level] = nil
                self.holeTasks[level] = nil
            }
        }
    }

    @concurrent
    static func holeIndices(_ mesh: TerrainMesh, width: Int, height: Int,
                                    excluding rect: (minX: Float, minZ: Float, maxX: Float, maxZ: Float)?) async -> [UInt32] {
        guard let rect else { return mesh.indices }
        return mesh.indices(width: width, height: height, excluding: rect)
    }

    /// Called while zooming, to cut or close holes when a layer appears or disappears.
    func cameraDidChange() { updateHoles() }

    func loadOutlines() async -> CountryOutlines? {
        if let outlines { return outlines }
        if let outlinesTask { return await outlinesTask.value }
        let task = Task.detached(priority: .userInitiated) { () -> CountryOutlines? in
            guard let url = Bundle.main.url(forResource: "CountryOutlines", withExtension: "bin"),
                  let data = try? Data(contentsOf: url) else { return nil }
            return try? CountryOutlines(data: data)
        }
        outlinesTask = task
        let loaded = await task.value
        outlines = loaded
        outlinesTask = nil
        return loaded
    }

    /// The shipped world relief (~5 km heights of the whole Earth), decoded once (~70 MB in memory).
    func loadRelief() async -> WorldRelief? {
        if reliefLoaded { return relief }
        if let reliefTask { return await reliefTask.value }
        let task = Task.detached(priority: .userInitiated) { () -> WorldRelief? in
            guard let url = Bundle.main.url(forResource: "WorldRelief", withExtension: "bin"),
                  let data = try? Data(contentsOf: url) else { return nil }
            return try? WorldRelief(data: data)
        }
        reliefTask = task
        let loaded = await task.value
        reliefTask = nil
        if !reliefLoaded {
            relief = loaded
            reliefLoaded = true
        }
        return relief
    }

    // MARK: - RealityKit (the uploads themselves: `RealityResources`)

    /// The layer as a RealityKit model: the style texture already has light and shade, so it is unlit; contours,
    /// rivers and borders are drawn on top per screen pixel by `MapSurface.metal`, sharp at any zoom.
    /// - Parameters:
    ///   - mesh: made already; nil: from the terrain's.
    ///   - textures: drawn on the GPU; nil: from the terrain's pixels.
    private static func makeEntity(_ terrain: MapTerrain, mesh made: MeshResource?, textures: MapLayerRenderer.Textures?,
                                   lines flags: LineFlags) async throws -> ModelEntity {
        let size = terrain.textureSize
        let mesh = if let made { made } else {
            try await RealityResources.makeMesh(terrain.mesh, indices: terrain.mesh.indices)
        }
        let color = try await colorTexture(terrain, textures)
        // Packed values, read texel by texel: the bytes must arrive unchanged (no colour conversion, no mipmaps).
        let lines = if let drawn = textures?.lines { try await RealityResources.resource(drawn) } else {
            try await RealityResources.rawTexture(terrain.lines, width: size, height: size)
        }
        var material = try CustomMaterial(surfaceShader: surfaceShader, lightingModel: .unlit)
        material.baseColor = .init(tint: .white, texture: .init(color))
        material.custom = .init(value: lineParameters(terrain, flags: flags), texture: .init(lines))
        return ModelEntity(mesh: mesh, materials: [material])
    }

    private static func colorTexture(_ terrain: MapTerrain, _ textures: MapLayerRenderer.Textures?) async throws
        -> TextureResource {
        if let textures { return try await RealityResources.resource(textures.color) }
        return try await colorTexture(terrain.texture, width: terrain.textureSize, height: terrain.textureSize)
    }

    static func colorTexture(_ pixels: [UInt8], width: Int, height: Int) async throws -> TextureResource {
        try await TextureResource(image: await RealityResources.image(pixels, width: width, height: height),
                                  options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
    }

    /// Which lines the shader draws (besides borders).
    struct LineFlags: Equatable {
        var contours = false
        var rivers = true
    }

    /// `MapSurface.metal`'s custom parameter: contour interval, flags (1 contours, 2 rivers), index contour step,
    /// metres per texture pixel.
    private static func lineParameters(_ terrain: MapTerrain, flags: LineFlags) -> SIMD4<Float> {
        let style = terrain.style.style
        let bits = (flags.contours ? 1 : 0) + (flags.rivers ? 2 : 0)
        return SIMD4(style.contourInterval, Float(bits), Float(style.indexContourEvery),
                     Float(terrain.size / Double(terrain.textureSize)))
    }

    /// The map's surface shader (`MapSurface.metal`, compiled into the app's default library).
    private static let surfaceShader = CustomMaterial.SurfaceShader(named: "mapSurface", in: RealityResources.device.makeDefaultLibrary()!)

    /// Lines shown on the terrain layers.
    @ObservationIgnored private(set) var lineFlags = LineFlags()

    /// Show or hide height lines and rivers on the built layers (no rebuild needed).
    func setLines(contours: Bool, rivers: Bool) {
        lineFlags = LineFlags(contours: contours, rivers: rivers)
        for (level, entity) in entities {
            guard var material = entity.model?.materials.first as? CustomMaterial, let terrain = terrains[level]
            else { continue }
            material.custom.value = Self.lineParameters(terrain, flags: lineFlags)
            entity.model?.materials = [material]
        }
    }

    private static func makeEntity(mesh source: TerrainMesh, texture pixels: [UInt8], width: Int, height: Int,
                                   indices: [UInt32]?) async throws -> ModelEntity {
        try await makeEntity(mesh: source, texture: await colorTexture(pixels, width: width, height: height), indices: indices)
    }

    private static func makeEntity(mesh source: TerrainMesh, made: MeshResource? = nil, texture: TextureResource,
                                   indices: [UInt32]?) async throws -> ModelEntity {
        let mesh = if let made { made } else {
            try await RealityResources.makeMesh(source, indices: indices ?? source.indices)
        }
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture))
        return ModelEntity(mesh: mesh, materials: [material])
    }
}

private func length(_ v: SIMD3<Float>) -> Float { (v * v).sum().squareRoot() }

