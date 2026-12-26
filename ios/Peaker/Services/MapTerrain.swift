import Foundation
import PeakerKit

/// One layer of the map: a square of terrain with its style texture (coloured by height and, where downloaded, by
/// land cover: forest, rock, glaciers, …), the heights behind both (for label visibility) and the peaks on it.
/// Built off the main thread; the RealityKit model is made on the main actor.
///
/// Two levels share one scene frame:
/// - `detail`: 120 km around the view from the full-resolution tiles (30 m in the middle where downloaded);
/// - `regional`: 160–2,000 km, from the 90 m tiles up to 320 km and from smaller versions of them beyond, with
///   the world around the downloaded data: countries without data in black, sea, lakes, borders.
///
/// The peak finder's terrain view (`FinderScene`) adds `near`: 30 km around the viewer, for the slopes close by that
/// fill much of its picture. Its mesh is finest where the viewer stands (`FocusedGrid`). The map never shows it.
struct MapTerrain: Sendable {
    /// Finest first.
    enum Level: Sendable, CaseIterable { case near, detail, regional }

    /// Changes with every build, so the scene knows when to swap its model.
    let id = UUID()
    let level: Level
    let frame: MapFrame
    let center: GeoCoordinate
    /// Side of the square (metres).
    let size: Double
    let grid: HeightGrid
    /// The heights `mesh` is made of, for the `near` layer (elsewhere it is made of `grid`).
    var focused: FocusedGrid?
    let mesh: TerrainMesh
    /// Style colours without contours and borders: the GPU draws those sharp from `lines` (`MapSurface.metal`).
    /// Emptied once the RealityKit model is made (tens of MB).
    var texture: [UInt8]
    /// `MapLines.texture` for the same pixels; emptied like `texture`.
    var lines: [UInt8]
    let textureSize: Int
    /// Surface normals for lighting by the real sun (`HeightGrid.normalTexture`, RGBA, `normalSize` per side): the
    /// peak finder's terrain, whose `texture` then has no hill shading. Empty for the map; emptied like `texture`.
    var normals: [UInt8] = []
    var normalSize = 0
    /// Most important first.
    let peaks: [PeakInfo]
    let style: MapStyleChoice
    let packVersion: Int
    /// Some downloaded terrain lies in the square.
    let hasData: Bool
    let quality: Quality

    struct Request: Equatable, Sendable {
        var level: Level
        var frame: MapFrame
        var center: GeoCoordinate
        var size: Double
        var style: MapStyleChoice
        var packVersion: Int
    }

    /// Side of the detailed layer: large enough that zoomed out to ~200 km the middle of the view stays detailed
    /// (30 m tiles only in its middle: up to 6 high-detail tiles fit in memory, see `TileLoader`).
    static let detailSize = 120_000.0

    /// Side of the peak finder's `near` layer.
    static let nearSize = 30_000.0
    /// Its mesh: vertices per side, and metres between them at the viewer (~12 m at 1 km, ~150 m at the edge).
    static let nearMeshSamples = 801
    static let nearInnerCell = 2.5

    /// Up to this size (metres) the regional layer uses the full 90 m tiles.
    static let fullResolutionSize = 320_000.0

    /// How finely a layer is drawn. A layer is shown in steps, each replacing the one before, so the map never
    /// waits for the slowest one:
    /// - `preview`: the very first paint, from the small cached overview tiles, without labels or lines;
    /// - `quick`: from the same tiles as `full` (loaded once), a ~1,000² texture without lines, in a fraction of
    ///   the time: shown first when the view has moved off the layer it has;
    /// - `full`: the sharp texture, with contours, rivers and borders drawn by the GPU.
    enum Quality: Sendable { case preview, quick, full }

    /// Height samples per side, one per mesh vertex (but see `nearMeshSamples`).
    static func meshSamples(_ level: Level, _ quality: Quality) -> Int {
        switch quality {
        case .preview: 97
        case .quick: 257
        case .full: level == .detail ? 961 : 641  // detail: ~125 m apart; near: ~47 m
        }
    }

