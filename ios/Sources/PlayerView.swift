import SwiftUI

struct PlayerView: View {
    let item: PlayItem
    @StateObject private var model = PlayerModel()
    @StateObject private var preview = PreviewPlayer()
    @EnvironmentObject private var store: TagStore
    @EnvironmentObject private var watched: HistoryStore
    @EnvironmentObject private var playback: PlaybackSettings
    @EnvironmentObject private var thumbnails: ThumbnailStore
    @EnvironmentObject private var tagPictures: TagPictureStore
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var showControls = true
    @State private var showStats = false
    @State private var showMenu = false
    /// The time under the finger, while the slider or the picture is being dragged.
    @State private var scrubbing: Double?
    /// The picture from the lists, until the preview has its own.
    @State private var thumbnail: UIImage?
    @State private var swipe: SwipeSeek?
    @State private var swipeHold: Task<Void, Never>?
    /// Changes when a swipe passes a tag or reaches an end, for a light tick.
    @State private var swipeTicks = 0
    @State private var hideTask: Task<Void, Never>?
    @State private var showTags = false
    @State private var editing = TagEditing()
    /// The tag just made, while its note is shown.
    @State private var savedTag: TagMoment?
    @State private var savedCount = 0
    @State private var zoom = PictureZoom()
    /// Kept apart from `zoom`, so that turning the phone fills the new shape again.
    @State private var fills = false
    @State private var screen = CGSize.zero
    /// The button was used: the shape of the picture no longer decides.
    @State private var isTurnedByHand = false
    /// Half the width of the slider's knob: its centre never reaches the ends of the track.
    private static let knobInset: CGFloat = 18
    private static let sliderPadding: CGFloat = 16

    private var tags: [TimeTag] { store.library.video(for: item.source)?.tags ?? [] }
    private var moments: [TagMoment] {
        store.library.video(for: item.source).map { video in
            video.tags.map { TagMoment(tag: $0, video: video) }
        } ?? []
    }
    private var pictureFrame: PictureFrame { PictureFrame(screen: screen, aspect: model.pictureAspect) }

    private var isLandscape: Bool { screen.width > screen.height }

    private var needsPreview: Bool { showControls && model.isSettled }

    /// While true the controls stay on the screen.
    private var holdsControls: Bool {
        scrubbing != nil || showMenu || showTags || editing.renaming != nil || model.hasEnded || model.hasFailed
    }

