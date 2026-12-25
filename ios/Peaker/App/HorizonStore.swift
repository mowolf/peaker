import Foundation
import Observation
import os
import PeakerKit

/// What the viewer shows for the current viewpoint: horizon and ridges, visible peaks, and the sun's day.
///
/// Computes in the background, one computation at a time. While one runs, newer requests are coalesced:
/// only the latest waits and runs next (moving in a car or train would otherwise start a new full sweep every
/// few seconds while older ones are still busy).
@MainActor
@Observable
final class HorizonStore {
    /// Inputs of a computation; a new request is computed only if it differs enough from the last one.
    struct Request: Equatable {
        var viewpoint: GeoCoordinate
        /// Horizontal accuracy of the GPS fix used (metres); nil for fixed viewpoints.
        var accuracy: Double?
        var maxDistance: Double
        var eyeHeight: Double
        var packVersion: Int
        /// Also make the shaded landscape (`relief`) for the outlines.
        var shading = false
    }

    private(set) var observer: GeoCoordinate?
    /// DEM height at the viewpoint (metres).
    private(set) var observerGround: Double?
    private(set) var horizon: HorizonResult?
    private(set) var visiblePeaks: [VisiblePeak] = []
    /// The landscape shaded, to go under the outlines; follows a moment after the horizon.
    private(set) var relief: FinderRelief?
    /// Huts in line of sight up to `hutDistance` away.
    private(set) var visibleHuts: [VisibleHut] = []
    /// The summit the viewpoint is on, if any (see `PeakInfo.summit(at:ground:in:)`).
    private(set) var summit: PeakInfo?
    private(set) var isComputing = false
    /// No elevation data at the viewpoint (pack not downloaded).
    private(set) var noDataHere = false
    /// The sun path with rise/set over the terrain for `sunDate`'s day (today unless another is chosen);
    /// refreshed with the horizon and at midnight.
    private(set) var sunDay: Sun.Day?
    /// The moment the sun is shown for: nil for now (and today's path), else a chosen date and time (the 3D
    /// terrain's light, `FinderScene.lightDate`).
    private(set) var sunDate: Date?
    /// The viewpoint's time zone: the sun path's hours and its day use the place's clock (the phone's for the
    /// GPS position).
    private(set) var timeZone = TimeZone.current
    /// "Now" for the sun when no other moment is chosen; ticks every half minute (`tickSun`) so the sun moves
    /// while the view rests.
    private(set) var sunClock = Date()
    /// Increases whenever a new result is shown; views key caches of per-result work on it.
    private(set) var resultID = 0

    /// Where `relief` was made for.
    @ObservationIgnored private var reliefPlace: GeoCoordinate?
    @ObservationIgnored private var sunDayStart: Date?
    @ObservationIgnored private let policy = RecomputePolicy()
    @ObservationIgnored private var computedFor: Request?
    /// One cache for the finder, its 3D terrain, the map and the peak portraits (`AppModel.init`).
    @ObservationIgnored let tileLoader: TileLoader
    /// A computation is running; new requests go to `pending`.
    @ObservationIgnored private var isRunning = false
    /// The latest request that arrived while computing (older ones are dropped).
    @ObservationIgnored private var pending: (request: Request, packs: PackSnapshot)?

    /// Counts `clear` calls: a computation started before one isn't shown.
    @ObservationIgnored private var clears = 0

    init(tileLoader: TileLoader) {
        self.tileLoader = tileLoader
    }

    /// Recompute when the viewpoint moved > 75 m or became much more accurate, or any other input changed.
    /// Returns once the request's result is shown, or right away if it was queued behind a running one.
    func update(_ request: Request, packs: @autoclosure () -> PackSnapshot, force: Bool = false) async {
        if !force, let last = computedFor, !needsRecompute(from: last, to: request) { return }
        computedFor = request
        isComputing = true
        if isRunning {
            pending = (request, packs())
            return
        }
        isRunning = true
        var next: (request: Request, packs: PackSnapshot)? = (request, packs())
        while let job = next {
            pending = nil
            let loader = tileLoader
            let clears = clears
            let signpost = Signposts.signposter.beginInterval("Horizon")
            let output = await Task.detached(priority: .userInitiated) {
                await Self.compute(job.request, packs: job.packs, loader: loader)
            }.value
            Signposts.signposter.endInterval("Horizon", signpost)
            // Always newer than what's on screen, so show it even if another request is waiting.
            if clears == self.clears {
                apply(output, for: job.request)
                if job.request.shading, let output { shade(output, at: job.request.viewpoint) }
            }
            next = pending
        }
        isRunning = false
        isComputing = false
    }

    /// Nothing to show any more, as before the first fix: a chosen place was left and your position isn't known.
    func clear() {
        clears += 1
        pending = nil
        computedFor = nil
        guard observer != nil else { return }
        resultID += 1
        observer = nil
        noDataHere = false
        relief = nil
        showNothing()
    }

    private func showNothing() {
        observerGround = nil
        horizon = nil
        visiblePeaks = []
        visibleHuts = []
        summit = nil
        sunDay = nil
    }

    /// Shade the landscape in the background. The last one stays until then for steps of a walk (they hardly differ).
    private func shade(_ output: Output, at place: GeoCoordinate) {
        let id = resultID
        let horizon = output.horizon, terrain = output.terrain
        Task {
            let panorama = await Task.detached(priority: .userInitiated) {
                ReliefPanorama.compute(horizon: horizon, terrain: terrain)
            }.value
            guard id == resultID else { return }  // a newer result meanwhile, with its own
            relief = FinderRelief(panorama)
            reliefPlace = place
        }
    }

