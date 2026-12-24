import SwiftUI

/// Round glass button for the player. The glass also catches the tap: without a background, taps on
/// these buttons went through to the video.
struct GlassCircleStyle: ButtonStyle {
    var size: CGFloat = 44
    var font: Font = .title3

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font)
            .frame(width: size, height: size)
            .glassEffect(.regular.interactive(), in: .circle)
            .contentShape(.circle)
    }
}

/// Settings for the video being watched.
struct PlayerMenu: View {
    @ObservedObject var model: PlayerModel
    @Binding var fills: Bool
    @Binding var showStats: Bool

    var body: some View {
        Form {
            Picker("재생 속도", selection: Binding(get: { model.rate }, set: { model.setRate($0) })) {
                ForEach(AppConfig.rateChoices, id: \.self) { Text(PlaybackSettings.rateText($0)).tag($0) }
            }
            if !model.audioTracks.isEmpty {
                Picker("음성", selection: Binding(get: { model.audioTrackID }, set: { model.selectAudio($0) })) {
                    ForEach(model.audioTracks) { Text($0.name).tag($0.id) }
                }
            }
            if model.subtitleTracks.isEmpty {
                LabeledContent("자막", value: "없음")
            } else {
                Picker("자막", selection: Binding(get: { model.subtitleTrackID }, set: { model.selectSubtitle($0) })) {
                    ForEach(model.subtitleTracks) { Text($0.name).tag($0.id) }
                }
            }
            Toggle("화면 가득 채우기", isOn: $fills)
            Picker("화면 비율", selection: Binding(get: { model.shape }, set: { model.setShape($0) })) {
                ForEach(PictureShape.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("재생 정보", isOn: $showStats)
        }
        .pickerStyle(.menu)
        // The player's white tint would hide the switches.
        .tint(.blue)
        .scrollContentBackground(.hidden)
        .frame(minWidth: 300, idealWidth: 330, minHeight: 200, idealHeight: 380)
    }
}

struct StatsPanel: View {
    @ObservedObject var model: PlayerModel
    /// Two columns: in landscape four lines would push the controls out of the screen.
    let isWide: Bool

    var body: some View {
        let stats = model.stats
        let layout = isWide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(model.stateText) · \(stats.codec)")
                Text("\(stats.size) · \(stats.fps)fps · \(String(format: "%.1f", stats.inputMbps))Mbps")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("디코드 \(stats.decoded) · 표시 \(stats.displayed) · 버림 \(stats.lost)")
                Text("메모리 \(String(format: "%.0f", stats.memoryMB))MB · 발열 \(stats.thermal)")
            }
        }
        .lineLimit(1)
        .font(.system(.caption, design: .monospaced))
        .padding(10)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .allowsHitTesting(false)
    }
}

/// The picture above the slider with the time under it.
struct SeekPreview: View {
    @ObservedObject var preview: PreviewPlayer
    /// Shown dimmed until the first preview picture is there.
    let placeholder: UIImage?
    let ms: Int32
    /// Where the video is now, to show how far the jump goes.
    let fromMs: Int32
    /// The tag under the finger.
    var tag: TimeTag?

    static let height = AppConfig.previewWidth * 9 / 16 + 44

    var body: some View {
        VStack(spacing: 6) {
            BorrowedSurface(view: preview.surface)
                .frame(width: AppConfig.previewWidth, height: AppConfig.previewWidth * 9 / 16)
                .background(.black)
                .overlay {
                    if !preview.hasPicture {
                        Color.black
                        if let placeholder {
                            Image(uiImage: placeholder).resizable().scaledToFill().opacity(0.6)
                        } else if !preview.hasGivenUp {
                            ProgressView()
                        }
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let tag {
                        Label(tag.name.isEmpty ? "태그" : tag.name, systemImage: "bookmark.fill")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(TagStyle.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.65), in: .capsule)
                            .padding(6)
                    }
                }
                .clipShape(.rect(cornerRadius: 12))
            SeekTimes(ms: ms, fromMs: fromMs)
        }
        .padding(8)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .allowsHitTesting(false)
    }
}

