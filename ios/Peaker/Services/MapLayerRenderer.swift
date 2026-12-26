import Foundation
import Metal
import PeakerKit
import RealityKit

/// Draws a map layer's textures on the GPU (`MapLayer.metal`): the same pictures as `MapTerrain.build` makes on the
/// CPU, which stays as the fallback, for the finder and as what the tests compare with.
///
/// The CPU prepares what the GPU reads: the tiles' parts under the layer, which sample each row and column reads
/// (`LayerSampling`), the country of each pixel, and the distances to borders and rivers. Heights exist on the GPU
/// only. A layer is drawn strip by strip, so the map keeps being drawn in between, a build that is no longer
/// wanted stops soon, and the scratch buffers stay small.
final class MapLayerRenderer: Sendable {
    /// Compiled once, off the main thread; nil where the GPU can't (`MapModel` then draws on the CPU).
    static let shared = Task.detached(priority: .userInitiated) { try? MapLayerRenderer() }

    enum Failure: Error {
        case unavailable
        /// iOS refuses GPU work of an app in the background: to be tried again, not to be drawn on the CPU instead.
        case inBackground
    }

    /// A layer's finished textures: nobody writes to them any more, so any thread may have them.
    struct Textures: @unchecked Sendable {
        /// `MapTerrain.texture` as RealityKit loads it: in Display P3, with mipmaps.
        let color: any MTLTexture
        /// `MapTerrain.lines`, for a `full` layer.
        let lines: (any MTLTexture)?
    }

    /// What a layer's place alone decides, without its tiles: made while those are unpacked (`ground`).
    struct Ground: @unchecked Sendable {
        /// Pixels per side.
        let samples: Int
        /// The country of each pixel (`CountryOutlines.mask`).
        let countries: any MTLBuffer
        /// Distances to borders and rivers (`MapLines.writeDistances`), for a `full` layer.
        let distances: (any MTLBuffer)?
    }

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let relief, elevation, cover, color, smoothRows, lines: any MTLComputePipelineState

    /// Rows drawn per command buffer: a few milliseconds of GPU time at 4096 pixels a row.
    private static let stripRows = 512
    /// Rows the smoothing reads above and below.
    private static let margin = 4

