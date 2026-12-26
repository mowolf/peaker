import CoreGraphics
import Foundation
import Metal
import PeakerKit
import RealityKit

/// RealityKit resources from the terrain data: meshes, images, raw GPU textures. Shared by the map
/// (`MapModel`) and the peak finder's 3D terrain (`FinderScene`).
///
/// The uploads take tens of MB per layer. The copies and conversions that don't need RealityKit run off the
/// main actor (`@concurrent`), so the view keeps moving smoothly while a new layer arrives.
@MainActor
enum RealityResources {
    static func makeMesh(_ mesh: TerrainMesh, indices: [UInt32]) async throws -> MeshResource {
        let descriptor = await meshDescriptor(mesh, indices: indices)
        return try await MeshResource(from: [descriptor])
    }

    @concurrent
    private static func meshDescriptor(_ mesh: TerrainMesh, indices: [UInt32]) async -> sending MeshDescriptor {
        var descriptor = MeshDescriptor(name: "terrain")
        descriptor.positions = MeshBuffers.Positions(mesh.positions)
        descriptor.normals = MeshBuffers.Normals(mesh.normals)
        // RealityKit's texture coordinates start at the bottom; the texture's first row is the north edge.
        descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(mesh.uvs.map { SIMD2($0.x, 1 - $0.y) })
        descriptor.primitives = .triangles(indices)
        return descriptor
    }

    /// Every device that runs the app has Metal (iOS 27; RealityKit needs it anyway). Thread-safe (Metal devices
    /// are), used off the main actor to stage uploads.
    nonisolated static let device: MTLDevice = MTLCreateSystemDefaultDevice()!

    /// A finished GPU texture (`MapLayerRenderer`), used as it is.
    static func resource(_ texture: any MTLTexture) async throws -> TextureResource {
        try await TextureResource(from: LowLevelTexture(deviceResource: LowLevelDeviceResource(texture: texture)))
    }

    /// RGBA bytes copied as they are into a GPU texture (`.rgba8Unorm`), bypassing the image pipeline.
    /// `mipmapped`: with smaller versions down to 1×1 (each pixel the mean of four), for data that is filtered when
    /// sampled (the peak finder's surface normals), so far-away terrain doesn't shimmer.
    static func rawTexture(_ pixels: [UInt8], width: Int, height: Int, mipmapped: Bool = false) async throws
        -> TextureResource {
        let chain = mipmapped ? await mipChain(pixels, width: width, height: height)
            : MipChain(bytes: pixels, levels: [.init(offset: 0, width: width, height: height)])
        var descriptor = LowLevelTexture.Descriptor()
        descriptor.textureType = .type2D
        descriptor.pixelFormat = .rgba8Unorm
        descriptor.width = width
        descriptor.height = height
        descriptor.depth = 1
        descriptor.mipmapLevelCount = chain.levels.count
        descriptor.textureUsage = [.shaderRead]
        let texture = try LowLevelTexture(descriptor: descriptor)
        guard let buffer = await stagingBuffer(chain.bytes), let commands = commandQueue.makeCommandBuffer()
        else { throw CocoaError(.coderInvalidValue) }
        let target = texture.replace(using: commands)
        guard let blit = commands.makeBlitCommandEncoder() else { throw CocoaError(.coderInvalidValue) }
        for (index, level) in chain.levels.enumerated() {
            blit.copy(from: buffer, sourceOffset: level.offset, sourceBytesPerRow: level.width * 4,
                      sourceBytesPerImage: level.width * level.height * 4,
                      sourceSize: MTLSize(width: level.width, height: level.height, depth: 1), to: target,
                      destinationSlice: 0, destinationLevel: index, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        }
        blit.endEncoding()
        commands.commit()
        return try await TextureResource(from: texture)
    }

    /// Halve the image again and again down to 1×1, each pixel the mean of the four below it.
    @concurrent
    private static func mipChain(_ pixels: [UInt8], width: Int, height: Int) async -> MipChain {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(pixels.count / 3 * 4 + 64)  // all levels together: a third more
        bytes += pixels
        var levels = [MipChain.Level(offset: 0, width: width, height: height)]
        var previous = pixels, w = width, h = height
        while w > 1 || h > 1 {
            let nw = max(1, w / 2), nh = max(1, h / 2)
            var next = [UInt8](repeating: 0, count: nw * nh * 4)
            previous.withUnsafeBufferPointer { src in
                next.withUnsafeMutableBufferPointer { dst in
                    for r in 0..<nh {
                        let r0 = min(2 * r, h - 1) * w, r1 = min(2 * r + 1, h - 1) * w
                        for c in 0..<nw {
                            let c0 = min(2 * c, w - 1), c1 = min(2 * c + 1, w - 1)
                            for k in 0..<4 {
                                let sum = Int(src[(r0 + c0) * 4 + k]) + Int(src[(r0 + c1) * 4 + k])
                                    + Int(src[(r1 + c0) * 4 + k]) + Int(src[(r1 + c1) * 4 + k])
                                dst[(r * nw + c) * 4 + k] = UInt8((sum + 2) / 4)
                            }
                        }
                    }
                }
            }
            levels.append(.init(offset: bytes.count, width: nw, height: nh))
            bytes += next
            previous = next
            w = nw
            h = nh
        }
        return MipChain(bytes: bytes, levels: levels)
    }

    private static let commandQueue: MTLCommandQueue = device.makeCommandQueue()!

    /// The pixels copied into a GPU buffer, off the main actor.
    @concurrent
    private static func stagingBuffer(_ pixels: [UInt8]) async -> sending MTLBuffer? {
        pixels.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
    }

    /// The pixels as an image for `TextureResource`, made (and copied) off the main actor.
    @concurrent
    static func image(_ pixels: [UInt8], width: Int, height: Int) async throws -> sending CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw CocoaError(.coderInvalidValue) }
        return image
    }
}

/// RGBA pixels and their smaller versions, one after another (`RealityResources.rawTexture`).
struct MipChain: Sendable {
    struct Level: Sendable {
        var offset: Int
        var width: Int
        var height: Int
    }
    var bytes: [UInt8]
    var levels: [Level]
}

/// Camera placement for a scene (the flat map, the globe, the peak finder's 3D terrain).
struct SceneCamera: Equatable {
    var eye: SIMD3<Float>
    var target: SIMD3<Float>
    var up: SIMD3<Float>
    var fieldOfView: Float
    var near: Float
    var far: Float
}
