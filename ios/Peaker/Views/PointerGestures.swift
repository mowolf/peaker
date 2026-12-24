import SwiftUI
import UIKit

/// Scrolling with a mouse wheel or on a trackpad, over the map and the peak finder. A wheel zooms and two fingers on a
/// trackpad move the view, as in Apple Maps; held keys change that (`Action`).
struct ScrollGesture: UIGestureRecognizerRepresentable {
    enum Action { case zoom, move, turn }

    /// The wheel's notches, or the smooth scrolling of a trackpad (or Magic Mouse).
    let isWheel: Bool
    /// What moved since the last call (points).
    let onChanged: (Action, CGSize) -> Void
    let onEnded: () -> Void

    /// ⌥ turns and tilts, ⌘ zooms; without them the wheel zooms and the trackpad moves.
    private func action(for keys: UIKeyModifierFlags) -> Action {
        if keys.contains(.alternate) { return .turn }
        return isWheel || keys.contains(.command) ? .zoom : .move
    }

    /// Magnification for a scroll of `dy` points: down (the content's way) comes closer. A fast wheel is held back.
    static func magnification(_ dy: CGFloat) -> Double { exp(Double(min(max(dy, -40), 40)) * 0.01) }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> SimultaneousGestures { SimultaneousGestures() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.allowedScrollTypesMask = isWheel ? .discrete : .continuous
        pan.allowedTouchTypes = []  // scrolling only: no fingers, no dragging with the button held
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed, .ended:
            let moved = pan.translation(in: pan.view)
            pan.setTranslation(.zero, in: pan.view)
            if moved != .zero { onChanged(action(for: pan.modifierFlags), CGSize(width: moved.x, height: moved.y)) }
            if pan.state == .ended { onEnded() }
        case .cancelled, .failed:
            onEnded()
        default:
            break
        }
    }
}

/// Dragging with the right mouse button, or with ⌥ held: turns and tilts the map, which takes two fingers on the screen.
struct PointerTurnGesture: UIGestureRecognizerRepresentable {
    /// Translation (points) since the drag started.
    let onChanged: (CGSize) -> Void
    let onEnded: () -> Void

    final class Coordinator: SimultaneousGestures {
        // `@objc` by hand: only a class that states the conformance itself gets it for the delegate's optional methods.
        @objc func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            g.buttonMask.contains(.secondary) || g.modifierFlags.contains(.alternate)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed:
            let moved = pan.translation(in: pan.view)
            onChanged(CGSize(width: moved.x, height: moved.y))
        case .ended, .cancelled, .failed:
            onEnded()
        default:
            break
        }
    }
}

/// Lets a recognizer work alongside all others.
class SimultaneousGestures: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
