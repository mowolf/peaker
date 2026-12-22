import Metal
import RealityKit
import SwiftUI
import UIKit

/// The peak finder's 3D terrain on screen (`FinderScene`): a RealityKit view following the finder's camera.
/// Updated with every move of the phone, so an update only
/// moves the camera: the lens and the models are touched only when they change.
///
/// No RealityKit post-process here: setting `renderCallbacks.postProcess` on this view stops the app (a trap in
/// RealityKit's setter on iOS 27).
struct FinderSceneView: UIViewRepresentable {
    let camera: SceneCamera
    let entities: [ModelEntity]
    /// Render with fewer pixels (the phone is hot or in Low Power Mode).
    let savesPower: Bool
    /// Takes pictures of this view (for the saved picture of the finder, R-6).
    var snapshotter: FinderSnapshotter?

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
        snapshotter?.view = view
        let c = context.coordinator
        c.anchor.addChild(c.cameraEntity)
        view.scene.addAnchor(c.anchor)
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {
        snapshotter?.view = view
        view.setRenderScale(displayScale: context.environment.displayScale, savesPower: savesPower)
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

extension ARView {
    /// RealityKit draws every frame, also when nothing moves, and has no setting for the frame rate: fewer pixels
    /// are the way to spare the GPU. Set only when it changes.
    func setRenderScale(displayScale: CGFloat, savesPower: Bool) {
        let scale = savesPower ? min(displayScale, 2) : displayScale
        if contentScaleFactor != scale { contentScaleFactor = scale }
    }
}

/// A picture of the 3D terrain as it is on screen (RealityKit renders it; a screenshot of the window wouldn't show
/// it).
@MainActor
final class FinderSnapshotter {
    weak var view: ARView?

    func image() async -> UIImage? {
        guard let view else { return nil }
        return await withCheckedContinuation { continuation in
            view.snapshot(saveToHDR: false) { continuation.resume(returning: $0) }
        }
    }
}
