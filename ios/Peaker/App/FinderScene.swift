import CoreGraphics
import Foundation
import Observation
import os
import PeakerKit
import RealityKit
import UIKit

/// The peak finder's "3D terrain" style: the downloaded terrain, coloured like the 3D map (height tints, forest,
/// rock, glaciers), seen from the viewpoint with the finder's own camera, so it lines up with the peak labels.
/// Unlike the map it is lit by the sun (from surface normals, on the GPU: `finderSurface` in `MapSurface.metal`),
/// with the shadows mountains cast (`TerrainShadow`): by default as at noon today, any day and time can be chosen
/// (`setLight`). Distant ridges fade into a bluish haze in front
/// of a sky that darkens at dusk, as they do outdoors.
///
/// Three layers around the viewpoint, built once per place (and rebuilt when it moves a few hundred metres):
/// - `near`: 30 km, a vertex every few metres around the viewpoint and ever fewer outwards, for the slopes close by;
/// - `detail`: 120 km at ~125 m (30 m tiles in the middle where downloaded);
/// - `regional`: twice the view distance, from the 90 m tiles or smaller versions of them.
/// Each cuts a hole for the finer one inside it. The frame bends the ground with the Earth's curvature (less
/// refraction, as the horizon engine does), and heights are true to scale. Until the first set is ready the finder
/// draws its outlines; a new set replaces the old one only once it is complete.
@MainActor
@Observable
final class FinderScene {
    /// What a set of layers is built for.
    struct Key: Equatable {
        var center: GeoCoordinate
        var maxDistance: Double
        var style: MapStyleChoice
        var packVersion: Int
    }

    /// A complete set of layers, ready to show.
    struct Layers {
        let key: Key
        let frame: MapFrame
        /// Finest first; the sky last.
        let entities: [ModelEntity]
        /// Heights of every layer, finest first, for the shadows.
        let grids: [HeightGrid]
        /// The near layer's surface as drawn: keeps the camera above it.
        let ground: FocusedGrid?
    }

    private(set) var layers: Layers?
    /// When the terrain is lit: noon today unless another day or time is chosen (`FinderLightView`).
    private(set) var lightDate = FinderScene.noon(of: .now, in: .current)
    /// When the default light's day was set.
    @ObservationIgnored private var launched = Date.now
    /// The viewpoint's time zone: the light's day and time of day are the place's (noon is noon there).
    private(set) var timeZone = TimeZone.current

    /// The peak book's tracks on the terrain (`TrackRibbon`): done, planned.
    private var trackEntities: [ModelEntity] = []

    var entities: [ModelEntity] { (layers?.entities ?? []) + trackEntities }

    @ObservationIgnored private let loader: TileLoader
    @ObservationIgnored private let map: MapModel
    @ObservationIgnored private var requested: Key?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var skyEntity: ModelEntity?
    /// Which lines the terrain shows (the map's settings; borders always).
    @ObservationIgnored private var lines = MapModel.LineFlags()
    @ObservationIgnored private var sun = SIMD4<Float>(0, 1, 0, 1)
    @ObservationIgnored private var shadowTask: Task<Void, Never>?
    @ObservationIgnored private var tracks: [MapTracks.Line] = []
    /// `MapTracks.version` of `tracks`; nil: none are shown.
    @ObservationIgnored private var tracksVersion: Int?
    @ObservationIgnored private var eyeHeight: Double?
    /// What `trackEntities` were made for: the layers' key, the tracks' version and the eye height (nil: none).
    @ObservationIgnored private var tracksKey: (layers: Key, version: Int, eyeHeight: Double?)?
    @ObservationIgnored private var trackTask: Task<Void, Never>?

    /// - Parameters:
    ///   - loader: the horizon's tile loader, so the tiles decoded for one serve the other;
    ///   - map: the map's shared overview tiles, land cover, country outlines and world relief.
    init(loader: TileLoader, map: MapModel) {
        self.loader = loader
        self.map = map
    }

