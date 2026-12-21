import Metal
import RealityKit
import SwiftUI
import UIKit

/// The peak finder's 3D terrain on screen (`FinderScene`): a RealityKit view following the finder's camera, with
/// outlines drawn where the depth jumps (`FinderEdges`). Updated with every move of the phone, so an update only
/// moves the camera: the lens and the models are touched only when they change.
struct FinderSceneView: UIViewRepresentable {
    let camera: SceneCamera
    let entities: [ModelEntity]

    @MainActor
    final class Coordinator {
        let anchor = AnchorEntity(world: .zero)
        let cameraEntity = PerspectiveCamera()
        var shown: [ModelEntity] = []
        var lens: SIMD3<Float>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableGroundingShadows,
                              .disablePersonOcclusion, .disableFaceMesh, .disableAREnvironmentLighting]
        view.isUserInteractionEnabled = false
        view.environment.background = .color(FinderScene.background)
        let c = context.coordinator
        c.anchor.addChild(c.cameraEntity)
        view.scene.addAnchor(c.anchor)
        if let postProcess = FinderEdges.postProcess() {
            view.renderCallbacks.postProcess = postProcess
        }
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {
        let c = context.coordinator
        let wanted = entities
        if wanted.map(ObjectIdentifier.init) != c.shown.map(ObjectIdentifier.init) {
            for entity in c.shown where !wanted.contains(where: { $0 === entity }) { entity.removeFromParent() }
            for entity in wanted where entity.parent !== c.anchor { c.anchor.addChild(entity) }
            c.shown = wanted
        }
        let lens = SIMD3(camera.fieldOfView, camera.near, camera.far)
        if c.lens != lens {
            c.cameraEntity.camera.fieldOfViewInDegrees = camera.fieldOfView
            c.cameraEntity.camera.near = camera.near
            c.cameraEntity.camera.far = camera.far
            c.lens = lens
        }
        c.cameraEntity.look(at: camera.target, from: camera.eye, upVector: camera.up, relativeTo: nil)
    }
}

/// The outline pass (`FinderEdges.metal`) as RealityKit's post-process: it reads the rendered colour and depth
/// and writes the frame with the lines. Runs on RealityKit's render thread, so it touches nothing else.
enum FinderEdges {
    /// How dark the lines are (0…1).
    static let strength: Float = 1

    /// The post-process, or nil when its kernel can't be made (the terrain then shows without lines).
    @MainActor
    static func postProcess() -> ((ARView.PostProcessContext) -> Void)? {
        guard let function = MapModel.device.makeDefaultLibrary()?.makeFunction(name: "finderEdges"),
              let pipeline = try? MapModel.device.makeComputePipelineState(function: function) else { return nil }
        return make(Pipeline(state: pipeline))
    }

    /// The compute pipeline, made once; Metal pipeline states may be used from any thread.
    private final class Pipeline: @unchecked Sendable {
        let state: MTLComputePipelineState
        init(state: MTLComputePipelineState) { self.state = state }
    }

    nonisolated private static func make(_ pipeline: Pipeline) -> (ARView.PostProcessContext) -> Void {
        { context in encode(context, pipeline: pipeline.state) }
    }

    nonisolated private static func encode(_ context: ARView.PostProcessContext, pipeline: MTLComputePipelineState) {
        let source = context.sourceColorTexture, target = context.targetColorTexture
        let depth = context.sourceDepthTexture
        // The kernel reads colour and depth texel by texel and writes the target: only when the textures allow
        // exactly that. Otherwise the frame is copied as it is (when the two match), without lines.
        let fits = depth.textureType == .type2D && depth.pixelFormat == .depth32Float
            && depth.usage.contains(.shaderRead)
            && source.textureType == .type2D && source.usage.contains(.shaderRead)
            && target.textureType == .type2D && target.usage.contains(.shaderWrite)
            && source.width >= target.width && source.height >= target.height
        guard fits, let encoder = context.commandBuffer.makeComputeCommandEncoder() else {
            if source.pixelFormat == target.pixelFormat, source.width == target.width,
               source.height == target.height, source.sampleCount == target.sampleCount,
               let blit = context.commandBuffer.makeBlitCommandEncoder() {
                blit.copy(from: source, to: target)
                blit.endEncoding()
            }
            return
        }
        let projection = context.projection
        var params = SIMD4<Float>(projection.columns.3.z, projection.columns.2.z, strength, 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(depth, index: 1)
        encoder.setTexture(target, index: 2)
        encoder.setBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(MTLSize(width: target.width, height: target.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
    }
}
