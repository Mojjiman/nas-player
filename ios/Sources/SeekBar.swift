import SwiftUI

/// A thin line for the position in the video. It has no knob; it grows while a finger is on it.
struct SeekBar: View {
    let ms: Double
    let lengthMs: Double
    let marks: [TimeTag]
    let isScrubbing: Bool
    let scrub: (Double) -> Void
    /// False when the system took the finger away: then nothing should jump.
    let ended: (_ isCompleted: Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    /// Between the finger and the position when the drag began. nil without a drag.
    @State private var grip: CGFloat?
    @GestureState private var isTouched = false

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
                    Capsule()
                        .fill(TagStyle.accent)
                        .frame(width: 4, height: 6)
                        .position(x: width * min(1, Double(tag.ms) / max(1, lengthMs)), y: -6)
                }
                .opacity(lengthMs > 0 ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle().inset(by: -AppConfig.barReach))
            .gesture(drag(width: width), isEnabled: lengthMs > 0)
            .animation(reducesMotion ? nil : .snappy(duration: 0.2), value: isScrubbing)
        }
        .onChange(of: isTouched) { _, isTouched in
            guard !isTouched else { return }
            // Later, so that a drag that ended normally has said so by then.
            Task { @MainActor in
                guard grip != nil else { return }
                grip = nil
                ended(false)
            }
        }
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
                scrub(min(1, max(0, (finger.location.x - offset) / width)) * lengthMs)
            }
            .onEnded { _ in
                grip = nil
                ended(true)
            }
    }

    /// Near the position the finger holds on to it; elsewhere the position comes to the finger.
    private static func grip(at distance: CGFloat) -> CGFloat {
        abs(distance) <= AppConfig.seekBarGrip ? distance : 0
    }
}