    /// The layers are rebuilt when the viewpoint is this far (metres) from their centre.
    private static let rebuildDistance = 300.0
    /// Radius (km) of the sky around the viewpoint: beyond the largest layer, inside the far plane.
    private static let skyRadius: Float = 1200

    /// Pale sky blue (the sky's horizon colour), behind everything.
    static let background = UIColor(red: 0.81, green: 0.88, blue: 0.95, alpha: 1)

    /// Build the layers for a viewpoint unless the shown (or building) ones fit it.
    func update(viewpoint: GeoCoordinate, maxDistance: Double, style: MapStyleChoice, packs: PackSnapshot,
                packVersion: Int) {
        func fits(_ key: Key?) -> Bool {
            guard let key else { return false }
            return key.maxDistance == maxDistance && key.style == style && key.packVersion == packVersion
                && Geo.distance(key.center, viewpoint) < Self.rebuildDistance
        }
        if fits(requested) { return }
        if fits(layers?.key) {
            guard requested != nil else { return }  // nothing else is being built
            task?.cancel()
            task = nil
            requested = nil
            isUnproven = false
            return
        }
        let key = Key(center: viewpoint, maxDistance: maxDistance, style: style, packVersion: packVersion)
        requested = key
        task?.cancel()
        isUnproven = true
        task = Task { await self.build(key, packs: packs) }
    }

    /// 3D terrain is being built or in its first seconds on screen: not yet known to work on this device.
    @ObservationIgnored private var isUnproven = false { didSet { storePending() } }
    /// The app is on screen. When it isn't, its end says nothing about the terrain: the user swiped it away, or iOS
    /// ended it while suspended.
    @ObservationIgnored var isAppActive = true { didSet { storePending() } }

    /// Stored while unproven terrain is on screen. Still stored at launch, the app ended there (crashed, or ran out
    /// of memory): the finder then starts with its outlines (`AppSettings`), so it can't fail the same way again and
    /// again.
    private func storePending() {
        let isPending = isUnproven && isAppActive
        guard isPending != UserDefaults.standard.bool(forKey: Self.pendingKey) else { return }
        UserDefaults.standard.set(isPending, forKey: Self.pendingKey)
    }
    nonisolated static let pendingKey = "finderTerrainPending"

    /// Drop the layers (the outline style is shown): their textures take tens of MB.
    func clear() {
        task?.cancel()
        task = nil
        requested = nil
        layers = nil
        shadowTask?.cancel()
        shadowTask = nil
        trackTask?.cancel()
        trackTask = nil
        trackEntities = []
        tracksKey = nil
        isUnproven = false
    }

    /// Drop the layers to free memory (the finder isn't on screen; it builds them again). Their meshes and textures
    /// go at once: a view that still holds the entities (none updates in the background) would keep them alive.
    func release() {
        let old = entities
        clear()
        skyEntity = nil
        for entity in old { entity.model = nil }
    }

    /// The scene camera for the finder's pose: at the viewpoint, at the horizon's eye height (above the near
    /// layer's surface at least), looking where the pose looks, with the same vertical field of view.
    func camera(pose: CameraPose, size: CGSize, viewpoint: GeoCoordinate, eyeHeight: Double) -> SceneCamera? {
        // Not in the last place's layers while the new one's are being built: the outlines show meanwhile.
        guard let layers, size.height > 0,
              Geo.distance(layers.key.center, viewpoint) < Self.rebuildDistance * 3 else { return nil }
        var eye = layers.frame.point(viewpoint, height: eyeHeight)
        if let ground = layers.ground?.sceneHeight(x: eye.x, z: eye.z, frame: layers.frame) {
            eye.y = max(eye.y, ground + 0.003)
        }
        let fieldOfView = 2 * atan(Double(size.height) / 2 / pose.focalLength) * 180 / Double.pi
        return SceneCamera(eye: eye, target: eye + Self.scene(pose.forward), up: Self.scene(pose.up),
                           fieldOfView: Float(fieldOfView), near: 0.002, far: 2000)
    }

