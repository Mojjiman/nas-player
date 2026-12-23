import SwiftUI

private struct VideoSurface: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct PlayerView: View {
    let item: PlayItem
    @StateObject private var model = PlayerModel()
    @EnvironmentObject private var store: TagStore
    @Environment(\.dismiss) private var dismiss
    @State private var showControls = true
    @State private var showStats = true
    @State private var scrubbing: Double?
    @State private var hideTask: Task<Void, Never>?
    @State private var selectedTag: TimeTag?
    @State private var renaming: TimeTag?
    /// Half the width of the slider's knob: its centre never reaches the ends of the track.
    private static let knobInset: CGFloat = 18

    private var tags: [TimeTag] { store.library.video(for: item.source)?.tags ?? [] }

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
        .onChange(of: model.lengthMs) { _, length in
            store.change { _ = $0.opened(item.source, title: item.title, lengthMs: length) }
        }
        .sensoryFeedback(.success, trigger: tags.count)
        .confirmationDialog(
            selectedTag.map { "\(Clock.text($0.ms)) \($0.name)" } ?? "",
            isPresented: Binding(get: { selectedTag != nil }, set: { if !$0 { selectedTag = nil } }),
            titleVisibility: .visible, presenting: selectedTag
        ) { tag in
            Button("이름 바꾸기") { renaming = tag }
            Button("삭제", role: .destructive) {
                store.change { $0.remove(tag.id) }
                scheduleHide()
            }
            Button("취소", role: .cancel) { scheduleHide() }
        }
        .renameTagAlert($renaming) { scheduleHide() }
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
            if !tags.isEmpty { tagRow }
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
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                Button {
                    act {
                        store.change {
                            $0.add(ms: model.positionMs, to: item.source, title: item.title, lengthMs: model.lengthMs)
                        }
                    }
                } label: { Self.barIcon("bookmark.fill") }
                    .accessibilityLabel("지금 시간에 태그 달기")
            }
            HStack {
                Text(Clock.text(Int32(scrubbing ?? Double(model.positionMs))))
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
                .overlay { tagMarks }
                .accessibilityLabel("재생 위치")
                Text(model.lengthMs > 0 ? Clock.text(model.lengthMs) : "-:--:--")
            }
            .font(.caption.monospacedDigit())
        }
        .padding()
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16))
    }

    /// Tap jumps to the tag, a long press offers rename and delete.
    private var tagRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tags) { tag in
                    HStack(spacing: 6) {
                        Text(Clock.text(tag.ms)).monospacedDigit()
                        if !tag.name.isEmpty { Text(tag.name).bold() }
                    }
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(.white.opacity(0.18), in: Capsule())
                    .contentShape(Capsule())
                    .onTapGesture { act { model.seek(toMs: tag.ms) } }
                    .onLongPressGesture {
                        hideTask?.cancel()
                        selectedTag = tag
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                }
            }
        }
        .simultaneousGesture(DragGesture().onChanged { _ in scheduleHide() })
    }

    private var tagMarks: some View {
        GeometryReader { area in
            if model.lengthMs > 0 {
                ForEach(tags) { tag in
                    let share = min(1, CGFloat(tag.ms) / CGFloat(model.lengthMs))
                    Capsule()
                        .fill(.yellow)
                        .frame(width: 3, height: 14)
                        .position(
                            x: Self.knobInset + share * (area.size.width - 2 * Self.knobInset),
                            y: area.size.height / 2)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
}
