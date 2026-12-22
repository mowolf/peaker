import PeakerKit
import RealityKit
import SwiftUI
import UIKit

/// RealityKit scene without the camera image: the terrain model and a camera that follows `MapCamera`.
struct MapSceneView: UIViewRepresentable {
    let camera: SceneCamera
    /// Terrain layers (or the globe) to show.
    let entities: [ModelEntity]
    let background: UIColor
    /// Render with fewer pixels (the phone is hot or in Low Power Mode).
    let savesPower: Bool

    @MainActor
    final class Coordinator {
        let anchor = AnchorEntity(world: .zero)
        let cameraEntity = PerspectiveCamera()
        var shown: [ModelEntity] = []
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableGroundingShadows,
                              .disablePersonOcclusion, .disableFaceMesh, .disableAREnvironmentLighting]
        view.isUserInteractionEnabled = false
        let c = context.coordinator
        c.cameraEntity.camera.near = 0.05
        c.cameraEntity.camera.far = 8000
        c.anchor.addChild(c.cameraEntity)
        view.scene.addAnchor(c.anchor)
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {
        let c = context.coordinator
        view.environment.background = .color(background)
        view.setRenderScale(displayScale: context.environment.displayScale, savesPower: savesPower)
        let wanted = entities
        if wanted.map(ObjectIdentifier.init) != c.shown.map(ObjectIdentifier.init) {
            for entity in c.shown where !wanted.contains(where: { $0 === entity }) { entity.removeFromParent() }
            // Also entities still under the anchor of a scene view that is gone (the map's and the finder's layers
            // outlive their views).
            for entity in wanted where entity.parent !== c.anchor { c.anchor.addChild(entity) }
            c.shown = wanted
        }
        c.cameraEntity.camera.fieldOfViewInDegrees = camera.fieldOfView
        c.cameraEntity.camera.near = camera.near
        c.cameraEntity.camera.far = camera.far
        c.cameraEntity.look(at: camera.target, from: camera.eye, upVector: camera.up, relativeTo: nil)
    }
}

/// Two-finger vertical drag (to tilt the map), recognised alongside the pinch and rotation: only when both
/// fingers lie side by side and start moving up or down together, so a pinch or twist doesn't tilt.
struct TiltGesture: UIGestureRecognizerRepresentable {
    /// Vertical translation (points) since the tilt started.
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, pan.numberOfTouches == 2, let view = pan.view else {
                return false
            }
            let a = pan.location(ofTouch: 0, in: view), b = pan.location(ofTouch: 1, in: view)
            // Fingers side by side (less than 40° from horizontal) …
            guard abs(b.y - a.y) < abs(b.x - a.x) * 0.84 else { return false }
            // … moving mostly vertically.
            let v = pan.velocity(in: view)
            return abs(v.y) > abs(v.x) * 1.5
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .changed:
            onChanged(pan.translation(in: pan.view).y)
        case .ended, .cancelled, .failed:
            onEnded()
        default:
            break
        }
    }
}
