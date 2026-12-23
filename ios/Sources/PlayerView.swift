import SwiftUI

struct PlayerView: View {
    let item: PlayItem
    @StateObject private var model = PlayerModel()
    @StateObject private var preview = PreviewPlayer()
    @EnvironmentObject private var store: TagStore
    @EnvironmentObject private var watched: HistoryStore
    @EnvironmentObject private var playback: PlaybackSettings
    @EnvironmentObject private var thumbnails: ThumbnailStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var showControls = true
    @State private var showStats = false
    @State private var showMenu = false
    /// The time under the finger, while the slider or the picture is being dragged.
    @State private var scrubbing: Double?
    @State private var swipeStartMs: Int32 = 0
    @State private var hideTask: Task<Void, Never>?
    @State private var selectedTag: TimeTag?
    @State private var renaming: TimeTag?
    @State private var zoom = PictureZoom()
    /// Kept apart from `zoom`, so that turning the phone fills the new shape again.
    @State private var fills = false
    @State private var screen = CGSize.zero
    /// Half the width of the slider's knob: its centre never reaches the ends of the track.
    private static let knobInset: CGFloat = 18
    private static let sliderPadding: CGFloat = 16

    private var tags: [TimeTag] { store.library.video(for: item.source)?.tags ?? [] }
    private var pictureFrame: PictureFrame { PictureFrame(screen: screen, aspect: model.pictureAspect) }

    /// While true the controls stay on the screen.
    private var holdsControls: Bool {
        scrubbing != nil || showMenu || selectedTag != nil || renaming != nil || model.hasEnded || model.hasFailed
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(view: model.surface)
                .scaleEffect(zoom.scale)
                .offset(zoom.offset)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            gestures
            notice
            controls.padding()
        }
        .foregroundStyle(.white)
        .tint(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .onAppear(perform: start)
        .onDisappear {
            hideTask?.cancel()
            saveProgress()
            preview.stop()
            model.stop()
        }
        .onChange(of: model.lengthMs) { _, length in
            store.change { _ = $0.opened(item.source, title: item.title, lengthMs: length) }
        }
        .onChange(of: model.positionMs / AppConfig.progressSaveIntervalMs) { saveProgress() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { saveProgress() } }
        .onChange(of: holdsControls) { _, holds in
            if holds { showControls = showControls || scrubbing == nil }
            scheduleHide()
        }
        .onChange(of: pictureFrame) { zoom = fills ? filled : pictureFrame.clamped(zoom) }
        .sensoryFeedback(.success, trigger: tags.count)
        .renameTagAlert($renaming)
    }

    private var filled: PictureZoom { pictureFrame.clamped(PictureZoom(scale: pictureFrame.fillScale)) }

    private func start() {
        let earlier = watched.history.video(for: item.source)
        let startMs: Int32?
        switch item.start {
        case .at(let ms): startMs = ms
        case .beginning: startMs = nil
        case .resume: startMs = playback.resumes ? earlier?.resumeMs : nil
        }
        var known = item
        if known.knownLengthMs <= 0 { known.knownLengthMs = earlier?.lengthMs ?? 0 }
        if known.knownLengthMs <= 0 { known.knownLengthMs = thumbnails.lengthMs(for: item.source) }
        watched.change { $0.opened(item.source, title: item.title) }
        fills = playback.fillsScreen
        model.start(known, fromMs: startMs, rate: playback.rate)
        scheduleHide()
    }

    private func saveProgress() {
        guard model.isAtUserPosition else { return }
        watched.change { $0.watched(item.source, toMs: model.positionMs, lengthMs: model.lengthMs) }
    }

    // MARK: Picture