    /// Texture pixels per side. Detail: ~30 m per pixel, the shading shows the 30 m tiles.
    static func textureSamples(_ level: Level, _ quality: Quality) -> Int {
        switch quality {
        case .preview: 384
        case .quick: 1024
        case .full: level == .near ? 2048 : level == .detail ? 4096 : 3072  // near: ~15 m per pixel
        }
    }

    /// What a layer is drawn from, loaded once per request and shared by its quick and full builds.
    struct Sources: Sendable {
        let tiles: TileTable<ElevationTile>
        /// For the labels, most important first.
        let peaks: [PeakInfo]
        let covers: TileTable<LandCoverTile>
        let ids: [TileID]
    }

    /// The tiles a request reads.
    static func tileIDs(_ request: Request) -> [TileID] {
        TileID.covering(center: request.center, radius: request.size * 0.75)
    }

    /// Load (or take from the caches) the tiles, land cover and peaks for a request. `preview`: the small overview
    /// tiles only (the first paint).
    // Swift 6.2: run CPU work on the concurrent executor, inheriting cancellation
    // from the caller rather than creating detached builds.
    @concurrent
    static func sources(_ request: Request, packs: PackSnapshot, loader: TileLoader, overview: OverviewTiles,
                        landCover: LandCoverLoader, preview: Bool = false) async -> Sources? {
        if preview {
            return await loadSources(request, packs: packs, loader: loader, overview: overview, landCover: landCover,
                                     preview: true)
        }
        return await Signposts.measure(request.level == .regional ? "Map sources: regional" : "Map sources: detail") {
            await loadSources(request, packs: packs, loader: loader, overview: overview, landCover: landCover,
                              preview: false)
        }
    }

    @concurrent
    private static func loadSources(_ request: Request, packs: PackSnapshot, loader: TileLoader, overview: OverviewTiles,
                                    landCover: LandCoverLoader, preview: Bool) async -> Sources? {
        let center = request.center
        let ids = tileIDs(request)
        let boxes = GeoBox.covering(ids, margin: TileLoader.summitMargin)
        let tiles: [TileID: ElevationTile]
        let peaks: [PeakInfo]
        if preview {
            return Sources(tiles: TileTable(await overview.tiles(ids, files: packs.tileFiles, step: 6)), peaks: [],
                           covers: TileTable([:]), ids: ids)
        }
        // Land cover cells as large as a full texture pixel at most (~93 m cells; merged for large squares). Read while
        // the elevation tiles are decoded.
        let pixel = request.size / Double(textureSamples(request.level, .full))
        async let loadedCovers = Signposts.measure(
            request.level == .regional ? "Map land cover: regional" : "Map land cover: detail") {
            await landCover.tiles(ids, files: packs.landCoverFiles, files30: packs.landCoverFiles30,
                                  highDetail: request.level != .regional, step: max(1, Int(pixel / 93)))
        }
        let elevation = Signposts.begin(request.level == .regional ? "Map elevation: regional" : "Map elevation: detail")
        switch request.level {
        case .near, .detail:
            peaks = PeakDatabase.peaks(in: packs.peakDatabases, boxes: boxes)
            // 30 m tiles in the middle (at most a handful fit in memory), 90 m around them.
            let near = Set(TileID.covering(center: center, radius: Self.detailSize * 0.3))
            tiles = await loader.tiles(ids, near: near, files: packs.tileFiles, files30: packs.tileFiles30,
                                       peaks: peaks, version: request.packVersion)
        case .regional where request.size <= Self.fullResolutionSize:
            // All peaks for the summit heights burned into the tiles; labels use the important ones.
            let all = PeakDatabase.peaks(in: packs.peakDatabases, boxes: boxes)
            tiles = await loader.tiles(ids, near: [], files: packs.tileFiles, files30: packs.tileFiles30,
                                       peaks: all, version: request.packVersion)
            peaks = Array(all.sorted { $0.importance > $1.importance }.prefix(1500))
        case .regional:
            // Larger squares from smaller versions of the 90 m tiles, matched to what a texture pixel covers
            // (~270 m up to 800 km, ~540 m beyond): the full tiles of such an area would not fit in memory.
            peaks = PeakDatabase.peaks(in: packs.peakDatabases, boxes: boxes, limit: 1500)
            tiles = await overview.tiles(ids, files: packs.tileFiles, step: request.size <= 800_000 ? 3 : 6)
        }
        elevation.end()
        if Task.isCancelled { return nil }
        let covers = await loadedCovers
        if Task.isCancelled { return nil }
        return Sources(tiles: TileTable(tiles), peaks: peaks, covers: TileTable(covers), ids: ids)
    }

