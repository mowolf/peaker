import Foundation
import Metal
import PeakerKit
import RealityKit
import Testing
@testable import Peaker

/// The GPU must draw a map layer as the CPU does (`MapTerrain.drawPixels`), on made-up terrain at real places: the
/// app's own country outlines and world relief around it.
@MainActor
struct MapLayerRendererTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var level = MapTerrain.Level.detail
        var latitude: Double
        var longitude: Double
        var size = MapTerrain.detailSize
        var quality = MapTerrain.Quality.full
        /// Tiles left out (counted from the south-west one).
        var missing: @Sendable (Int) -> Bool = { _ in false }
        /// Samples per side of a tile.
        var samples: @Sendable (Int) -> Int = { $0 % 2 == 0 ? 1201 : 401 }
        var testDescription: String { name }
        init(_ name: String, _ latitude: Double, _ longitude: Double, level: MapTerrain.Level = .detail,
             size: Double = MapTerrain.detailSize, quality: MapTerrain.Quality = .full,
             missing: @escaping @Sendable (Int) -> Bool = { _ in false },
             samples: @escaping @Sendable (Int) -> Int = { $0 % 2 == 0 ? 1201 : 401 }) {
            self.name = name; self.latitude = latitude; self.longitude = longitude; self.level = level; self.size = size
            self.quality = quality; self.missing = missing; self.samples = samples
        }
    }

    nonisolated static let cases = [
        Case("Lake, borders, fine beside coarse tiles", 47.55, 9.6),
        Case("Sea and coast", 54.35, 11.0),
        Case("A hole in the data", 47.0, 11.0, missing: { $0 % 3 == 1 }),
        Case("No data at all", 45.0, 8.2, missing: { _ in true }),
        Case("South and west", -33.0, -70.0),
        Case("Regional", 47.4, 10.9, level: .regional, size: 1_000_000, missing: { $0 % 7 == 3 }, samples: { _ in 401 }),
        Case("Quick step", 47.4, 10.9, level: .regional, size: 160_000, quality: .quick, samples: { _ in 601 }),
    ]

    /// Smaller than the map's textures, as the CPU is slow in a debug build; still three strips on the GPU.
    nonisolated static let side = 1300

    @Test(arguments: cases)
    func drawsAsTheCPU(_ test: Case) async throws {
        let renderer = try #require(await MapLayerRenderer.shared.value, "no Metal kernels")
        let map = MapModel(tileLoader: TileLoader())
        let outlines = try #require(await map.loadOutlines()), relief = try #require(await map.loadRelief())
        let center = GeoCoordinate(latitude: test.latitude, longitude: test.longitude)
        let request = MapTerrain.Request(level: test.level, frame: MapFrame(center: center, exaggeration: 1.3), center: center,
                                         size: test.size, style: .alpine, packVersion: 0)
        let sources = await Self.sources(test, center: center)
        let packs = PackSnapshot(tileFiles: [:], tileFiles30: [:], peakDatabases: [])
        let expected = try #require(await Self.cpu(request, sources, test.quality, packs, outlines, relief))
        let ground = try await renderer.ground(request, quality: test.quality, packs: packs, outlines: outlines,
                                               samples: Self.side)
        let drawn = try await renderer.draw(request, sources: sources, relief: relief, ground: ground)

        // Colours, against the CPU's bytes in Display P3.
        let used = try await RealityResources.resource(drawn.color)
        let exact = Self.compare(Self.displayP3(expected.texture), try Self.bytes(of: used, level: 0), limit: 2)
        print("PICTURE \(test.name): \(exact.off) values more than 2 off, worst \(exact.worst)")
        #expect(exact.off <= expected.texture.count / 1000, "\(exact.off) values off, worst \(exact.worst)")

        // And against what RealityKit makes of the CPU's picture, with its mipmaps: that the conversion to P3 is its own. On
        // a device it compresses what it loads, with losses (up to ~15 of 255 on single pixels, none on average): there the
        // means of 16×16 pixels.
        let side = expected.size
        let loaded = try await MapModel.colorTexture(expected.texture, width: side, height: side)
        #expect(used.width == side && used.mipmapLevelCount == loaded.mipmapLevelCount)
        for level in [0, 1, 3] {
            let a = try Self.bytes(of: loaded, level: level), b = try Self.bytes(of: used, level: level)
            let width = side >> level
            let pixels = Self.compare(a, b, limit: 2)
            let means = Self.compare(Self.means(a, width: width), Self.means(b, width: width), limit: 2)
            print("PICTURE \(test.name) loaded, level \(level): \(pixels.off) off, worst \(pixels.worst); means \(means.off) off, worst \(means.worst)")
            #expect(means.off == 0, "level \(level): \(means.off) means off, worst \(means.worst)")
            #if targetEnvironment(simulator)
            #expect(pixels.off <= a.count / 1000, "level \(level): \(pixels.off) values off, worst \(pixels.worst)")
            #endif
        }

        guard test.quality == .full else { return #expect(drawn.lines == nil) }
        let lines = try Self.bytes(of: try await RealityResources.resource(try #require(drawn.lines)), level: 0)
        var height = 0, kind = 0, distance = 0
        for i in stride(from: 0, to: lines.count, by: 4) {
            let a = Int(expected.lines[i]) << 8 | Int(expected.lines[i + 1]), b = Int(lines[i]) << 8 | Int(lines[i + 1])
            if abs((a >> 2) - (b >> 2)) > 1 { height += 1 }
            if a & 3 != b & 3 { kind += 1 }
            if expected.lines[i + 2] != lines[i + 2] || expected.lines[i + 3] != lines[i + 3] { distance += 1 }
        }
        print("PICTURE \(test.name) lines: heights \(height), kinds \(kind), distances \(distance) differ")
        #expect(height == 0 && kind == 0 && distance == 0)
    }

    @Test func stopsWhenCancelled() async throws {
        let renderer = try #require(await MapLayerRenderer.shared.value, "no Metal kernels")
        let map = MapModel(tileLoader: TileLoader())
        let outlines = try #require(await map.loadOutlines()), relief = try #require(await map.loadRelief())
        let test = Self.cases[3], center = GeoCoordinate(latitude: test.latitude, longitude: test.longitude)
        let request = MapTerrain.Request(level: .detail, frame: MapFrame(center: center, exaggeration: 1.3), center: center,
                                         size: test.size, style: .alpine, packVersion: 0)
        let sources = await Self.sources(test, center: center)
        let packs = PackSnapshot(tileFiles: [:], tileFiles30: [:], peakDatabases: [])
        let ground = try await renderer.ground(request, quality: .full, packs: packs, outlines: outlines, samples: Self.side)
        let task = Task { try await renderer.draw(request, sources: sources, relief: relief, ground: ground) }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    // MARK: - Helpers

    /// How many values are more than `limit` apart, and the largest difference.
    private static func compare(_ a: [UInt8], _ b: [UInt8], limit: Int) -> (off: Int, worst: Int) {
        var off = 0, worst = 0
        for i in 0..<min(a.count, b.count) {
            let d = abs(Int(a[i]) - Int(b[i]))
            worst = max(worst, d)
            if d > limit { off += 1 }
        }
        return (a.count == b.count ? off : .max, worst)
    }

    /// The mean colour of every whole 16×16 pixels of a square picture.
    private static func means(_ pixels: [UInt8], width: Int) -> [UInt8] {
        let blocks = width / 16
        var sums = [Int](repeating: 0, count: blocks * blocks * 4)
        for row in 0..<blocks * 16 {
            for col in 0..<blocks * 16 {
                for k in 0..<4 { sums[(row / 16 * blocks + col / 16) * 4 + k] += Int(pixels[(row * width + col) * 4 + k]) }
            }
        }
        return sums.map { UInt8(($0 + 128) / 256) }
    }

    /// sRGB bytes as Display P3 bytes.
    private static func displayP3(_ pixels: [UInt8]) -> [UInt8] {
        let linear = (0..<256).map { v -> Double in
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        // The curve back, in fine steps: `pow` for every value is slow.
        let steps = 65_535.0
        let encoded = (0...65_535).map { v -> UInt8 in
            let c = Double(v) / steps
            return UInt8(((c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055) * 255).rounded())
        }
        func byte(_ v: Double) -> UInt8 { encoded[Int((min(max(v, 0), 1) * steps).rounded())] }
        var out = pixels
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = linear[Int(pixels[i])], g = linear[Int(pixels[i + 1])], b = linear[Int(pixels[i + 2])]
            out[i] = byte(0.8224620 * r + 0.1775380 * g)
            out[i + 1] = byte(0.0331942 * r + 0.9668058 * g)
            out[i + 2] = byte(0.0170826 * r + 0.0723974 * g + 0.9105199 * b)
        }
        return out
    }

    @concurrent
    private static func cpu(_ request: MapTerrain.Request, _ sources: MapTerrain.Sources, _ quality: MapTerrain.Quality,
                            _ packs: PackSnapshot, _ outlines: CountryOutlines, _ relief: WorldRelief) async -> MapTerrain.Pixels? {
        MapTerrain.drawPixels(request, sources: sources, quality: quality, packs: packs, outlines: outlines, relief: relief,
                              samples: side)
    }

    /// Mountains up to 4,500 m with steep sides, plains and sea between them; land cover in patches of every class (water
    /// on slopes too), missing on some tiles.
    @concurrent
    private static func sources(_ test: Case, center: GeoCoordinate) async -> MapTerrain.Sources {
        let ids = TileID.covering(center: center, radius: test.size * 0.75).sorted()
        var tiles: [TileID: ElevationTile] = [:], covers: [TileID: LandCoverTile] = [:]
        for (index, id) in ids.enumerated() where !test.missing(index) {
            let n = test.samples(index)
            // Sums of waves along each axis, so millions of samples are made quickly.
            func waves(_ start: Double, _ sign: Double) -> [Float] {
                (0..<n).map { i in
                    let x = start + sign * Double(i) / Double(n - 1)
                    return Float(sin(x * 23) + 0.5 * sin(x * 71 + 1) + 0.2 * sin(x * 613 + 2) + 0.05 * sin(x * 2900))
                }
            }
            let a = waves(Double(id.lat + 1), -1), b = waves(Double(id.lon), 1)
            var heights = [Int16](repeating: 0, count: n * n)
            heights.withUnsafeMutableBufferPointer { out in
                for r in 0..<n { for c in 0..<n { out[r * n + c] = Int16(max(0, 1300 + 1000 * a[r] * b[c] + 500 * (a[r] + b[c]))) } }
            }
            tiles[id] = ElevationTile(id: id, rows: n, cols: n, heights: heights)
            guard index % 5 != 4 else { continue }
            let cells = n / 4
            covers[id] = LandCoverTile(id: id, rows: cells, cols: cells, classes: (0..<cells * cells).map {
                UInt8(($0 / cells / 9 * 7 + $0 % cells / 11 * 5) % 12)
            })
        }
        return MapTerrain.Sources(tiles: TileTable(tiles), peaks: [], covers: TileTable(covers), ids: ids)
    }

    /// A texture's bytes, as they are.
    private static func bytes(of resource: TextureResource, level: Int) throws -> [UInt8] {
        let device = RealityResources.device
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: resource.pixelFormat, width: resource.width,
                                                                  height: resource.height, mipmapped: resource.mipmapLevelCount > 1)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        try resource.copy(to: texture)
        let w = max(1, resource.width >> level), h = max(1, resource.height >> level)
        let buffer = try #require(device.makeBuffer(length: w * h * 4, options: .storageModeShared))
        let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: level, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return Array(UnsafeBufferPointer(start: buffer.contents().bindMemory(to: UInt8.self, capacity: w * h * 4), count: w * h * 4))
    }
}