    init(device: any MTLDevice = RealityResources.device) throws {
        guard let library = device.makeDefaultLibrary(), let queue = device.makeCommandQueue() else {
            throw Failure.unavailable
        }
        func pipeline(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw Failure.unavailable }
            return try device.makeComputePipelineState(function: function)
        }
        self.device = device
        self.queue = queue
        relief = try pipeline("layerRelief")
        elevation = try pipeline("layerElevation")
        cover = try pipeline("layerCover")
        color = try pipeline("layerColor")
        smoothRows = try pipeline("layerSmoothRows")
        lines = try pipeline("layerLines")
    }

    // MARK: - Drawing

    /// The countries and distances of a request's pixels. Throws `CancellationError` when the task is cancelled meanwhile.
    @concurrent
    func ground(_ request: MapTerrain.Request, quality: MapTerrain.Quality, packs: PackSnapshot,
                outlines: CountryOutlines, samples: Int? = nil) async throws -> Ground {
        let samples = samples ?? MapTerrain.textureSamples(request.level, quality)
        let layout = GridLayout(center: request.center, size: request.size, samples: samples)
        let interval = Signposts.begin("Map ground")
        defer { interval.end() }
        let mask = MapTerrain.countryMask(outlines, for: layout)
        try Task.checkCancellation()
        return Ground(samples: samples, countries: try buffer(mask),
                      distances: quality == .full
                          ? try await distances(request, packs: packs, outlines: outlines, mask: mask, layout: layout) : nil)
    }

    /// Draw a request's textures on its `ground`. Throws `CancellationError` when the task is cancelled meanwhile.
    @concurrent
    func draw(_ request: MapTerrain.Request, sources: MapTerrain.Sources, relief: WorldRelief,
              ground: Ground) async throws -> Textures {
        let samples = ground.samples
        let layout = GridLayout(center: request.center, size: request.size, samples: samples)
        let scene = try scene(request, sources: sources, relief: relief, countries: ground.countries, layout: layout)
        let color = try texture(samples, format: .rgba8Unorm_srgb, mipmapped: true)
        // The kernel writes encoded bytes: through a view that doesn't convert them.
        guard let bytes = color.makeTextureView(pixelFormat: .rgba8Unorm) else { throw Failure.unavailable }
        try await strips(scene) { encoder, parameters, scratch in
            encoder.setComputePipelineState(self.color)
            encoder.setBuffer(scene.stops, offset: 0, index: 1)
            encoder.setBuffer(scene.paint, offset: 0, index: 2)
            encoder.setTexture(bytes, index: 0)
            self.dispatch(encoder, self.color, width: samples, height: parameters.rows)
        }
        let commands = try commandBuffer()
        guard let blit = commands.makeBlitCommandEncoder() else { throw Failure.unavailable }
        blit.generateMipmaps(for: color)
        blit.endEncoding()
        try await run(commands)

        guard let distances = ground.distances else { return Textures(color: color, lines: nil) }
        let packed = try texture(samples, format: .rgba8Unorm, mipmapped: false)
        try await strips(scene) { encoder, parameters, scratch in
            encoder.setComputePipelineState(self.smoothRows)
            encoder.setBuffer(scratch.smooth, offset: 0, index: 9)
            self.dispatch(encoder, self.smoothRows, width: samples, height: Int(parameters.values.rowCount))
            encoder.setComputePipelineState(self.lines)
            encoder.setBuffer(distances, offset: 0, index: 1)
            encoder.setTexture(packed, index: 0)
            self.dispatch(encoder, self.lines, width: samples, height: parameters.rows)
        }
        return Textures(color: color, lines: packed)
    }

    /// Distances to borders and rivers, packed for `layerLines`.
    @concurrent
    private func distances(_ request: MapTerrain.Request, packs: PackSnapshot, outlines: CountryOutlines,
                           mask: [UInt16], layout: GridLayout) async throws -> any MTLBuffer {
        async let borders = Self.borders(outlines, mask: mask, layout: layout)
        let water = MapTerrain.waterways(request, tiles: MapTerrain.tileIDs(request), packs: packs, layout: layout)
        let borderDistance = await borders
        try Task.checkCancellation()
        let count = layout.width * layout.height * 2
        guard let buffer = device.makeBuffer(length: count, options: .storageModeShared) else { throw Failure.unavailable }
        MapLines.writeDistances(width: layout.width, height: layout.height, borderDistance: borderDistance, waterways: water,
                                into: UnsafeMutableBufferPointer(start: buffer.contents().bindMemory(to: UInt8.self, capacity: count),
                                                                 count: count))
        return buffer
    }

    @concurrent
    private static func borders(_ outlines: CountryOutlines, mask: [UInt16], layout: GridLayout) async -> [Float] {
        MapTerrain.borderDistance(outlines, mask: mask, for: layout)
    }

    // MARK: - What the GPU reads

    /// `LayerParameters` in `MapLayer.metal`.
    private struct Parameters {
        var width: UInt32
        var height: UInt32
        var firstRow: UInt32 = 0
        var rowCount: UInt32 = 0
        var outputRow: UInt32 = 0
        var stopCount: UInt32
        var hasCover: UInt32
        var cell: Float
        var exaggeration: Float
        var shading: Float
        var flatShade: Float
        var padding: Float = 0
        var water: SIMD4<Float>
        var coast: SIMD4<Float>
    }

    /// `TilePlace` in `MapLayer.metal`.
    private struct Place {
        var stride: UInt32
        var row: UInt32
        var column: UInt32
    }

    /// A tile's pixels, and where its part and its samples lie in the shared buffers (bytes).
    private struct Tile {
        var rows: Range<Int>
        var cols: Range<Int>
        var stride: Int
        var data: Int
        var rowSamples: Int
        var colSamples: Int
        var sampleSize: Int
    }

    /// A layer's sources in GPU buffers.
    private struct Scene {
        var parameters: Parameters
        var stops: any MTLBuffer
        var paint: any MTLBuffer
        var countries: any MTLBuffer
        var relief: any MTLBuffer
        var reliefStride: UInt32
        var reliefRows: any MTLBuffer
        var reliefCols: any MTLBuffer
        /// Elevation and land cover: the parts under the layer, one after another, and their samples.
        var elevation: (tiles: [Tile], data: any MTLBuffer, samples: any MTLBuffer)?
        var cover: (tiles: [Tile], data: any MTLBuffer, samples: any MTLBuffer)?
    }

    private func scene(_ request: MapTerrain.Request, sources: MapTerrain.Sources, relief: WorldRelief, countries: any MTLBuffer,
                       layout: GridLayout) throws -> Scene {
        let style = request.style.style
        let size = request.size, center = request.center, samples = layout.width
        let patch = LayerSampling.relief(relief, layout: layout)
        func color(_ c: (r: Float, g: Float, b: Float)) -> SIMD4<Float> { SIMD4(c.r, c.g, c.b, 1) }
        guard !style.tints.isEmpty else { throw Failure.unavailable }
        return Scene(
            parameters: Parameters(width: UInt32(samples), height: UInt32(samples), stopCount: UInt32(style.tints.count),
                                   hasCover: sources.covers.isEmpty ? 0 : 1, cell: Float(layout.cellSize),
                                   exaggeration: request.frame.exaggeration, shading: style.shading,
                                   flatShade: MapStyle.shade(dzdx: 0, dzdy: 0), water: color(style.water),
                                   coast: color(style.coast)),
            stops: try buffer(style.tints.map { SIMD4($0.height, $0.color.r, $0.color.g, $0.color.b) }),
            paint: try buffer(style.premultipliedPaint),
            countries: countries,
            relief: try buffer(patch.heights), reliefStride: UInt32(patch.width),
            reliefRows: try buffer(patch.rowSamples), reliefCols: try buffer(patch.colSamples),
            elevation: try tiles(LayerSampling.elevation(sources.tiles, center: center, size: size, samples: samples),
                                 tileCols: \.cols, values: \.heights),
            cover: try tiles(LayerSampling.landCover(sources.covers, center: center, size: size, samples: samples),
                             tileCols: \.cols, values: \.classes))
    }

    /// Copy the parts of the tiles that are read (not whole tiles: a 30 m tile is 26 MB).
    private func tiles<T, Sample, Value>(_ windows: [LayerSampling.Window<T, Sample>], tileCols: (T) -> Int,
                                         values: (T) -> [Value]) throws
        -> (tiles: [Tile], data: any MTLBuffer, samples: any MTLBuffer)? {
        guard !windows.isEmpty else { return nil }
        // Every part starts at a multiple of 4 bytes, as buffer offsets must.
        func aligned(_ n: Int) -> Int { (n + 3) & ~3 }
        let sampleSize = MemoryLayout<Sample>.stride, valueSize = MemoryLayout<Value>.stride
        var tiles: [Tile] = [], dataSize = 0, sampleCount = 0
        for w in windows {
            tiles.append(Tile(rows: w.rows, cols: w.cols, stride: w.tileCols.count, data: dataSize,
                              rowSamples: sampleCount * sampleSize, colSamples: (sampleCount + w.rows.count) * sampleSize,
                              sampleSize: sampleSize))
            dataSize = aligned(dataSize + w.tileRows.count * w.tileCols.count * valueSize)
            sampleCount += w.rows.count + w.cols.count
        }
        guard let data = device.makeBuffer(length: dataSize, options: .storageModeShared) else { throw Failure.unavailable }
        var samples: [Sample] = []
        samples.reserveCapacity(sampleCount)
        for (w, tile) in zip(windows, tiles) {
            samples += w.rowSamples
            samples += w.colSamples
            let cols = tileCols(w.tile)
            values(w.tile).withUnsafeBufferPointer { source in
                for (line, row) in w.tileRows.enumerated() {
                    (data.contents() + tile.data + line * tile.stride * valueSize)
                        .copyMemory(from: source.baseAddress! + row * cols + w.tileCols.lowerBound,
                                    byteCount: tile.stride * valueSize)
                }
            }
        }
        return (tiles, data, try buffer(samples))
    }

    private func buffer<T>(_ values: [T]) throws -> any MTLBuffer {
        guard let buffer = values.withUnsafeBytes({ bytes in
            bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
        }) else { throw Failure.unavailable }
        return buffer
    }

    private func texture(_ side: Int, format: MTLPixelFormat, mipmapped: Bool) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: side, height: side,
                                                                  mipmapped: mipmapped)
        descriptor.storageMode = .private
        descriptor.usage = mipmapped ? [.shaderRead, .shaderWrite, .renderTarget, .pixelFormatView] : [.shaderRead, .shaderWrite]
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw Failure.unavailable }
        return texture
    }

    // MARK: - Strips

    private struct Scratch {
        var heights: any MTLBuffer
        var known: any MTLBuffer
        var classes: any MTLBuffer
        var smooth: any MTLBuffer
    }

    /// A strip's parameters, and the rows it draws.
    private struct Strip {
        var values: Parameters
        var rows: Int
    }

    /// Strip by strip: its heights and classes, then what `draw` encodes. The next strip is on its way while one is drawn;
    /// they share the scratch buffers, which Metal keeps in order.
    private func strips(_ scene: Scene, draw: (any MTLComputeCommandEncoder, Strip, Scratch) -> Void) async throws {
        let width = Int(scene.parameters.width), height = Int(scene.parameters.height)
        let pixels = width * min(height, Self.stripRows + 2 * Self.margin)
        func scratch(_ size: Int) throws -> any MTLBuffer {
            guard let buffer = device.makeBuffer(length: size, options: .storageModePrivate) else { throw Failure.unavailable }
            return buffer
        }
        let buffers = Scratch(heights: try scratch(pixels * 4), known: try scratch(pixels), classes: try scratch(pixels),
                              smooth: try scratch(pixels * 4))
        var running: (any MTLCommandBuffer)?
        for start in stride(from: 0, to: height, by: Self.stripRows) {
            if Task.isCancelled {
                await running?.completed()
                throw CancellationError()
            }
            let end = min(height, start + Self.stripRows)
            let first = max(0, start - Self.margin), last = min(height, end + Self.margin)
            var strip = Strip(values: scene.parameters, rows: end - start)
            strip.values.firstRow = UInt32(first)
            strip.values.rowCount = UInt32(last - first)
            strip.values.outputRow = UInt32(start)
            let commands = try commandBuffer()
            guard let encoder = commands.makeComputeCommandEncoder() else { throw Failure.unavailable }
            encodeSources(scene, rows: first..<last, parameters: strip.values, scratch: buffers, into: encoder)
            draw(encoder, strip, buffers)
            encoder.endEncoding()
            commands.commit()
            if let running { try await finished(running) }
            running = commands
        }
        if let running { try await finished(running) }
    }

    /// The heights, `known` and classes of `rows` into the scratch buffers (left bound for what follows).
    private func encodeSources(_ scene: Scene, rows: Range<Int>, parameters: Parameters, scratch: Scratch,
                               into encoder: any MTLComputeCommandEncoder) {
        var parameters = parameters
        encoder.setBytes(&parameters, length: MemoryLayout<Parameters>.stride, index: 0)
        encoder.setBuffer(scene.countries, offset: 0, index: 5)
        encoder.setBuffer(scratch.heights, offset: 0, index: 6)
        encoder.setBuffer(scratch.known, offset: 0, index: 7)
        encoder.setBuffer(scratch.classes, offset: 0, index: 8)
        encoder.setComputePipelineState(relief)
        encoder.setBuffer(scene.relief, offset: 0, index: 1)
        encoder.setBuffer(scene.reliefRows, offset: 0, index: 2)
        encoder.setBuffer(scene.reliefCols, offset: 0, index: 3)
        var stride = scene.reliefStride
        encoder.setBytes(&stride, length: 4, index: 4)
        dispatch(encoder, relief, width: Int(parameters.width), height: rows.count)
        for (pipeline, source) in [(elevation, scene.elevation), (cover, scene.cover)] {
            guard let source else { continue }
            encoder.setComputePipelineState(pipeline)
            for tile in source.tiles where tile.rows.overlaps(rows) {
                let part = tile.rows.clamped(to: rows)
                encoder.setBuffer(source.data, offset: tile.data, index: 1)
                encoder.setBuffer(source.samples, offset: tile.rowSamples + (part.lowerBound - tile.rows.lowerBound) * tile.sampleSize,
                                  index: 2)
                encoder.setBuffer(source.samples, offset: tile.colSamples, index: 3)
                var place = Place(stride: UInt32(tile.stride), row: UInt32(part.lowerBound - rows.lowerBound),
                                  column: UInt32(tile.cols.lowerBound))
                encoder.setBytes(&place, length: MemoryLayout<Place>.stride, index: 4)
                dispatch(encoder, pipeline, width: tile.cols.count, height: part.count)
            }
        }
    }

    private func dispatch(_ encoder: any MTLComputeCommandEncoder, _ pipeline: any MTLComputePipelineState, width: Int,
                          height: Int) {
        let w = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: w, height: pipeline.maxTotalThreadsPerThreadgroup / w,
                                                               depth: 1))
    }

    private func commandBuffer() throws -> any MTLCommandBuffer {
        guard let commands = queue.makeCommandBuffer() else { throw Failure.unavailable }
        return commands
    }

    private func run(_ commands: any MTLCommandBuffer) async throws {
        commands.commit()
        try await finished(commands)
    }

    private func finished(_ commands: any MTLCommandBuffer) async throws {
        await commands.completed()
        guard commands.status == .error else { return }
        if (commands.error as? MTLCommandBufferError)?.code == .notPermitted { throw Failure.inBackground }
        throw commands.error ?? Failure.unavailable
    }
}