    /// Load what a request needs into the caches without building anything: ahead of the view while it moves,
    /// so the build there finds its tiles decoded.
    @concurrent
    static func prefetch(_ request: Request, packs: PackSnapshot, loader: TileLoader, overview: OverviewTiles,
                         landCover: LandCoverLoader) async {
        _ = await sources(request, packs: packs, loader: loader, overview: overview, landCover: landCover)
    }

    /// - Parameters:
    ///   - lines: make the line data (contours, rivers, borders) for a `full` layer; the peak finder's terrain
    ///     draws none.
    ///   - normals: leave the hill shading out of the texture and make `normals` instead, at half its resolution,
    ///     for the GPU to light the terrain from the sun's real direction (the peak finder's terrain).
    ///   - pixels: false leaves `texture` and `lines` empty: `MapLayerRenderer` draws them.
    @concurrent
    static func build(_ request: Request, sources: Sources, quality: Quality, packs: PackSnapshot,
                      outlines: CountryOutlines?, relief: WorldRelief?, lines withLines: Bool = true,
                      normals withNormals: Bool = false, pixels withPixels: Bool = true) async -> MapTerrain? {
        let center = request.center
        let meshSamples = Self.meshSamples(request.level, quality)
        let preview = quality == .preview
        if Task.isCancelled { return nil }
        // Heights from the downloaded tiles; elsewhere (NaN) from the world relief below. Sampled on all cores
        // (`HeightGrid.sample`), the tiles read in place.
        var (grid, focused) = sources.tiles.withLookup { tiles in
            let heightAt: (Double, Double) -> Float? = { lat, lon in
                tiles.withTile(latitude: lat, longitude: lon) { $0.height(latitude: lat, longitude: lon) }
            }
            let focused = request.level != .near ? nil
                : FocusedGrid.sample(center: center, size: request.size, samples: Self.nearMeshSamples,
                                     innerCell: Self.nearInnerCell) { lat, lon in
                    heightAt(lat, lon) ?? relief?.height(latitude: lat, longitude: lon)
                }
            return (HeightGrid.sample(center: center, size: request.size, samples: meshSamples, heightAt: heightAt), focused)
        }
        if let relief { _ = grid.fillMissing { relief.height(latitude: $0, longitude: $1) } }
        if Task.isCancelled { return nil }
        var pixels = Pixels(size: Self.textureSamples(request.level, quality))
        if withPixels {
            guard let drawn = drawPixels(request, sources: sources, quality: quality, packs: packs, outlines: outlines,
                                         relief: relief, lines: withLines, normals: withNormals) else { return nil }
            pixels = drawn
        }
        // The regional layer lies a little under the detailed one, so the two never flicker where they overlap.
        let lowered: Float = request.level == .regional ? 0.04 * request.frame.exaggeration : 0
        let half = request.size / 2
        let inside = preview ? [] : sources.peaks.filter { p in
            let n = (p.coordinate.latitude - center.latitude) * 111_320
            let e = (p.coordinate.longitude - center.longitude) * 111_320 * cos(center.latitude * .pi / 180)
            return abs(n) < half && abs(e) < half
        }
        let mesh = focused.map { TerrainMesh(grid: $0, frame: request.frame) }
            ?? TerrainMesh(grid: grid, frame: request.frame, lowered: lowered)
        return MapTerrain(level: request.level, frame: request.frame, center: center, size: request.size, grid: grid,
                          focused: focused, mesh: mesh, texture: pixels.texture, lines: pixels.lines,
                          textureSize: pixels.size, normals: pixels.normals, normalSize: pixels.normalSize,
                          peaks: inside.sorted { $0.importance > $1.importance },
                          style: request.style, packVersion: request.packVersion, hasData: !sources.tiles.isEmpty,
                          quality: quality)
    }

