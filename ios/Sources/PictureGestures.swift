import SwiftUI
import UIKit

/// The layer between the picture and the controls. UIKit recognizers, because they can tell one
/// finger from two and can refuse a drag by its direction.
struct PictureGestures: UIViewRepresentable {
    enum Drag { case pan, seek }

    let tapped: () -> Void
    let doubleTapped: () -> Void
    /// Growth since the last call, the middle of the fingers, and how far that middle moved.
    let pinched: (CGFloat, CGPoint, CGSize) -> Void
    let pinchEnded: () -> Void
    /// What a drag in this direction does; nil when nothing.
    let dragKind: (_ isHorizontal: Bool) -> Drag?
    let dragged: (Drag, _ step: CGSize, _ total: CGSize, _ at: CGPoint) -> Void
    let dragEnded: (Drag, _ isCompleted: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let coordinator = context.coordinator
        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTap))
        doubleTap.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap))
        tap.require(toFail: doubleTap)
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch))
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        for recognizer in [doubleTap, tap, pinch, pan] { view.addGestureRecognizer(recognizer) }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.actions = self }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var actions: PictureGestures
        private var drag: Drag?
        private var lastTranslation = CGPoint.zero
        private var lastMiddle = CGPoint.zero

        init(_ actions: PictureGestures) { self.actions = actions }

        @objc func tap() { actions.tapped() }

        @objc func doubleTap() { actions.doubleTapped() }

        @objc func pinch(_ recognizer: UIPinchGestureRecognizer) {
            switch recognizer.state {
            case .began:
                lastMiddle = recognizer.location(in: recognizer.view)
            case .changed:
                // With one finger lifted the middle jumps to the other finger.
                guard recognizer.numberOfTouches >= 2 else { return }
                let middle = recognizer.location(in: recognizer.view)
                let moved = CGSize(width: middle.x - lastMiddle.x, height: middle.y - lastMiddle.y)
                actions.pinched(recognizer.scale, lastMiddle, moved)
                recognizer.scale = 1
                lastMiddle = middle
            case .ended, .cancelled:
                actions.pinchEnded()
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            drag = actions.dragKind(abs(velocity.x) > abs(velocity.y))
            return drag != nil
        }

        @objc func pan(_ recognizer: UIPanGestureRecognizer) {
            guard let drag else { return }
            let total = recognizer.translation(in: recognizer.view)
            switch recognizer.state {
            case .began, .changed:
                if recognizer.state == .began { lastTranslation = .zero }
                actions.dragged(
                    drag, CGSize(width: total.x - lastTranslation.x, height: total.y - lastTranslation.y),
                    CGSize(width: total.x, height: total.y), recognizer.location(in: recognizer.view))
                lastTranslation = total
            case .ended, .cancelled, .failed:
                actions.dragEnded(drag, recognizer.state == .ended)
                self.drag = nil
            default:
                break
            }
        }
    }
}