    private func apply(_ output: Output?, for request: Request) {
        resultID += 1
        observer = request.viewpoint
        if output == nil || !request.shading || reliefPlace.map({ Geo.distance($0, request.viewpoint) > 500 }) ?? true {
            relief = nil
        }
        if let output {
            noDataHere = false
            observerGround = output.ground
            horizon = output.horizon
            visiblePeaks = output.visible
            visibleHuts = output.huts
            summit = output.summit
            refreshSun(force: true)
        } else {
            noDataHere = true
            showNothing()
        }
    }

    private func needsRecompute(from last: Request, to new: Request) -> Bool {
        guard last.maxDistance == new.maxDistance, last.eyeHeight == new.eyeHeight,
              last.packVersion == new.packVersion, last.shading || !new.shading else { return true }
        return policy.shouldRecompute(from: last.viewpoint, oldAccuracy: last.accuracy,
                                      to: new.viewpoint, newAccuracy: new.accuracy)
    }

    /// Show the sun for `date` (nil: now): its path for that day and the sun itself at that moment.
    func showSun(at date: Date?) {
        guard date != sunDate else { return }
        sunDate = date
        refreshSun()
    }

    /// The viewpoint's time zone changed (another place): its sun path in that clock.
    func setTimeZone(_ zone: TimeZone) {
        guard zone != timeZone else { return }
        timeZone = zone
        refreshSun(force: true)
    }

    /// Move "now" on (and the sun's day at midnight).
    func tickSun() {
        sunClock = Date()
        refreshSun()
    }

    /// Recompute the sun's day when the horizon changed (`force`) or its day changed (midnight, another date).
    func refreshSun(force: Bool = false) {
        guard let horizon else { sunDay = nil; return }
        let moment = sunDate ?? Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.startOfDay(for: moment)
        guard force || sunDayStart != day else { return }
        sunDayStart = day
        sunDay = Sun.day(containing: moment, at: horizon.observer, timeZone: timeZone, horizon: horizon,
                         observerHeight: horizon.observerHeight)
    }

    // MARK: - Computation (background)

    private struct Output: Sendable {
        var ground: Double
        var horizon: HorizonResult
        var terrain: TerrainModel
        var visible: [VisiblePeak]
        var huts: [VisibleHut]
        var summit: PeakInfo?
    }

    /// Farther huts are too small to make out.
    nonisolated private static let hutDistance = 15_000.0

    /// Huts in line of sight. They stand on the drawn terrain: the height in their data may be off by some metres.
    nonisolated private static func huts(around target: GeoCoordinate, horizon: HorizonResult, terrain: TerrainModel,
                                         databases: [URL]) -> [VisibleHut] {
        HutDatabase.huts(near: target, radius: hutDistance, in: databases, limit: 1000).compactMap { hut in
            let c = hut.coordinate
            let ground = terrain.height(latitude: c.latitude, longitude: c.longitude).map { Double($0) } ?? hut.elevation
            guard let ground, let g = horizon.visibility(of: c, height: ground + 5, tolerance: 10, isSummit: false) else {
                return nil
            }
            return VisibleHut(hut: hut, azimuth: g.azimuth, altitude: g.altitude, distance: g.distance)
        }
    }

    nonisolated private static func compute(_ request: Request, packs: PackSnapshot, loader: TileLoader) async -> Output? {
        let target = request.viewpoint
        var settings = HorizonSettings()
        settings.maxDistance = request.maxDistance
        settings.azimuthStep = 0.1  // fine enough for the telephoto lens (8×: 0.1° is ~10 points on screen)
        let ids = TileID.covering(center: target, radius: request.maxDistance)
        // High-detail (30 m) terrain where it matters: within ~35 km of the viewer.
        let near = Set(TileID.covering(center: target, radius: 35_000))
        // All peaks on the covered tiles in one query per database: their heights are burned into the tiles,
        // and the same list gives the labels (peaks beyond the view distance are dropped by visibility).
        let peaks = PeakDatabase.peaks(in: packs.peakDatabases,
                                       boxes: GeoBox.covering(ids, margin: TileLoader.summitMargin))
        let tiles = await loader.tiles(ids, near: near, files: packs.tileFiles, files30: packs.tileFiles30,
                                       peaks: peaks, version: request.packVersion)
        let terrain = TerrainModel(covering: ids, tiles: tiles) { id in packs.landTiles?.contains(id) }
        #if DEBUG
        if DemoTerrain.isActive {
            return compute(request, settings: settings, terrain: DemoTerrain.terrain, peaks: DemoTerrain.peaks, databases: [])
        }
        #endif
        return compute(request, settings: settings, terrain: terrain, peaks: peaks, databases: packs.peakDatabases)
    }

    nonisolated private static func compute(_ request: Request, settings: HorizonSettings, terrain: TerrainModel,
                                            peaks: [PeakInfo], databases: [URL]) -> Output? {
        let target = request.viewpoint
        guard let height = terrain.height(latitude: target.latitude, longitude: target.longitude) else { return nil }
        let ground = PeakInfo.standingGround(at: target, ground: Double(height), in: peaks)
        let horizon = HorizonEngine.compute(observer: target, observerHeight: ground + request.eyeHeight,
                                            terrain: terrain, settings: settings)
        return Output(ground: ground, horizon: horizon, terrain: terrain, visible: horizon.visiblePeaks(peaks),
                      huts: huts(around: target, horizon: horizon, terrain: terrain, databases: databases),
                      summit: PeakInfo.summit(at: target, ground: ground, in: peaks))
    }
}