    /// A layer's textures as bytes.
    struct Pixels: Sendable {
        /// Pixels per side of `texture` and `lines`.
        var size: Int
        var texture: [UInt8] = []
        var lines: [UInt8] = []
        var normals: [UInt8] = []
        var normalSize = 0
    }

    /// A layer's textures, drawn on the CPU. `MapLayerRenderer` draws the same on the GPU (without normals); nil when
    /// cancelled.
    /// - Parameter samples: pixels per side (the tests draw smaller pictures).
    static func drawPixels(_ request: Request, sources: Sources, quality: Quality, packs: PackSnapshot,
                           outlines: CountryOutlines?, relief: WorldRelief?, lines withLines: Bool = true,
                           normals withNormals: Bool = false, samples: Int? = nil) -> Pixels? {
        let center = request.center, textureSamples = samples ?? Self.textureSamples(request.level, quality)
        let heightsInterval = Signposts.begin("Map draw: heights")
        var textureGrid = sources.tiles.withLookup { tiles in
            HeightGrid.sample(center: center, size: request.size, samples: textureSamples) { lat, lon in
                tiles.withTile(latitude: lat, longitude: lon) { tile in
                    // The finder's terrain is lit from the side, where bilinear heights show every 90 m cell as a facet:
                    // its texture (and normals) from a smooth spline through the same samples.
                    withNormals ? tile.smoothHeight(latitude: lat, longitude: lon) : tile.height(latitude: lat, longitude: lon)
                }
            }
        }
        // Beyond the downloaded tiles: the shipped world relief (~5 km), drawn in grey.
        let known = relief.map { relief in textureGrid.fillMissing { relief.height(latitude: $0, longitude: $1) } }
        heightsInterval.end()
        if Task.isCancelled { return nil }
        let colourInterval = Signposts.begin("Map draw: colour")
        let cover = sources.covers.isEmpty ? nil : sources.covers.withLookup { covers in
            HeightGrid.sampleClasses(center: center, size: request.size, samples: textureSamples) { lat, lon in
                covers.withTile(latitude: lat, longitude: lon) { tile in
                    // The finder's terrain, seen from the ground: class borders that wander instead of square cells.
                    withNormals ? tile.organicValue(latitude: lat, longitude: lon)
                        : tile.value(latitude: lat, longitude: lon)
                } ?? 0
            }
        }
        if Task.isCancelled { return nil }
        let mask = outlines.map { countryMask($0, for: textureGrid.layout) }
        if let known, let mask { textureGrid.alignCoasts(known: known, countries: mask) }
        var style = request.style.style
        if withNormals { style.shading = 0 }  // lit on the GPU instead
        var texture = mask.map {
            style.render(textureGrid, countries: $0, cover: cover, exaggeration: request.frame.exaggeration, lines: false)
        } ?? style.render(textureGrid, cover: cover, exaggeration: request.frame.exaggeration, lines: false)
        if let known { style.grayOut(&texture, grid: textureGrid, known: known, countries: mask) }
        colourInterval.end()
        if Task.isCancelled { return nil }
        // Line data only for the full layer: the quick steps are shown for moments.
        var lines: [UInt8] = []
        if quality == .full && withLines {
            let linesInterval = Signposts.begin("Map draw: lines")
            defer { linesInterval.end() }
            let borders = outlines.flatMap { o in mask.map { borderDistance(o, mask: $0, for: textureGrid.layout) } }
            let water = waterways(request, tiles: sources.ids, packs: packs, layout: textureGrid.layout)
            if Task.isCancelled { return nil }
            lines = MapLines.texture(textureGrid, known: known, countries: mask, borderDistance: borders,
                                     waterways: water)
        }
        // Normals at half the texture's resolution: sharp enough for the slopes' detail. (Blurring the colours and
        // smoothing the slopes to hide the data's squares made the whole terrain look soft.)
        let normals = withNormals ? textureGrid.normalTexture(step: 2) : nil
        if Task.isCancelled { return nil }
        return Pixels(size: textureSamples, texture: texture, lines: lines, normals: normals?.pixels ?? [],
                      normalSize: normals?.width ?? 0)
    }

