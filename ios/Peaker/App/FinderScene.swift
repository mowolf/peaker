import CoreGraphics
import Foundation
import Observation
import PeakerKit
import RealityKit
import UIKit

/// The peak finder's "3D terrain" style: the downloaded terrain, coloured like the 3D map (height tints, forest,
/// rock, glaciers), seen from the viewpoint with the finder's own camera, so it lines up with the peak labels.
/// Unlike the map it is lit by the sun where it really is (from surface normals, on the GPU: `finderSurface` in
/// `MapSurface.metal`), followed through the day, dim after sunset. Distant ridges fade into a bluish haze in front
/// of a sky that darkens at dusk, as they do outdoors.
///
/// Three layers around the viewpoint, built once per place (and rebuilt when it moves a few hundred metres):
/// - `near`: 30 km, a vertex every ~47 m, for the slopes close by;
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

    /// Which lines the terrain shows (the map's settings): contours, rivers. Borders always.
    struct Lines: Equatable {
        var contours = false
        var rivers = true
    }

    /// A complete set of layers, ready to show.
    struct Layers {
        let key: Key
        let frame: MapFrame
        /// Finest first; the sky last.
        let entities: [ModelEntity]
        /// Heights of the near layer, so the camera never ends up under its surface.
        let ground: HeightGrid?
        /// Heights of every layer, finest first (to lay tracks on the ground).
        let grids: [HeightGrid]
    }

    private(set) var layers: Layers?
    private(set) var isBuilding = false

    /// The peak book's tracks on the terrain (`TrackRibbon`): done, planned.
    private var trackEntities: [ModelEntity] = []

    var entities: [ModelEntity] { (layers?.entities ?? []) + trackEntities }

    @ObservationIgnored private let loader: TileLoader
    @ObservationIgnored private let map: MapModel
    @ObservationIgnored private var requested: Key?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var skyEntity: ModelEntity?
    @ObservationIgnored private var lines = Lines()
    @ObservationIgnored private var sun = SIMD4<Float>(0, 1, 0, 1)
    @ObservationIgnored private var tracks: [MapTracks.Line] = []
    /// What `trackEntities` were made for: the layers' key and the tracks' version (nil: none shown).
    @ObservationIgnored private var tracksKey: (layers: Key, version: Int)?
    @ObservationIgnored private var tracksVersion: Int?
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
            task?.cancel()
            task = nil
            requested = nil
            isBuilding = false
            return
        }
        let key = Key(center: viewpoint, maxDistance: maxDistance, style: style, packVersion: packVersion)
        requested = key
        task?.cancel()
        isBuilding = true
        Self.isPending = true
        task = Task { await self.build(key, packs: packs) }
    }

    /// Set while 3D terrain is being built and for its first seconds on screen. Still set at launch, the app ended
    /// there (crashed, or ran out of memory): the finder then starts with its outlines (`AppSettings`), so it can't
    /// fail the same way again and again.
    static var isPending: Bool {
        get { UserDefaults.standard.bool(forKey: pendingKey) }
        set { UserDefaults.standard.set(newValue, forKey: pendingKey) }
    }
    nonisolated static let pendingKey = "finderTerrainPending"

    /// Drop the layers (the outline style is shown): their textures take tens of MB.
    func clear() {
        task?.cancel()
        task = nil
        requested = nil
        layers = nil
        isBuilding = false
        Self.isPending = false
        trackTask?.cancel()
        trackTask = nil
        trackEntities = []
        tracksKey = nil
    }

    /// The scene camera for the finder's pose: at the viewpoint, at the horizon's eye height (above the near
    /// layer's surface at least), looking where the pose looks, with the same vertical field of view.
    func camera(pose: CameraPose, size: CGSize, viewpoint: GeoCoordinate, eyeHeight: Double) -> SceneCamera? {
        guard let layers, size.height > 0 else { return nil }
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
        // Texture pixels: near ~15 m, detail ~39 m, regional ≤ 2048 (fewer than the map's: the finder's layers come
        // on top of the map's in memory, and from the ground the far ones are seen at a grazing angle anyway).
        let samples: [MapTerrain.Level: Int] = [.near: 2048, .detail: 3072, .regional: 2048]
        let outlines = await map.loadOutlines()
        let relief = await map.loadRelief()
        let loader = loader, overview = map.overviewTiles, landCover = map.landCover
        var entities: [ModelEntity] = []
        var ground: HeightGrid?
        var grids: [HeightGrid] = []
        var finer: (minX: Float, minZ: Float, maxX: Float, maxZ: Float)?
        // Finest first: each layer's entity is made right away (its texture is then freed) with a hole for the
        // layer before it.
        for request in requests {
            guard !Task.isCancelled,
                  let sources = await MapTerrain.sources(request, packs: packs, loader: loader, overview: overview,
                                                         landCover: landCover),
                  let terrain = await MapTerrain.build(request, sources: sources, quality: .full, packs: packs,
                                                       outlines: outlines, relief: relief, lines: true,
                                                       normals: true, textureSamples: samples[request.level]),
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
            if request.level == .near { ground = terrain.grid }
            grids.append(terrain.grid)
            finer = terrain.sceneRect
        }
        guard !Task.isCancelled, requested == key else { return }
        if let sky = try? makeSky() { entities.append(sky) }
        layers = Layers(key: key, frame: frame, entities: entities, ground: ground, grids: grids)
        updateSun()
        updateTracks()
        finish(key)
        Task {
            try? await Task.sleep(for: .seconds(20))
            if layers?.key == key { Self.isPending = false }
        }
    }

    private func finish(_ key: Key) {
        guard requested == key else { return }
        requested = nil
        task = nil
        isBuilding = false
    }

    // MARK: - Sun and lines

    /// Light the layers and the sky from where the sun is now (it moves ~¼° a minute: called every half minute).
    func updateSun(at date: Date = .now) {
        guard let layers else { return }
        sun = Self.sunParameter(at: date, coordinate: layers.key.center)
        applyParameter()
    }

    /// Show or hide contours and rivers (the map's settings) on the built layers.
    func setLines(contours: Bool, rivers: Bool) {
        let new = Lines(contours: contours, rivers: rivers)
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
    static func parameter(sun: SIMD4<Float>, lines: Lines) -> SIMD4<Float> {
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

    // MARK: - Tracks

    /// Show the peak book's tracks (the map's setting) on the terrain; nil: none. `version`: `MapTracks.version`.
    func setTracks(_ lines: [MapTracks.Line]?, version: Int) {
        tracks = lines ?? []
        tracksVersion = lines == nil ? nil : version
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
        if let tracksKey, tracksKey.layers == layers.key, tracksKey.version == version { return }
        tracksKey = (layers.key, version)
        trackTask?.cancel()
        let tracks = tracks, frame = layers.frame, grids = layers.grids
        let eye = frame.point(layers.key.center, height: 0)
        trackTask = Task {
            let (done, planned) = await Self.ribbons(tracks, frame: frame, grids: grids, eye: eye)
            guard !Task.isCancelled else { return }
            var made: [ModelEntity] = []
            for (ribbon, planned) in [(done, false), (planned, true)] where !ribbon.indices.isEmpty {
                if let entity = try? await Self.makeTrackEntity(ribbon, planned: planned) { made.append(entity) }
            }
            guard !Task.isCancelled else { return }
            trackEntities = made
        }
    }

    /// The ribbons of the tracks within the layers (the eye's ground height taken from the finest layer).
    @concurrent
    private static func ribbons(_ tracks: [MapTracks.Line], frame: MapFrame, grids: [HeightGrid],
                                eye: SIMD3<Float>) async -> (done: TrackRibbon, planned: TrackRibbon) {
        var eye = eye
        if let ground = grids.first?.sceneHeight(x: eye.x, z: eye.z, frame: frame) { eye.y = ground + 0.002 }
        let height = { (x: Float, z: Float) -> Float? in
            for grid in grids { if let h = grid.sceneHeight(x: x, z: z, frame: frame) { return h } }
            return nil
        }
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
        // Across the line (v): halo, line, halo.
        let line: (UInt8, UInt8, UInt8) = planned ? (255, 45, 85) : (219, 41, 31)
        var pixels: [UInt8] = []
        for row in 0..<16 {
            let halo = row < 4 || row >= 12
            let c = halo ? (255, 255, 255) : line
            for _ in 0..<2 { pixels += [c.0, c.1, c.2, 255] }
        }
        let texture = try await TextureResource(image: await MapModel.image(pixels, width: 2, height: 16),
                                                options: .init(semantic: .color, mipmapsMode: .none))
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture))
        return ModelEntity(mesh: mesh, materials: [material])
    }

    // MARK: - RealityKit

    private static let surfaceShader = CustomMaterial.SurfaceShader(named: "finderSurface",
                                                                    in: MapModel.device.makeDefaultLibrary()!)
    private static let skyShader = CustomMaterial.SurfaceShader(named: "finderSky",
                                                                in: MapModel.device.makeDefaultLibrary()!)

    /// A layer with the map's colours, its surface normals and its line data (contours, rivers, borders); the
    /// shader draws the lines, lights it (RealityKit's own lighting is off) and adds the haze.
    private static func makeEntity(_ terrain: MapTerrain, indices: [UInt32], parameter: SIMD4<Float>) async throws
        -> ModelEntity {
        let size = terrain.textureSize
        let mesh = try await MapModel.makeMesh(terrain.mesh, indices: indices)
        let color = try await TextureResource(image: await MapModel.image(terrain.texture, width: size, height: size),
                                              options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
        // The normals must arrive as they are (no colour conversion), with smaller versions for far away; the line
        // data likewise, read texel by texel (no mipmaps).
        let normals = try await MapModel.rawTexture(terrain.normals, width: terrain.normalSize,
                                                    height: terrain.normalSize, mipmapped: true)
        let lines = try await MapModel.rawTexture(terrain.lines, width: size, height: size)
        var material = try CustomMaterial(surfaceShader: surfaceShader, lightingModel: .unlit)
        material.baseColor = .init(tint: .white, texture: .init(color))
        // In the emissive slot: the shader reads it itself (the normal slot is a tangent-space normal map to
        // RealityKit, which the terrain's meshes have no tangents for).
        material.emissiveColor = .init(texture: .init(normals))
        material.custom = .init(value: parameter, texture: .init(lines))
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
