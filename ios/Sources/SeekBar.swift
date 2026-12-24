import SwiftUI

/// A thin line for the position in the video. It has no knob; it grows while a finger is on it.
struct SeekBar: View {
    let ms: Double
    let lengthMs: Double
    let marks: [TimeTag]
    let isScrubbing: Bool
    let scrub: (Double) -> Void
    /// The finger went up, towards the area where letting go changes nothing, or came back from it.
    let pulled: (CancelPull) -> Void
    /// False when the finger was pulled up, or when the system took it away: then nothing should jump.
    let ended: (_ isCompleted: Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    /// Between the finger and the position when the drag began. nil without a drag.
    @State private var grip: CGFloat?
    @GestureState private var isTouched = false
    @State private var fine = FineScrub()
    @State private var pull = CancelPull()
    /// The line is on its way back to where the video was, or to the finger that has returned.
    @State private var glides = false
    @State private var glideTask: Task<Void, Never>?
    @State private var restTask: Task<Void, Never>?
    /// Where the finger was when it last moved noticeably.
    @State private var restX: Double?
    /// Changes when the small steps begin, for a light tick.
    @State private var rests = 0

    private var share: Double { lengthMs > 0 ? min(1, max(0, ms / lengthMs)) : 0 }

    var body: some View {
        GeometryReader { area in
            let width = area.size.width
            let height = isScrubbing ? AppConfig.seekBarDragHeight : AppConfig.seekBarHeight
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.4))
                Capsule().fill(.white).frame(width: max(height, width * share))
            }
            .frame(height: height)
            .overlay {
                ForEach(marks) { tag in
                    let begin = width * min(1, Double(tag.ms) / max(1, lengthMs))
                    if let end = tag.endMs {
                        let stretch = max(4, width * min(1, Double(end) / max(1, lengthMs)) - begin)
                        Capsule()
                            .fill(TagStyle.accent.opacity(0.6))
                            .frame(width: stretch, height: 3)
                            .position(x: begin + stretch / 2, y: -6)
                    }
                    Capsule()
                        .fill(TagStyle.accent)
                        .frame(width: 4, height: 6)
                        .position(x: begin, y: -6)
                }
                .opacity(lengthMs > 0 ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle().inset(by: -AppConfig.barReach))
            .gesture(drag(width: width), isEnabled: lengthMs > 0)
            .animation(reducesMotion ? nil : .snappy(duration: 0.2), value: isScrubbing)
            .animation(
                glides && !reducesMotion ? .interactiveSpring(response: 0.3, dampingFraction: 0.9) : nil, value: share)
        }
        .onChange(of: isTouched) { _, isTouched in
            guard !isTouched else { return }
            // Later, so that a drag that ended normally has said so by then.
            Task { @MainActor in
                guard grip != nil else { return }
                forgetRest()
                grip = nil
                ended(false)
            }
        }
        .sensoryFeedback(.selection, trigger: rests)
        // With an adjustable action instead, the value was read as "NaN".
        .accessibilityRepresentation {
            Slider(value: Binding(get: { lengthMs > 0 ? min(ms, lengthMs) : 0 }, set: step), in: 0...max(1, lengthMs))
                .accessibilityLabel("재생 위치")
                .accessibilityValue(Clock.text(Int32(ms)))
        }
    }

    /// A slider would go a tenth of the video at a time, far too much for hours of it.
    private func step(towards target: Double) {
        guard lengthMs > 0, target != ms else { return }
        scrub(ms + (target > ms ? 1 : -1) * AppConfig.seekBarStepMs)
        ended(true)
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($isTouched) { _, isTouched, _ in isTouched = true }
            .onChanged { finger in
                guard width > 0 else { return }
                let offset = grip ?? Self.grip(at: finger.startLocation.x - width * share)
                grip = offset
                let before = pull
                pull.move(up: -finger.translation.height)
                if pull.isActive != before.isActive { glide() }
                if pull != before { pulled(pull) }
                guard !pull.isActive else {
                    restTask?.cancel()
                    restX = nil
                    return
                }
                let x = finger.location.x
                let coarse = min(1, max(0, (x - offset) / width)) * lengthMs
                let next = fine.ms(atX: x, coarseMs: coarse, lengthMs: lengthMs)
                scrub(next)
                waitForRest(atX: x, ms: next, width: width)
            }
            .onEnded { _ in
                let isCompleted = !pull.isActive
                forgetRest()
                grip = nil
                ended(isCompleted)
            }
    }

    private func waitForRest(atX x: Double, ms: Double, width: CGFloat) {
        if let restX, abs(x - restX) <= AppConfig.fineJitter { return }
        restX = x
        restTask?.cancel()
        // In a short video the bar itself is finer than the small steps.
        guard lengthMs / Double(width) > AppConfig.fineMsPerPoint else { return }
        restTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(AppConfig.fineDelay))
            guard !Task.isCancelled else { return }
            if !fine.isActive { rests += 1 }
            fine.rest(atX: x, ms: ms)
        }
    }

    private func glide() {
        glides = true
        glideTask?.cancel()
        glideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(AppConfig.cancelGlideTime))
            if !Task.isCancelled { glides = false }
        }
    }

    private func forgetRest() {
        restTask?.cancel()
        restX = nil
        fine.end()
        pull = CancelPull()
    }

    /// Near the position the finger holds on to it; elsewhere the position comes to the finger.
    private static func grip(at distance: CGFloat) -> CGFloat {
        abs(distance) <= AppConfig.seekBarGrip ? distance : 0
    }
}