private struct SeekTimes: View {
    let ms: Int32
    let fromMs: Int32

    var body: some View {
        HStack(spacing: 8) {
            Text(Clock.text(ms)).bold()
            Text((ms < fromMs ? "−" : "+") + Clock.text(abs(ms - fromMs))).foregroundStyle(.secondary)
        }
        .font(.subheadline.monospacedDigit())
    }
}

/// Stands above the seek bar while the whole screen shows the picture.
struct SeekLabel: View {
    let ms: Int32
    let fromMs: Int32
    var tag: TimeTag?

    static let height: CGFloat = 44

    var body: some View {
        HStack(spacing: 10) {
            SeekTimes(ms: ms, fromMs: fromMs)
            if let tag {
                Label(tag.name.isEmpty ? "태그" : tag.name, systemImage: "bookmark.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TagStyle.accent)
                    .frame(maxWidth: 160)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: 36)
        .glassEffect(.regular.tint(.black.opacity(0.35)), in: .capsule)
        .allowsHitTesting(false)
    }
}

/// Shows during a drag where to pull the finger to give up the jump, and that it is there.
struct CancelHint: View {
    let pull: CancelPull
    let fromMs: Int32
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        // Two labels that fade into each other, and no glass: inside a container glass changes its size in jerks and
        // cannot fade.
        ZStack {
            Label("위로 올리면 취소", systemImage: "chevron.up")
                .font(.footnote)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background { Self.capsule(.black.opacity(0.35)) }
                .scaleEffect(reducesMotion ? 1 : pull.isActive ? 1.4 : 1 + 0.15 * pull.share)
                .opacity(pull.isActive ? 0 : 1)
            Label("손을 놓으면 취소 · \(Clock.text(fromMs))에서 계속", systemImage: "xmark.circle.fill")
                .font(.headline.monospacedDigit())
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background { Self.capsule(.red.opacity(0.65)) }
                .scaleEffect(reducesMotion || pull.isActive ? 1 : 0.7)
                .opacity(pull.isActive ? 1 : 0)
        }
        .fixedSize()
        .foregroundStyle(.white)
        // It comes along with the finger a little.
        .offset(y: reducesMotion ? 0 : -14 * pull.share)
        // The rows below must not move under the finger.
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .animation(.spring(duration: 0.35, bounce: reducesMotion ? 0 : 0.25), value: pull.isActive)
        .animation(.interactiveSpring, value: pull.share)
        .allowsHitTesting(false)
    }

    private static func capsule(_ tint: Color) -> some View {
        Capsule()
            .fill(.ultraThinMaterial)
            .overlay { Capsule().fill(tint) }
            .overlay { Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 0.5) }
    }
}

struct BrightnessNote: View {
    let level: Double

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: level < 0.5 ? "sun.min.fill" : "sun.max.fill").frame(width: 24)
            Capsule()
                .fill(.white.opacity(0.3))
                .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 120 * level) }
                .frame(width: 120, height: 5)
                .clipShape(.capsule)
        }
        .font(.headline)
        .touchNote()
        .accessibilityElement()
        .accessibilityLabel("밝기 \(Int((level * 100).rounded()))%")
    }
}

extension View {
    /// Floats over the picture for as long as a finger is doing something.
    func touchNote() -> some View {
        padding(.horizontal, 18)
            .frame(height: 44)
            .glassEffect(.regular.tint(.black.opacity(0.35)), in: .capsule)
            .transition(.opacity)
            .allowsHitTesting(false)
    }
}

struct VideoSurface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// Shows a view that also has another place on the screen; the place made last has it.
struct BorrowedSurface: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> Host { Host(view) }
    func updateUIView(_ uiView: Host, context: Context) {}

    final class Host: UIView {
        private let guest: UIView

        init(_ guest: UIView) {
            self.guest = guest
            super.init(frame: .zero)
            addSubview(guest)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("코드로만 만든다") }

        override func layoutSubviews() {
            super.layoutSubviews()
            if guest.superview === self, !bounds.isEmpty { guest.frame = bounds }
        }
    }
}