    /// A world direction (north, west, up) in scene axes (east, up, south).
    private static func scene(_ v: Vec3) -> SIMD3<Float> { SIMD3(Float(-v.y), Float(v.z), Float(-v.x)) }

    // MARK: - Building

    private func build(_ key: Key, packs: PackSnapshot) async {
        let signpost = Signposts.signposter.beginInterval("Finder terrain")
        defer { Signposts.signposter.endInterval("Finder terrain", signpost) }
        let frame = MapFrame(center: key.center, exaggeration: 1, curvature: true)
        let regionalSize = min(2_000_000, max(160_000, key.maxDistance * 2.1))
        let requests: [MapTerrain.Request] = [
            .init(level: .near, frame: frame, center: key.center, size: MapTerrain.nearSize, style: key.style,
                  packVersion: key.packVersion),
            .init(level: .detail, frame: frame, center: key.center, size: MapTerrain.detailSize, style: key.style,
                  packVersion: key.packVersion),
            .init(level: .regional, frame: frame, center: key.center, size: regionalSize, style: key.style,
                  packVersion: key.packVersion),
        ]
        let outlines = await map.loadOutlines()
        let relief = await map.loadRelief()
        let loader = loader, overview = map.overviewTiles, landCover = map.landCover
        var entities: [ModelEntity] = []
        var grids: [HeightGrid] = []
        var ground: FocusedGrid?
        var finer: (minX: Float, minZ: Float, maxX: Float, maxZ: Float)?
        // Finest first: each layer's entity is made right away (its texture is then freed) with a hole for the
        // layer before it.
        for request in requests {
            guard !Task.isCancelled,
                  let sources = await MapTerrain.sources(request, packs: packs, loader: loader, overview: overview,
                                                         landCover: landCover),
                  let terrain = await MapTerrain.build(request, sources: sources, quality: .full, packs: packs,
                                                       outlines: outlines, relief: relief, lines: true,
                                                       normals: true),
                  !Task.isCancelled else { return finish(key) }
            let indices = await MapModel.holeIndices(terrain.mesh, width: terrain.grid.width,
                                                     height: terrain.grid.height, excluding: finer)
            guard !Task.isCancelled,
                  let entity = try? await Self.makeEntity(terrain, indices: indices,
                                                          parameter: Self.parameter(sun: sun, lines: lines)) else {
                return finish(key)
            }
            // A little below the near layer, so the two never flicker where they overlap (the regional layer
            // already lies lower).
            if request.level == .detail { entity.position.y = -0.008 }
            entities.append(entity)
            grids.append(terrain.grid)
            ground = ground ?? terrain.focused
            finer = terrain.sceneRect
        }
        guard !Task.isCancelled, requested == key else { return }
        if let sky = try? makeSky() { entities.append(sky) }
        layers = Layers(key: key, frame: frame, entities: entities, grids: grids, ground: ground)
        Signposts.logMemory("Finder terrain built")
        updateSun()
        updateShadows(after: .zero)
        trackEntities = []  // made for the old layers' frame
        updateTracks()
        finish(key)
        Task {
            try? await Task.sleep(for: .seconds(20))
            if layers?.key == key, requested == nil { isUnproven = false }
        }
    }

    /// A build ended. Not a cancelled one: who cancelled it may have started another for the same key already.
    private func finish(_ key: Key) {
        guard !Task.isCancelled, requested == key else { return }
        requested = nil
        task = nil
        if layers?.key != key { isUnproven = false }  // nothing was built
    }

    // MARK: - Sun and lines

    /// 12:00 on the day of `date` in `zone`.
    static func noon(of date: Date, in zone: TimeZone) -> Date {
        calendar(zone).date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
    }