    private var gestures: some View {
        PictureGestures(
            tapped: toggleControls,
            doubleTapped: toggleZoom,
            pinched: { factor, middle, moved in
                zoom = pictureFrame.pinched(zoom, by: factor, at: middle, moved: moved)
            },
            pinchEnded: {
                let snapped = pictureFrame.snapped(zoom)
                withAnimation { zoom = snapped }
                fills = !snapped.isFit && snapped.scale == pictureFrame.fillScale
            },
            dragKind: { isHorizontal in
                let reach = pictureFrame.reach(at: zoom.scale)
                // Where there is nothing left to pan, a sideways drag still seeks.
                if zoom.isFit || (isHorizontal && reach.width < 1) {
                    return isHorizontal && model.lengthMs > 0 ? .seek : nil
                }
                return .pan
            },
            dragged: { drag, step, total in
                switch drag {
                case .pan:
                    var moved = zoom
                    moved.offset.width += step.width
                    moved.offset.height += step.height
                    zoom = pictureFrame.clamped(moved)
                case .seek:
                    if scrubbing == nil { swipeStartMs = model.positionMs }
                    let jump = Double(total.width / max(1, screen.width)) * AppConfig.swipeWidthMs
                    scrub(to: Double(swipeStartMs) + jump)
                }
            },
            dragEnded: { drag, isCompleted in
                if drag == .seek { endScrubbing(seeks: isCompleted) }
            }
        )
        .onGeometryChange(for: CGSize.self) { $0.size } action: { screen = $0 }
        .ignoresSafeArea()
        .accessibilityLabel("영상 화면")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggleControls() }
    }

    private func toggleControls() {
        withAnimation { showControls.toggle() }
        if showControls { scheduleHide() }
    }

    /// Back to the whole picture from any zoom, otherwise without black bars.
    private func toggleZoom() {
        setFills(zoom.isFit)
    }

    private func setFills(_ value: Bool) {
        fills = value
        withAnimation { zoom = value ? filled : PictureZoom() }
    }

    private func scrub(to ms: Double) {
        if scrubbing == nil { preview.begin(item, map: model.seekMap) }
        let clamped = min(max(0, ms), Double(model.lengthMs))
        scrubbing = clamped
        preview.show(ms: Int32(clamped))
    }

    private func endScrubbing(seeks: Bool) {
        if seeks, let scrubbing { model.seek(toMs: Int32(scrubbing)) }
        scrubbing = nil
        preview.end()
    }

    @ViewBuilder private var notice: some View {
        if model.hasFailed {
            Label("재생하지 못했습니다. 설정 → 진단에서 로그를 확인하세요.", systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .padding()
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
                .padding(.bottom, 140)
                .allowsHitTesting(false)
        } else if model.isWaiting, !showControls, scrubbing == nil {
            ProgressView().controlSize(.large).allowsHitTesting(false)
        }
    }

    // MARK: Controls

    private var controls: some View {
        let isScrubbing = scrubbing != nil
        return GlassEffectContainer(spacing: 4) {
            VStack(alignment: .leading) {
                if showControls, !isScrubbing { topBar }
                if showStats { StatsPanel(model: model) }
                Spacer(minLength: 0)
                if showControls, !isScrubbing { transport }
                Spacer(minLength: 0)
                if showControls || isScrubbing { bottomBar }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(GlassCircleStyle())
                .accessibilityLabel("닫기")
            Text(item.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .glassEffect(.regular, in: .capsule)
            Spacer(minLength: 0)
            Button { act(toggleZoom) } label: {
                Image(systemName: zoom.isFit
                    ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
            }
            .buttonStyle(GlassCircleStyle())
            .accessibilityLabel(zoom.isFit ? "화면 가득 채우기" : "전체 화면 보기")
            Button { showMenu = true } label: { Image(systemName: "slider.horizontal.3") }
                .buttonStyle(GlassCircleStyle())
                .accessibilityLabel("재생 설정")
                .popover(isPresented: $showMenu) {
                    PlayerMenu(
                        model: model, fills: Binding(get: { fills }, set: setFills), showStats: $showStats)
                        .presentationCompactAdaptation(.popover)
                }
        }
    }

    private var transport: some View {
        HStack(spacing: 36) {
            Button { act { model.skip(seconds: -Int32(playback.skipSeconds)) } } label: {
                Image(systemName: "gobackward.\(playback.skipSeconds)")
            }
            .buttonStyle(GlassCircleStyle(size: 56, font: .title2))
            .accessibilityLabel("\(playback.skipSeconds)초 뒤로")
            Button { act { model.togglePlay() } } label: {
                if model.isWaiting {
                    ProgressView()
                } else {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                }
            }
            .buttonStyle(GlassCircleStyle(size: 72, font: .largeTitle))
            .accessibilityLabel(model.isPlaying ? "일시정지" : "재생")
            Button { act { model.skip(seconds: Int32(playback.skipSeconds)) } } label: {
                Image(systemName: "goforward.\(playback.skipSeconds)")
            }
            .buttonStyle(GlassCircleStyle(size: 56, font: .title2))
            .accessibilityLabel("\(playback.skipSeconds)초 앞으로")
        }
        .frame(maxWidth: .infinity)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if let scrubbing {
                previewRow(ms: scrubbing)
            } else {
                HStack(spacing: 10) {
                    tagRow
                    Button {
                        act {
                            store.change {
                                $0.add(
                                    ms: model.positionMs, to: item.source, title: item.title,
                                    lengthMs: model.lengthMs)
                            }
                        }
                    } label: { Image(systemName: "bookmark.fill") }
                        .buttonStyle(GlassCircleStyle())
                        .accessibilityLabel("지금 시간에 태그 달기")
                }
            }
            VStack(spacing: 0) {
                slider
                HStack {
                    Text(Clock.text(Int32(scrubbing ?? Double(model.positionMs))))
                    Spacer()
                    Text(model.lengthMs > 0 ? Clock.text(model.lengthMs) : "-:--:--")
                }
                .font(.caption.monospacedDigit())
            }
            .padding(.horizontal, Self.sliderPadding)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            // The gaps around the slider belong to the panel, not to the picture behind it.
            .contentShape(.rect(cornerRadius: 24))
            .onTapGesture { scheduleHide() }
        }
    }

    private var slider: some View {
        Slider(
            value: Binding(
                // Without a length the knob would jump to the right end.
                get: { model.lengthMs > 0 ? scrubbing ?? Double(model.positionMs) : 0 },
                set: { scrub(to: $0) }),
            in: 0...max(1, Double(model.lengthMs))
        ) { isEditing in
            if !isEditing { endScrubbing(seeks: true) }
        }
        .disabled(model.lengthMs <= 0)
        .overlay { tagMarks }
        .accessibilityLabel("재생 위치")
    }

    private func previewRow(ms: Double) -> some View {
        GeometryReader { area in
            let inset = Self.sliderPadding + Self.knobInset
            let share = model.lengthMs > 0 ? CGFloat(ms) / CGFloat(model.lengthMs) : 0
            let knob = inset + share * (area.size.width - 2 * inset)
            // The glass frame adds its padding to the picture.
            let half = AppConfig.previewWidth / 2 + 8
            SeekPreview(preview: preview, ms: Int32(ms), fromMs: model.positionMs)
                .fixedSize()
                .position(
                    x: min(max(knob, half), max(half, area.size.width - half)),
                    y: area.size.height / 2)
        }
        .frame(height: SeekPreview.height)
    }

    /// Tap jumps to the tag, a long press offers rename and delete.
    private var tagRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tags) { tag in
                    TagLabel(tag: tag)
                        .padding(.horizontal, 14)
                        .frame(minWidth: 44, minHeight: 44)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .contentShape(.capsule)
                        .onTapGesture { act { model.seek(toMs: tag.ms) } }
                        .onLongPressGesture { selectedTag = tag }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                }
            }
        }
        .frame(height: 44)
        .allowsHitTesting(!tags.isEmpty)
        .onScrollPhaseChange { _, _ in scheduleHide() }
        .confirmationDialog(
            selectedTag.map { "\(Clock.text($0.ms)) \($0.name)" } ?? "",
            isPresented: Binding(get: { selectedTag != nil }, set: { if !$0 { selectedTag = nil } }),
            titleVisibility: .visible, presenting: selectedTag
        ) { tag in
            Button("이름 바꾸기") { renaming = tag }
            Button("삭제", role: .destructive) { store.change { $0.remove(tag.id) } }
            Button("취소", role: .cancel) {}
        }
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
        guard !holdsControls else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(AppConfig.controlsHideDelay))
            if !Task.isCancelled { withAnimation { showControls = false } }
        }
    }
}
