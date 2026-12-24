import SwiftUI
import UIKit

/// The layer between the picture and the controls. UIKit recognizers, because they can tell one
/// finger from two and can refuse a drag by its direction.
struct PictureGestures: UIViewRepresentable {
    enum Drag { case pan, seek, brightness }

    let tapped: () -> Void
    /// True when it began a series: then every quick tap that follows on that side is a `tappedAgain`.
    let doubleTapped: (_ at: CGPoint, _ width: CGFloat) -> Bool
    let tappedAgain: () -> Void
    /// A finger rests on the picture (true) or was lifted again.
    let held: (Bool) -> Void
    /// Growth since the last call, the middle of the fingers, and how far that middle moved.
    let pinched: (CGFloat, CGPoint, CGSize) -> Void
    let pinchEnded: () -> Void
    /// What a drag in this direction from there does; nil when nothing.
    let dragKind: (_ isHorizontal: Bool, _ start: CGPoint) -> Drag?
    /// `since` is when the finger came down, in system uptime.
    let dragged: (Drag, _ step: CGSize, _ total: CGSize, _ at: CGPoint, _ since: TimeInterval) -> Void
    let dragEnded: (Drag, _ isCompleted: Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let coordinator = context.coordinator
        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTap))
        doubleTap.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap))
        tap.require(toFail: doubleTap)
        let nextTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.nextTap))
        coordinator.seriesTap = nextTap
        let press = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.press))
        press.minimumPressDuration = AppConfig.holdPressTime
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch))
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pan))
        pan.maximumNumberOfTouches = 1
        for recognizer in [doubleTap, tap, nextTap, pan] { recognizer.delegate = coordinator }
        for recognizer in [doubleTap, tap, nextTap, press, pinch, pan] { view.addGestureRecognizer(recognizer) }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.actions = self }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var actions: PictureGestures
        private var drag: Drag?
        private var lastTotal = CGSize.zero
        private var touchedAt: TimeInterval = 0
        private var touchedPoint = CGPoint.zero
        /// Movement from before the drag began that UIKit left out.
        private var missed = CGSize.zero
        private var lastMiddle = CGPoint.zero
        /// Takes the taps of a series without waiting whether another one follows.
        weak var seriesTap: UITapGestureRecognizer?
        private var series: (isForward: Bool?, until: TimeInterval)?

        init(_ actions: PictureGestures) { self.actions = actions }

        @objc func tap() { actions.tapped() }

        @objc func doubleTap(_ recognizer: UITapGestureRecognizer) {
            let point = recognizer.location(in: recognizer.view)
            let width = recognizer.view?.bounds.width ?? 0
            guard actions.doubleTapped(point, width) else { return }
            series = (SkipSeries.isForward(x: point.x, width: width), Self.nextTapUntil)
        }

        @objc func nextTap(_ recognizer: UITapGestureRecognizer) {
            series?.until = Self.nextTapUntil
            actions.tappedAgain()
        }

        private static var nextTapUntil: TimeInterval {
            ProcessInfo.processInfo.systemUptime + AppConfig.tapSeriesGap
        }

        private func isInSeries(_ touch: UITouch, _ view: UIView?) -> Bool {
            guard let series, touch.timestamp < series.until, let view else { return false }
            return SkipSeries.isForward(x: touch.location(in: view).x, width: view.bounds.width) == series.isForward
        }

        @objc func press(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began: actions.held(true)
            case .ended, .cancelled, .failed: actions.held(false)
            default: break
            }
        }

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
            // A quick flick has so few events that its velocity can still be zero here.
            var way = moved(pan)
            if way == .zero {
                let velocity = pan.velocity(in: pan.view)
                way = CGSize(width: velocity.x, height: velocity.y)
            }
            drag = actions.dragKind(abs(way.width) > abs(way.height), touchedPoint)
            return drag != nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gestureRecognizer is UIPanGestureRecognizer, gestureRecognizer.numberOfTouches == 0 {
                touchedAt = touch.timestamp
                touchedPoint = touch.location(in: gestureRecognizer.view)
            }
            if gestureRecognizer is UITapGestureRecognizer {
                return isInSeries(touch, gestureRecognizer.view) == (gestureRecognizer === seriesTap)
            }
            return true
        }

        /// From where the finger came down.
        private func moved(_ pan: UIPanGestureRecognizer) -> CGSize {
            let point = pan.location(in: pan.view)
            return CGSize(width: point.x - touchedPoint.x, height: point.y - touchedPoint.y)
        }

        @objc func pan(_ recognizer: UIPanGestureRecognizer) {
            guard let drag else { return }
            switch recognizer.state {
            case .began:
                lastTotal = .zero
                missed = recognizer.translation(in: recognizer.view) == .zero ? moved(recognizer) : .zero
                report(recognizer, drag)
            case .changed:
                report(recognizer, drag)
            case .ended, .cancelled, .failed:
                // The last stretch of a flick can come with the finger already lifted.
                if recognizer.state == .ended { report(recognizer, drag) }
                actions.dragEnded(drag, recognizer.state == .ended)
                self.drag = nil
            default:
                break
            }
        }

        private func report(_ recognizer: UIPanGestureRecognizer, _ drag: Drag) {
            let way = recognizer.translation(in: recognizer.view)
            let total = CGSize(width: way.x + missed.width, height: way.y + missed.height)
            guard total != lastTotal else { return }
            actions.dragged(
                drag, CGSize(width: total.width - lastTotal.width, height: total.height - lastTotal.height),
                total, recognizer.location(in: recognizer.view), touchedAt)
            lastTotal = total
        }
    }
}