    /// The user's calendar in `zone`.
    static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar.current
        calendar.timeZone = zone
        return calendar
    }

    /// Another place's clock: keep the light's day and time of day on that clock (12:00 stays 12:00 there).
    func setTimeZone(_ zone: TimeZone) {
        guard zone != timeZone else { return }
        let parts = Self.calendar(timeZone).dateComponents([.era, .year, .month, .day, .hour, .minute], from: lightDate)
        timeZone = zone
        setLight(Self.calendar(zone).date(from: parts) ?? lightDate)
    }

    /// Light the terrain as at `date`: the sun's direction and the daylight at once, the cast shadows a moment
    /// later (they take a fraction of a second, so a moving slider only computes them once it rests).
    func setLight(_ date: Date) {
        guard date != lightDate else { return }
        lightDate = date
        updateSun()
        updateShadows(after: .milliseconds(250))
    }

    /// The app is back, maybe days later: today's noon, unless another day or time was chosen.
    func refreshLightDay() {
        let today = Self.noon(of: .now, in: timeZone)
        if lightDate == Self.noon(of: launched, in: timeZone), today != lightDate {
            launched = .now
            setLight(today)
        }
    }

    /// Light the layers and the sky from where the sun is at `lightDate`.
    func updateSun() {
        guard let layers else { return }
        sun = Self.sunParameter(at: lightDate, coordinate: layers.key.center)
        applyParameter()
    }

    /// Show or hide contours and rivers (the map's settings) on the built layers.
    func setLines(contours: Bool, rivers: Bool) {
        let new = MapModel.LineFlags(contours: contours, rivers: rivers)
        guard new != lines else { return }
        lines = new
        applyParameter()
    }

    private func applyParameter() {
        guard let layers else { return }
        let value = Self.parameter(sun: sun, lines: lines)
        for entity in layers.entities {
            guard var material = entity.model?.materials.first as? CustomMaterial,
                  material.custom.value != value else { continue }
            material.custom.value = value
            entity.model?.materials = [material]
        }
    }

    /// The shaders' custom parameter (`MapSurface.metal`): xyz the direction to the sun in scene axes (east, up,
    /// south); w the daylight (`sunParameter`'s w) plus 2 × the line flags (1 contours, 2 rivers).
    static func parameter(sun: SIMD4<Float>, lines: MapModel.LineFlags) -> SIMD4<Float> {
        let flags = (lines.contours ? 1 : 0) + (lines.rivers ? 2 : 0)
        var value = sun
        value.w = min(sun.w, 0.999) + Float(2 * flags)
        return value
    }

    /// The direction to the sun in scene axes (east, up, south) and the daylight, 0 from 6° below the horizon
    /// (dark) to 1 from 6° above it.
    static func sunParameter(at date: Date, coordinate: GeoCoordinate) -> SIMD4<Float> {
        let sun = Sun.position(at: date, coordinate: coordinate)
        let azimuth = sun.azimuth * .pi / 180, altitude = sun.altitude * .pi / 180
        let t = min(1, max(0, (sun.altitude + 6) / 12))
        let daylight = t * t * (3 - 2 * t)
        return SIMD4(Float(cos(altitude) * sin(azimuth)), Float(sin(altitude)), Float(-cos(altitude) * cos(azimuth)),
                     Float(daylight))
    }

    // MARK: - Shadows

    /// Shadow texture pixels per side, per layer (finest first): ~60 m close by, ~160 m and coarser further out.
    private static let shadowSamples = [512, 768, 512]

    /// Recompute the cast shadows of all layers for `lightDate` (after `delay`, replacing a pending run).
    private func updateShadows(after delay: Duration) {
        shadowTask?.cancel()
        guard let layers else { return }
        let date = lightDate, grids = layers.grids, entities = layers.entities, key = layers.key
        shadowTask = Task {
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            let sun = Sun.position(at: date, coordinate: key.center)
            let signpost = Signposts.signposter.beginInterval("Finder shadows")
            defer { Signposts.signposter.endInterval("Finder shadows", signpost) }
            for (index, grid) in grids.enumerated() {
                let samples = Self.shadowSamples[min(index, Self.shadowSamples.count - 1)]
                let mask = await Self.shadowMask(grid, samples: samples, layers: grids, azimuth: sun.azimuth,
                                                 altitude: sun.altitude)
                guard !Task.isCancelled, self.layers?.key == key,
                      let texture = try? await RealityResources.rawTexture(mask, width: samples, height: samples,
                                                                   mipmapped: true),
                      !Task.isCancelled, self.layers?.key == key,
                      var material = entities[index].model?.materials.first as? CustomMaterial else { return }
                material.ambientOcclusion = .init(texture: .init(texture))
                entities[index].model?.materials = [material]
            }
        }
    }

    @concurrent
    private static func shadowMask(_ grid: HeightGrid, samples: Int, layers: [HeightGrid], azimuth: Double,
                                   altitude: Double) async -> [UInt8] {
        TerrainShadow.mask(area: grid, samples: samples, layers: layers, azimuth: azimuth, altitude: altitude)
    }

    // MARK: - Tracks

    /// Show the peak book's tracks (the map's setting) on the terrain; nil: none. `version`: `MapTracks.version`;
    /// `eyeHeight`: the viewpoint's eye above sea level (metres), which the ribbons turn to face (nil: on the
    /// ground).
    func setTracks(_ lines: [MapTracks.Line]?, version: Int, eyeHeight: Double?) {
        tracks = lines ?? []
        tracksVersion = lines == nil ? nil : version
        self.eyeHeight = eyeHeight
        updateTracks()
    }

    /// (Re)make the track ribbons for the shown layers, off the main thread.
    private func updateTracks() {
        guard let layers, let version = tracksVersion else {
            trackTask?.cancel()
            trackTask = nil
            tracksKey = nil
            if !trackEntities.isEmpty { trackEntities = [] }
            return
        }
        if let tracksKey, tracksKey.layers == layers.key, tracksKey.version == version,
           tracksKey.eyeHeight == eyeHeight { return }
        tracksKey = (layers.key, version, eyeHeight)
        trackTask?.cancel()
        let tracks = tracks, frame = layers.frame, grids = layers.grids, ground = layers.ground
        let eye = frame.point(layers.key.center, height: eyeHeight ?? 0)
        trackTask = Task {
            let (done, planned) = await Self.ribbons(tracks, frame: frame, ground: ground, grids: grids, eye: eye)
            guard !Task.isCancelled else { return }
            var made: [ModelEntity] = []
            for (ribbon, planned) in [(done, false), (planned, true)] where !ribbon.indices.isEmpty {
                if let entity = try? await Self.makeTrackEntity(ribbon, planned: planned) { made.append(entity) }
            }
            guard !Task.isCancelled else { return }
            trackEntities = made
        }
    }

    /// The ribbons of the tracks within the layers, facing `eye` (kept above the ground). `ground`: the near layer as drawn,
    /// finer than its heights in `grids`.
    @concurrent
    private static func ribbons(_ tracks: [MapTracks.Line], frame: MapFrame, ground: FocusedGrid?, grids: [HeightGrid],
                                eye: SIMD3<Float>) async -> (done: TrackRibbon, planned: TrackRibbon) {
        let height = { (x: Float, z: Float) -> Float? in
            if let h = ground?.sceneHeight(x: x, z: z, frame: frame) { return h }
            for grid in grids { if let h = grid.sceneHeight(x: x, z: z, frame: frame) { return h } }
            return nil
        }
        var eye = eye
        if let h = height(eye.x, eye.z) { eye.y = max(eye.y, h + 0.002) }
        var done = TrackRibbon(), planned = TrackRibbon()
        for track in tracks {
            if Task.isCancelled { break }
            for segment in track.line.segments {
                let points = segment.map { frame.point($0, height: 0) }
                if track.isPlanned {
                    planned.add(points, eye: eye, dashed: true, height: height)
                } else {
                    done.add(points, eye: eye, dashed: false, height: height)
                }
            }
        }
        return (done, planned)
    }

    /// A ribbon drawn as on the map: red for tours done, pink for planned routes, with a light halo; unlit.
    private static func makeTrackEntity(_ ribbon: TrackRibbon, planned: Bool) async throws -> ModelEntity {
        var descriptor = MeshDescriptor(name: planned ? "planned" : "tracks")
        descriptor.positions = MeshBuffers.Positions(ribbon.positions)
        descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(ribbon.uvs)
        descriptor.primitives = .triangles(ribbon.indices)
        let mesh = try await MeshResource(from: [descriptor])
        // Across the line (v): halo, line, halo; along u it fades into the haze of the terrain by day (`hazeColor` and
        // `maxHaze` in `MapSurface.metal`).
        let line: SIMD3<Float> = planned ? SIMD3(255, 45, 85) : SIMD3(219, 41, 31)
        let haze = SIMD3<Float>(177, 194, 218), maxHaze: Float = 0.85, width = 32
        var pixels: [UInt8] = []
        for row in 0..<16 {
            let color = row < 4 || row >= 12 ? SIMD3<Float>(repeating: 255) : line
            for column in 0..<width {
                let c = color + (haze - color) * (maxHaze * Float(column) / Float(width - 1))
                pixels += [UInt8(c.x), UInt8(c.y), UInt8(c.z), 255]
            }
        }
        let texture = try await TextureResource(image: await RealityResources.image(pixels, width: width, height: 16),
                                                options: .init(semantic: .color, mipmapsMode: .none))
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture))
        return ModelEntity(mesh: mesh, materials: [material])
    }

    // MARK: - RealityKit

    private static let surfaceShader = CustomMaterial.SurfaceShader(named: "finderSurface",
                                                                    in: RealityResources.device.makeDefaultLibrary()!)
    private static let skyShader = CustomMaterial.SurfaceShader(named: "finderSky",
                                                                in: RealityResources.device.makeDefaultLibrary()!)

    /// A layer with the map's colours, its surface normals and its line data (contours, rivers, borders); the
    /// shader draws the lines, lights it (RealityKit's own lighting is off) and adds the haze.
    private static func makeEntity(_ terrain: MapTerrain, indices: [UInt32], parameter: SIMD4<Float>) async throws
        -> ModelEntity {
        let size = terrain.textureSize
        let mesh = try await RealityResources.makeMesh(terrain.mesh, indices: indices)
        let color = try await TextureResource(image: await RealityResources.image(terrain.texture, width: size, height: size),
                                              options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
        // The normals must arrive as they are (no colour conversion), with smaller versions for far away; the line
        // data likewise, read texel by texel (no mipmaps).
        let normals = try await RealityResources.rawTexture(terrain.normals, width: terrain.normalSize,
                                                    height: terrain.normalSize, mipmapped: true)
        let lines = try await RealityResources.rawTexture(terrain.lines, width: size, height: size)
        // Cast shadows (`TerrainShadow`) in the ambient occlusion slot, read by the shader: all sun until computed.
        let shadows = try await RealityResources.rawTexture([UInt8](repeating: 255, count: 4 * 4 * 4), width: 4, height: 4)
        var material = try CustomMaterial(surfaceShader: surfaceShader, lightingModel: .unlit)
        material.baseColor = .init(tint: .white, texture: .init(color))
        // In the emissive slot: the shader reads it itself (the normal slot is a tangent-space normal map to
        // RealityKit, which the terrain's meshes have no tangents for).
        material.emissiveColor = .init(texture: .init(normals))
        material.custom = .init(value: parameter, texture: .init(lines))
        material.ambientOcclusion = .init(texture: .init(shadows))
        return ModelEntity(mesh: mesh, materials: [material])
    }

    /// The sky: a sphere around the viewpoint, seen from inside, coloured by altitude in its shader. Made once.
    private func makeSky() throws -> ModelEntity {
        if let skyEntity { return skyEntity }
        var material = try CustomMaterial(surfaceShader: Self.skyShader, lightingModel: .unlit)
        material.faceCulling = .none
        let entity = ModelEntity(mesh: .generateSphere(radius: Self.skyRadius), materials: [material])
        skyEntity = entity
        return entity
    }
}
