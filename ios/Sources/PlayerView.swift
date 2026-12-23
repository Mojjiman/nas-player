import SwiftUI

private struct VideoSurface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct PlayerView: View {
    let item: PlayItem
    @StateObject private var model = PlayerModel()
    @Environment(\.dismiss) private var dismiss
    @State private var showControls = true
    @State private var showStats = true
    @State private var scrubbing: Double?
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(view: model.surface).ignoresSafeArea()
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture {
                    showControls.toggle()
                    if showControls { scheduleHide() }
                }
                .accessibilityLabel("영상 화면")
                .accessibilityAddTraits(.isButton)
            VStack(alignment: .leading) {
                if showControls { topBar }
                if showStats { statsPanel }
                Spacer()
                if showControls { bottomBar }
            }
            .padding()
        }
        .foregroundStyle(.white)
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .onAppear {
            model.start(item)
            scheduleHide()
        }
        .onDisappear {
            hideTask?.cancel()
            model.stop()
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            Button { dismiss() } label: { Self.barIcon("xmark") }
                .accessibilityLabel("닫기")
            Text(item.title).font(.headline).lineLimit(1)
            Spacer()
            Button { act { showStats.toggle() } } label: { Self.barIcon("info.circle") }
                .accessibilityLabel("재생 정보")
        }
        // Without the panel, taps on these buttons went through to the video.
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
    }

    private static func barIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.title3)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private var statsPanel: some View {
        let stats = model.stats
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(model.stateText) · \(stats.codec)")
            Text("\(stats.size) · \(stats.fps)fps · \(String(format: "%.1f", stats.inputMbps))Mbps")
            Text("디코드 \(stats.decoded) · 표시 \(stats.displayed) · 버림 \(stats.lost)")
            Text("메모리 \(String(format: "%.0f", stats.memoryMB))MB · 발열 \(stats.thermal)")
        }
        .font(.system(.caption, design: .monospaced))
        .padding(8)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        .allowsHitTesting(false)
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 44) {
                Button { act { model.skip(seconds: -AppConfig.skipSeconds) } } label: {
                    Image(systemName: "gobackward.10")
                }
                .accessibilityLabel("10초 뒤로")
                Button { act { model.togglePlay() } } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                }
                .accessibilityLabel(model.isPlaying ? "일시정지" : "재생")
                Button { act { model.skip(seconds: AppConfig.skipSeconds) } } label: {
                    Image(systemName: "goforward.10")
                }
                .accessibilityLabel("10초 앞으로")
            }
            .font(.title)
            HStack {
                Text(Self.clock(Int32(scrubbing ?? Double(model.positionMs))))
                Slider(
                    value: Binding(
                        // Without a length the knob would jump to the right end.
                        get: { model.lengthMs > 0 ? scrubbing ?? Double(model.positionMs) : 0 },
                        set: { scrubbing = $0 }),
                    in: 0...max(1, Double(model.lengthMs))
                ) { editing in
                    if editing {
                        hideTask?.cancel()
                    } else {
                        if let target = scrubbing { model.seek(toMs: Int32(target)) }
                        scrubbing = nil
                        scheduleHide()
                    }
                }
                .disabled(model.lengthMs <= 0)
                .accessibilityLabel("재생 위치")
                Text(model.lengthMs > 0 ? Self.clock(model.lengthMs) : "-:--:--")
            }
            .font(.caption.monospacedDigit())
        }
        .padding()
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
    }

    private func act(_ action: () -> Void) {
        action()
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(AppConfig.controlsHideDelay))
            if !Task.isCancelled { showControls = false }
        }
    }

    private static func clock(_ ms: Int32) -> String {
        let total = Int(max(0, ms)) / 1000
        return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
}