    /// Country of each texture pixel (see `CountryOutlines.mask`).
    static func countryMask(_ outlines: CountryOutlines, for grid: GridLayout) -> [UInt16] {
        let nw = grid.coordinate(row: 0, col: 0)
        let se = grid.coordinate(row: Double(grid.height - 1), col: Double(grid.width - 1))
        return outlines.mask(width: grid.width, height: grid.height,
                             bounds: (west: nw.longitude, south: se.latitude, east: se.longitude, north: nw.latitude)) { lon, lat in
            let p = grid.position(of: GeoCoordinate(latitude: lat, longitude: lon))
            return (p.col + 0.5, p.row + 0.5)
        }
    }

    /// Distance of each texture pixel to the nearest border between countries (see `MapLines`).
    static func borderDistance(_ outlines: CountryOutlines, mask: [UInt16], for grid: GridLayout) -> [Float] {
        let nw = grid.coordinate(row: 0, col: 0)
        let se = grid.coordinate(row: Double(grid.height - 1), col: Double(grid.width - 1))
        return outlines.borderDistance(width: grid.width, height: grid.height,
                                       bounds: (west: nw.longitude, south: se.latitude, east: se.longitude, north: nw.latitude),
                                       mask: mask, limit: MapLines.borderLimit) { lon, lat in
            let p = grid.position(of: GeoCoordinate(latitude: lat, longitude: lon))
            return (p.col + 0.5, p.row + 0.5)
        }
    }

    /// Distance of each texture pixel to the nearest river or stream (see `MapLines`).
    static func waterDistance(_ lines: [Waterway], for grid: GridLayout) -> (distance: [Float], stream: [Bool]) {
        Waterway.distance(lines, width: grid.width, height: grid.height, limit: MapLines.waterLimit) { lon, lat in
            let p = grid.position(of: GeoCoordinate(latitude: lat, longitude: lon))
            return (p.col + 0.5, p.row + 0.5)
        }
    }

    /// The rivers of a layer's texture as distances; nil without any.
    static func waterways(_ request: Request, tiles: [TileID], packs: PackSnapshot, layout: GridLayout)
        -> (distance: [Float], stream: [Bool])? {
        // Small streams fade out when the screen pixel is larger than the texture can represent.
        let pixel = request.size / Double(layout.width)
        let lines = PeakDatabase.waterways(in: packs.peakDatabases, tiles: tiles,
                                           kinds: pixel <= 60 ? [.river, .stream] : [.river])
        return Task.isCancelled || lines.isEmpty ? nil : waterDistance(lines, for: layout)
    }

    /// Scene position of a peak's summit.
    func point(of peak: PeakInfo) -> SIMD3<Float> {
        if let elevation = peak.elevation { return frame.point(peak.coordinate, height: elevation) }
        var p = frame.point(peak.coordinate, height: 0)
        p.y = groundHeight(x: p.x, z: p.z) ?? 0
        return p
    }

    /// Ground height (scene units) under a scene position; nil outside this layer.
    func groundHeight(x: Float, z: Float) -> Float? {
        grid.sceneHeight(x: x, z: z, frame: frame)
    }

    /// Scene rectangle (x, z) the layer covers, slightly inset: the hole the detailed layer cuts into the regional one.
    var sceneRect: (minX: Float, minZ: Float, maxX: Float, maxZ: Float) {
        grid.sceneRect(frame: frame, inset: 0.3)
    }