    /// Everything on the screen, with what belongs to the tags.
    private var stage: some View {
        ZStack {
            // VLC draws only into a view that is on the screen; the black hides it until a drag shows it.
            if scrubbing == nil {
                BorrowedSurface(view: preview.surface)
                    .frame(width: AppConfig.previewWidth, height: AppConfig.previewWidth * 9 / 16)
                    .accessibilityHidden(true)
            }
            Color.black.ignoresSafeArea()
            VideoSurface(view: model.surface)
                .scaleEffect(zoom.scale)
                .offset(zoom.offset)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            gestures
            notice
            HStack(spacing: 12) {
                controls
                if showTags, isLandscape {
                    tagPanel
                        .frame(width: AppConfig.tagPanelWidth)
                        .glassEffect(.regular, in: .rect(cornerRadius: 28))
                        .transition(.sliding(from: .trailing, reduced: reducesMotion))
                }
            }
            .padding()
            savedNote
        }
        .tagEditing($editing)
        // Turned upright the panel would cover the picture; a sheet leaves it free.
        .sheet(isPresented: Binding(
            get: { showTags && !isLandscape }, set: { if !$0, !isLandscape { showTags = false } })
        ) {
            tagPanel
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .animation(.snappy, value: savedTag)
        .task(id: savedTag) {
            guard savedTag != nil else { return }
            try? await Task.sleep(for: .seconds(AppConfig.tagToastTime))
            if !Task.isCancelled { savedTag = nil }
        }
    }

    var body: some View {
        stage
            .foregroundStyle(.white)
            .tint(.white)
            .preferredColorScheme(.dark)
            .statusBarHidden(!showControls)
            .persistentSystemOverlays(showControls ? .automatic : .hidden)
            .onAppear(perform: start)
            .onDisappear {
                hideTask?.cancel()
                swipeHold?.cancel()
                saveProgress()
                preview.stop()
                model.stop()
                ScreenOrientation.release()
            }
            .onChange(of: needsPreview) { _, isNeeded in
                if isNeeded {
                    preview.warmUp(item, map: model.seekMap, ms: model.positionMs)
                } else {
                    preview.rest()
                }
            }
            .task(id: showControls || scrubbing != nil) {
                guard !showControls, scrubbing == nil else { return }
                try? await Task.sleep(for: .seconds(AppConfig.previewIdleTime))
                if !Task.isCancelled { preview.closeIfIdle() }
            }
            .task { thumbnail = await thumbnails.storedPicture(for: item.source) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                preview.closeIfIdle()
            }
            .onChange(of: model.pictureAspect) { turnToFit() }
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
            .sensoryFeedback(.success, trigger: savedCount)
            .sensoryFeedback(.selection, trigger: swipeTicks)
    }

    // MARK: Tags

    private var tagPanel: some View {
        TagPanel(
            moments: moments, item: item, positionMs: model.positionMs, seek: { model.seek(toMs: $0) },
            close: { withAnimation(.snappy) { showTags = false } })
    }

    private func addTag() {
        let added = store.change {
            $0.add(ms: model.positionMs, to: item.source, title: item.title, lengthMs: model.lengthMs)
        }
        savedCount += 1
        savedTag = moments.first { $0.id == added.tag.id }
        if added.isNew { Task { await tagPictures.takeSnapshot(for: added.tag.id, from: model) } }
    }

    @ViewBuilder private var savedNote: some View {
        if let savedTag {
            VStack {
                GlassToast(text: "\(Clock.text(savedTag.tag.ms)) 저장됨", action: "이름 붙이기") {
                    // Only one sheet at a time.
                    if !isLandscape { showTags = false }
                    editing.renaming = savedTag
                    self.savedTag = nil
                } picture: {
                    SavedPicture(moment: savedTag, item: item).id(savedTag.id)
                }
                Spacer()
            }
            // Below the top bar.
            .padding(.top, showControls ? 68 : 8)
            .transition(.sliding(from: .top, reduced: reducesMotion))
        }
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
        turnToFit()
        fills = playback.fillsScreen
        model.start(known, fromMs: startMs, rate: playback.rate)
        scheduleHide()
    }

    /// Until the shape is known the video is taken for a wide one, as almost all are.
    private func turnToFit() {
        guard playback.turnsToLandscape, !isTurnedByHand else { return }
        let isTall = model.pictureAspect > 0 && model.pictureAspect < 1
        ScreenOrientation.lock(isTall ? .portrait : .landscape)
    }

    private func turnByHand() {
        isTurnedByHand = true
        ScreenOrientation.lock(isLandscape ? .portrait : .landscape)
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
            dragged: { drag, step, total, finger, since in
                switch drag {
                case .pan:
                    var moved = zoom
                    moved.offset.width += step.width
                    moved.offset.height += step.height
                    zoom = pictureFrame.clamped(moved)
                case .seek:
                    if swipe == nil { beginSwipe(at: since) }
                    changeSwipe {
                        $0.move(
                            step: step.width, total: total.width, x: finger.x, width: screen.width,
                            at: ProcessInfo.processInfo.systemUptime)
                    }
                }
            },
            dragEnded: { drag, isCompleted in
                guard drag == .seek else { return }
                swipeHold?.cancel()
                swipe = nil
                endScrubbing(seeks: isCompleted)
            }
        )
        .onGeometryChange(for: CGSize.self) { $0.size } action: { screen = $0 }
        .ignoresSafeArea()
        .accessibilityLabel("영상 화면")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggleControls() }
    }

    private func toggleControls() {
        if showTags {
            withAnimation(.snappy) { showTags = false }
            return
        }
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

    /// Counted from when the finger came down: a flick can be over after two or three events.
    private func beginSwipe(at time: TimeInterval) {
        swipe = SwipeSeek(
            fromMs: Double(model.positionMs), lengthMs: Double(model.lengthMs), at: time)
        // A finger resting at the edge sends no events.
        swipeHold = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(AppConfig.swipeHoldInterval))
                if !Task.isCancelled { changeSwipe { $0.hold(seconds: AppConfig.swipeHoldInterval) } }
            }
        }
    }

    private func changeSwipe(_ change: (inout SwipeSeek) -> Void) {
        guard var next = swipe else { return }
        let old = next.ms
        change(&next)
        guard next != swipe else { return }
        swipe = next
        if SwipeSeek.isNoticeable(
            from: old, to: next.ms, marks: tags.map { Double($0.ms) }, lengthMs: next.lengthMs) { swipeTicks += 1 }
        scrub(to: next.ms)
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
        if model.isWaiting, !showControls, scrubbing == nil {
            ProgressView().controlSize(.large).allowsHitTesting(false)
        }
    }

    // MARK: Controls

    private var controls: some View {
        let isScrubbing = scrubbing != nil
        return GlassEffectContainer(spacing: 4) {
            VStack(alignment: .leading, spacing: 6) {
                if showControls, !isScrubbing { topBar }
                if model.hasFailed {
                    failure
                } else if showStats {
                    StatsPanel(model: model, isWide: isLandscape)
                }
                Spacer(minLength: 0)
                if showControls, !isScrubbing { transport }
                Spacer(minLength: 0)
                if showControls || isScrubbing { bottomBar }
            }
        }
    }

    private var failure: some View {
        Label("재생하지 못했습니다. 설정 → 진단에서 로그를 확인하세요.", systemImage: "exclamationmark.triangle")
            .font(.subheadline)
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .allowsHitTesting(false)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: { Image(systemName: "xmark") }
                .buttonStyle(GlassCircleStyle())
                .accessibilityLabel("닫기")
            Text(VideoName(item.title).title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .glassEffect(.regular, in: .capsule)
            Spacer(minLength: 0)
            Button { act(turnByHand) } label: {
                Image(systemName: isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate")
            }
            .buttonStyle(GlassCircleStyle())
            .accessibilityLabel(isLandscape ? "세로로 돌리기" : "가로로 돌리기")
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
                    if !tags.isEmpty { tagsButton }
                    Spacer(minLength: 0)
                    Button { act(addTag) } label: {
                        Image(systemName: "bookmark").symbolEffect(.bounce, value: reducesMotion ? 0 : savedCount)
                    }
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
            let reach = Double(AppConfig.tagMarkReach / max(1, area.size.width - 2 * inset)) * Double(model.lengthMs)
            SeekPreview(
                preview: preview, placeholder: thumbnail, ms: Int32(ms), fromMs: model.positionMs,
                tag: tags.nearest(to: ms, within: reach))
                .fixedSize()
                .position(
                    x: min(max(knob, half), max(half, area.size.width - half)),
                    y: area.size.height / 2)
        }
        .frame(height: SeekPreview.height)
    }

    private var tagsButton: some View {
        Button { act { withAnimation(.snappy) { showTags.toggle() } } } label: {
            HStack(spacing: 6) {
                Image(systemName: "bookmark.fill").foregroundStyle(TagStyle.accent)
                Text("\(tags.count)").monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14)
            .frame(minWidth: 44, minHeight: 44)
            .glassEffect(.regular.interactive(), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("태그 \(tags.count)개 보기")
    }

    private var tagMarks: some View {
        GeometryReader { area in
            if model.lengthMs > 0 {
                ForEach(tags) { tag in
                    let share = min(1, CGFloat(tag.ms) / CGFloat(model.lengthMs))
                    Capsule()
                        .fill(TagStyle.accent)
                        .frame(width: 4, height: 7)
                        .position(
                            x: Self.knobInset + share * (area.size.width - 2 * Self.knobInset),
                            // Above the track, where the knob does not hide them.
                            y: area.size.height / 2 - 10)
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

/// The small picture in the note about a new tag.
private struct SavedPicture: View {
    let moment: TagMoment
    let item: PlayItem
    @State private var picture: UIImage?

    var body: some View {
        TagPicture(moment: moment, item: item, picture: $picture)
            .frame(width: 64)
            .clipShape(.rect(cornerRadius: 8))
    }
}
