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

    /// A complete set of layers, ready to show.
    struct Layers {
        let key: Key
        let frame: MapFrame
        /// Finest first; the sky last.
        let entities: [ModelEntity]
        /// Heights of the near layer, so the camera never ends up under its surface.
        let ground: HeightGrid?
    }

    private(set) var layers: Layers?
    private(set) var isBuilding = false

    var entities: [ModelEntity] { layers?.entities ?? [] }

    @ObservationIgnored private let loader: TileLoader
    @ObservationIgnored private let map: MapModel
    @ObservationIgnored private var requested: Key?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var skyEntity: ModelEntity?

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
        task = Task { await self.build(key, packs: packs) }
    }

    /// Drop the layers (the outline style is shown): their textures take tens of MB.
    func clear() {
        task?.cancel()
        task = nil
        requested = nil
        layers = nil
        isBuilding = false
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
        let outlines = await map.loadOutlines()
        let relief = await map.loadRelief()
        let loader = loader, overview = map.overviewTiles, landCover = map.landCover
        var entities: [ModelEntity] = []
        var ground: HeightGrid?
        var finer: (minX: Float, minZ: Float, maxX: Float, maxZ: Float)?
        // Finest first: each layer's entity is made right away (its texture is then freed) with a hole for the
        // layer before it.
        for request in requests {
            guard !Task.isCancelled,
                  let sources = await MapTerrain.sources(request, packs: packs, loader: loader, overview: overview,
                                                         landCover: landCover),
                  let terrain = await MapTerrain.build(request, sources: sources, quality: .full, packs: packs,
                                                       outlines: outlines, relief: relief, lines: false,
                                                       normals: true),
                  !Task.isCancelled else { return finish(key) }
            let indices = await MapModel.holeIndices(terrain.mesh, width: terrain.grid.width,
                                                     height: terrain.grid.height, excluding: finer)
            guard !Task.isCancelled, let entity = try? await Self.makeEntity(terrain, indices: indices) else {
                return finish(key)
            }
            // A little below the near layer, so the two never flicker where they overlap (the regional layer
            // already lies lower).
            if request.level == .detail { entity.position.y = -0.008 }
            entities.append(entity)
            if request.level == .near { ground = terrain.grid }
            finer = terrain.sceneRect
        }
        guard !Task.isCancelled, requested == key else { return }
        if let sky = try? makeSky() { entities.append(sky) }
        layers = Layers(key: key, frame: frame, entities: entities, ground: ground)
        updateSun()
        finish(key)
    }

    private func finish(_ key: Key) {
        guard requested == key else { return }
        requested = nil
        task = nil
        isBuilding = false
    }

    // MARK: - Sun

    /// Light the layers and the sky from where the sun is now (it moves ~¼° a minute: called every half minute).
    func updateSun(at date: Date = .now) {
        guard let layers else { return }
        let value = Self.sunParameter(at: date, coordinate: layers.key.center)
        for entity in layers.entities {
            guard var material = entity.model?.materials.first as? CustomMaterial else { continue }
            material.custom.value = value
            entity.model?.materials = [material]
        }
    }

    /// The shaders' custom parameter: the direction to the sun in scene axes (east, up, south) and the daylight,
    /// 0 from 6° below the horizon (dark) to 1 from 6° above it.
    static func sunParameter(at date: Date, coordinate: GeoCoordinate) -> SIMD4<Float> {
        let sun = Sun.position(at: date, coordinate: coordinate)
        let azimuth = sun.azimuth * .pi / 180, altitude = sun.altitude * .pi / 180
        let t = min(1, max(0, (sun.altitude + 6) / 12))
        let daylight = t * t * (3 - 2 * t)
        return SIMD4(Float(cos(altitude) * sin(azimuth)), Float(sin(altitude)), Float(-cos(altitude) * cos(azimuth)),
                     Float(daylight))
    }

    // MARK: - RealityKit

    private static let surfaceShader = CustomMaterial.SurfaceShader(named: "finderSurface",
                                                                    in: MapModel.device.makeDefaultLibrary()!)
    private static let skyShader = CustomMaterial.SurfaceShader(named: "finderSky",
                                                                in: MapModel.device.makeDefaultLibrary()!)

    /// A layer with the map's colours and its surface normals; the shader lights it (RealityKit's own lighting is
    /// off) and adds the haze.
    private static func makeEntity(_ terrain: MapTerrain, indices: [UInt32]) async throws -> ModelEntity {
        let size = terrain.textureSize
        let mesh = try await MapModel.makeMesh(terrain.mesh, indices: indices)
        let color = try await TextureResource(image: await MapModel.image(terrain.texture, width: size, height: size),
                                              options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
        // The normals must arrive as they are (no colour conversion), with smaller versions for far away.
        let normals = try await MapModel.rawTexture(terrain.normals, width: terrain.normalSize,
                                                    height: terrain.normalSize, mipmapped: true)
        var material = try CustomMaterial(surfaceShader: surfaceShader, lightingModel: .unlit)
        material.baseColor = .init(tint: .white, texture: .init(color))
        material.custom = .init(value: SIMD4(0, 1, 0, 1), texture: .init(normals))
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
