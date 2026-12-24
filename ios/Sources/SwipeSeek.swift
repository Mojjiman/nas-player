import Foundation

/// Turns a sideways drag on the picture into a time, like a mouse pointer with acceleration: a quick
/// swipe goes far, a slow one is exact. Every step counts from the last one, so slowing down or going
/// back in the same drag fine-tunes from there. Plain numbers, so it can be tested without a phone.
struct SwipeSeek: Equatable {
    let lengthMs: Double
    private(set) var ms: Double
    /// Points per second, smoothed.
    private var speed = 0.0
    private var lastAt: TimeInterval
    /// -1 or 1 while the finger rests at that edge of the screen.
    private var edge = 0.0

    /// nil while the length is unknown: then there is nothing to measure the jump against.
    init?(fromMs: Double, lengthMs: Double, at time: TimeInterval) {
        guard lengthMs > 0 else { return nil }
        self.lengthMs = lengthMs
        ms = min(max(0, fromMs), lengthMs)
        lastAt = time
    }

    /// `step` and `total` are points since the last call and since the start; `x` is where the finger is.
    mutating func move(step: Double, total: Double, x: Double, width: Double, at time: TimeInterval) {
        guard width > 0 else { return }
        let seconds = time - lastAt
        if seconds > 0 {
            speed += (abs(step) / seconds - speed) * (1 - exp(-seconds / AppConfig.swipeSmoothing))
            lastAt = time
        }
        let pull = 1 + min(1, abs(total) / width)
        let perWidth = min(lengthMs, Self.msPerWidth(speed: speed, lengthMs: lengthMs) * pull)
        shift(by: step / width * perWidth)
        // Only on the side the finger was pulled to: a drag may also begin at an edge.
        if total > 0, step >= 0, x >= width - AppConfig.swipeEdge {
            edge = 1
        } else if total < 0, step <= 0, x <= AppConfig.swipeEdge {
            edge = -1
        } else {
            edge = 0
        }
    }

    /// Called at short intervals during the drag: at the edge there is no way left for the finger.
    mutating func hold(seconds: Double) {
        shift(by: edge * AppConfig.swipeEdgeShare * lengthMs * seconds)
    }

    /// Cut off at every step, so turning back at a limit works at once.
    private mutating func shift(by change: Double) { ms = min(max(0, ms + change), lengthMs) }

    /// Evenly spaced on a logarithmic scale between the slow and the fast end.
    static func msPerWidth(speed: Double, lengthMs: Double) -> Double {
        let slow = min(AppConfig.swipeSlowMs, lengthMs)
        let fast = min(max(AppConfig.swipeFastLeastMs, lengthMs * AppConfig.swipeFastShare), lengthMs)
        let range = log(AppConfig.swipeFastSpeed / AppConfig.swipeSlowSpeed)
        let share = min(1, max(0, log(max(speed, 1) / AppConfig.swipeSlowSpeed) / range))
        return slow * pow(fast / slow, share)
    }

    /// Whether a move from `old` to `new` passes a mark or arrives at either end of the video.
    static func isNoticeable(from old: Double, to new: Double, marks: [Double], lengthMs: Double) -> Bool {
        guard old != new else { return false }
        return new <= 0 || new >= lengthMs || marks.contains { (old < $0) != (new < $0) }
    }
}