    /// Distance (km) from the layer's centre to a scene position, as a fraction of its side.
    func offCentre(_ target: SIMD3<Float>) -> Float {
        let c = frame.point(center, height: 0)
        return max(abs(target.x - c.x), abs(target.z - c.z)) / Float(size / 1000)
    }
}

/// The equirectangular world image for the globe: every downloaded tile painted from its overview tile and its
/// land cover, the rest of the world from the shipped world relief in grey (sea, lakes and borders from the
/// country outlines).
enum WorldImage {
    static let width = 4096
    static let startupWidth = 512

    @concurrent
    static func startup(style: MapStyleChoice, outlines: CountryOutlines) async -> [UInt8] {
        let count = startupWidth * (startupWidth / 2)
        // The outline mask drops the ocean to sea level; unshaded land is grey.
        return style.style.renderWorld(width: startupWidth, outlines: outlines,
                                       heights: Array(repeating: 1, count: count),
                                       known: Array(repeating: false, count: count))
    }

    /// Land cover cells (~93 m) merged per globe pixel (~11 per degree): 1200 / 100 = 12 per tile.
    static let landCoverStep = 100

    // Swift 6.2: run CPU work on the concurrent executor, inheriting cancellation
    // from the caller rather than creating detached builds.
    @concurrent
    static func build(style: MapStyleChoice, packs: PackSnapshot, overview: OverviewTiles,
                      landCover: LandCoverLoader, outlines: CountryOutlines?, relief: WorldRelief?) async -> [UInt8]? {
        let w = width, h = width / 2
        var heights = [Float](repeating: .nan, count: w * h)
        var known = [Bool](repeating: false, count: w * h)
        var cover = [UInt8](repeating: 0, count: w * h)
        var hasCover = false
        let ids = Array(packs.tileFiles.keys)
        // In batches, so a world of downloads doesn't have to sit in memory at once.
        for start in stride(from: 0, to: ids.count, by: 200) {
            if Task.isCancelled { return nil }
            let batch = Array(ids[start..<min(ids.count, start + 200)])
            let covers = await landCover.tiles(batch, files: packs.landCoverFiles, files30: [:], highDetail: false,
                                               step: landCoverStep)
            hasCover = hasCover || !covers.isEmpty
            for (id, tile) in await overview.tiles(batch, files: packs.tileFiles, step: OverviewTiles.globeStep) {
                let coverTile = covers[id]
                let c0 = Int((Double(id.lon) + 180) / 360 * Double(w)), c1 = Int((Double(id.lon + 1) + 180) / 360 * Double(w))
                let r0 = Int((90 - Double(id.lat + 1)) / 180 * Double(h)), r1 = Int((90 - Double(id.lat)) / 180 * Double(h))
                for r in max(0, r0)..<min(h, r1) {
                    let lat = 90 - (Double(r) + 0.5) / Double(h) * 180
                    for c in max(0, c0)..<min(w, c1) {
                        let lon = (Double(c) + 0.5) / Double(w) * 360 - 180
                        heights[r * w + c] = tile.height(latitude: lat, longitude: lon)
                        known[r * w + c] = !heights[r * w + c].isNaN
                        if let coverTile { cover[r * w + c] = coverTile.value(latitude: lat, longitude: lon) }
                    }
                }
            }
        }
        if Task.isCancelled { return nil }
        guard let relief else {
            return style.style.renderWorld(width: w, outlines: outlines, heights: heights, cover: hasCover ? cover : nil)
        }
        for r in 0..<h {
            let lat = 90 - (Double(r) + 0.5) / Double(h) * 180
            for c in 0..<w where !known[r * w + c] {
                heights[r * w + c] = relief.height(latitude: lat, longitude: (Double(c) + 0.5) / Double(w) * 360 - 180)
            }
        }
        return style.style.renderWorld(width: w, outlines: outlines, heights: heights, cover: hasCover ? cover : nil,
                                       known: known)
    }
}
