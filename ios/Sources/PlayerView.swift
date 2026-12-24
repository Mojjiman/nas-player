import SwiftUI

/// Holds the video being watched, which can be changed for another one from the same folder.
struct PlayerScreen: View {
    @State private var item: PlayItem
    /// The button was used: the shape of the picture no longer decides, also for the videos after this one.
    @State private var isTurnedByHand = false
    @StateObject private var folder = FolderLoader()

    init(first: PlayItem) { _item = State(initialValue: first) }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // A new video starts with a new player and a clean screen.
            PlayerView(item: item, folder: folder, play: { item = $0 }, isTurnedByHand: $isTurnedByHand).id(item.id)
        }
        // Here, because the next video begins before the last one has gone.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            ScreenOrientation.release()
        }
    }
}

struct PlayerView: View {
    private enum Panel { case tags, videos }

    let item: PlayItem
    /// The folder of the video, read when its list is opened.
    let folder: FolderLoader
    let play: (PlayItem) -> Void
    @Binding var isTurnedByHand: Bool
    @StateObject private var model = PlayerModel()
    /// For recordings on the NAS; everything else has the small picture of `preview`.
    @StateObject private var reader = ScrubReader()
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
    /// Where the video was when the drag began; during it the video itself may move on.
    @State private var dragFromMs: Int32 = 0
    /// The picture from the lists, until the preview has its own.
    @State private var thumbnail: UIImage?
    /// How far the finger was pulled up from the seek bar.
    @State private var pull = CancelPull()
    /// What the taps on one side have added up to, while that is shown.
    @State private var skips: SkipSeries?
    /// A finger rests on the picture and the video runs faster.
    @State private var isHurrying = false
    /// The scale is shown while two fingers change it and a moment longer.
    @State private var showsZoom = false
    @State private var isPinching = false
    /// The brightness, while a finger changes it and a moment longer.
    @State private var brightness: BrightnessDrag?
    @State private var isBrightening = false
    @State private var swipe: SwipeSeek?
    @State private var swipeHold: Task<Void, Never>?
    /// Runs while the finger rests during a drag.
    @State private var restTask: Task<Void, Never>?
    /// Changes when a swipe passes a tag or reaches an end, for a light tick.
    @State private var swipeTicks = 0
    @State private var hideTask: Task<Void, Never>?
    @State private var panel: Panel?
    @State private var editing = TagEditing()
    /// The tag just made, while its note is shown.
    @State private var savedTag: TagMoment?
    @State private var savedCount = 0
    /// The tag whose stretch is still without an end.
    @State private var openRange: UUID?
    @State private var repeated: RangeRepeat?
    /// The key frame before the stretch, once it is found. nil until then.
    @State private var repeatPlace: SeekPlace?
    /// The way to a tag, from the tap until the next jump.
    private struct Goal: Equatable {
        let ms: Int32
        /// `jumps` of the player for which this holds.
        let jump: Int
        var isOnTheWay = true
    }

    @State private var goal: Goal?
    /// Where a tag button has just gone, while that is shown.
    @State private var jumpedTag: TimeTag?
    /// Starts by itself in a moment.
    @State private var upNext: PlayItem?
    /// What became of saving the scene, while that is shown.
    @State private var sceneNote: SceneSaver.Outcome?
    @State private var isSavingScene = false
    @State private var zoom = PictureZoom()
    /// Kept apart from `zoom`, so that turning the phone fills the new shape again.
    @State private var fills = false
    @State private var screen = CGSize.zero
    /// Where the seek bar's line is, for the preview above it.
    @State private var track = CGRect.zero
    /// The app is not on the screen, or has not opened the video again yet.
    @State private var isAway = false
    @AppStorage("showsRemainingTime") private var showsRemaining = true
    private static let bottomSpace = "bottomBar"
    /// Around the controls and between them and the tag panel.
    private static let margin: CGFloat = 16
    private static let panelGap: CGFloat = 12

    private var tags: [TimeTag] { store.library.video(for: item.source)?.tags ?? [] }
    private var moments: [TagMoment] {
        store.library.video(for: item.source).map { video in
            video.tags.map { TagMoment(tag: $0, video: video) }
        } ?? []
    }
    /// Of the picture on the screen, which can be one the user stepped to.
    private var shownMs: Int32 { reader.step?.ms ?? model.positionMs }
    /// Where the user is among the tags: a jump to a tag ends on the key frame before it.
    private var tagMs: Int32 {
        guard let goal, goal.jump == model.jumps else { return shownMs }
        let isBefore = shownMs < goal.ms && shownMs >= goal.ms - AppConfig.repeatEarlyMs
        return goal.isOnTheWay || isBefore ? goal.ms : shownMs
    }
    private var showsSteps: Bool { reader.canStep && model.isSettled && !model.isPlaying && !isAway }
    private var showsTagNote: Bool { savedTag != nil || (showControls && (openRange != nil || repeated != nil)) }
    private var pictureFrame: PictureFrame { PictureFrame(screen: screen, aspect: model.pictureAspect) }

    /// Letting go now changes nothing.
    private var isCancelling: Bool { pull.isActive }

    private var isLandscape: Bool { screen.width > screen.height }

    private var needsPreview: Bool { showControls && model.isSettled && !isAway }

    /// Pictures of other videos are fetched only while they are shown and the video itself lacks nothing.
    private var fetchesPictures: Bool {
        upNext != nil || (panel == .videos && !model.isWaiting && scrubbing == nil && !isAway)
    }

    /// The user is busy with something else than waiting for the next video.
    private var isOccupied: Bool {
        scrubbing != nil || showMenu || panel != nil || editing.renaming != nil || isAway || !model.hasEnded
    }

    private var isNeededNow: Bool { needsPreview || scrubbing != nil }

    /// While true the controls stay on the screen.
    private var holdsControls: Bool {
        scrubbing != nil || showMenu || panel != nil || editing.renaming != nil || model.hasEnded || model.hasFailed
            || reader.step != nil
    }

    /// Everything on the screen, with what belongs to the tags.
    private var layers: some View {
        ZStack {
            // VLC draws only into a view that is on the screen; the black hides it until a drag shows it.
            if scrubbing == nil {
                BorrowedSurface(view: preview.surface)
                    .frame(width: AppConfig.previewWidth, height: AppConfig.previewWidth * 9 / 16)
                    .accessibilityHidden(true)
            }
            Color.black.ignoresSafeArea()
            ZStack {
                VideoSurface(view: model.surface)
                if scrubbing != nil {
                    if reader.isUsable, let picture = reader.picture { scrubPicture(picture.image) }
                } else if let step = reader.step {
                    scrubPicture(step.image)
                }
                // Darker with every point the finger goes up.
                Color.black
                    .opacity(isCancelling ? 0.6 : 0.35 * pull.share)
                    .animation(.smooth(duration: 0.25), value: pull)
            }
            .scaleEffect(zoom.scale)
            .offset(zoom.offset)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            gestures
            notice
            touchNotes
            if let upNext {
                centred { NextVideoCard(item: upNext, play: { change(to: upNext) }, cancel: { self.upNext = nil }) }
            } else if showControls, scrubbing == nil {
                centred { transport }
            }
            HStack(spacing: Self.panelGap) {
                controls
                if let panel, isLandscape {
                    list(panel)
                        .frame(width: AppConfig.tagPanelWidth)
                        .glassEffect(.regular, in: .rect(cornerRadius: 28))
                        .transition(.sliding(from: .trailing, reduced: reducesMotion))
                }
            }
            .padding(Self.margin)
            tagNote
        }
        .tagEditing($editing)
        // Turned upright the panel would cover the picture; a sheet leaves it free.
        .sheet(isPresented: Binding(
            get: { panel != nil && !isLandscape }, set: { if !$0, !isLandscape { panel = nil } })
        ) {
            if let panel {
                list(panel)
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
        }
    }

    /// The layers with what changes on them by itself.
    private var stage: some View {
        layers
            .animation(.snappy, value: savedTag)
            .animation(.snappy, value: openRange)
            .animation(.snappy, value: repeated)
            .task(id: savedTag) {
                guard savedTag != nil else { return }
                try? await Task.sleep(for: .seconds(AppConfig.tagToastTime))
                if !Task.isCancelled { savedTag = nil }
            }
            .animation(.snappy, value: skips == nil)
            .animation(.snappy, value: isHurrying)
            .animation(.snappy, value: showsZoom)
            .task(id: isPinching) {
                guard !isPinching, showsZoom else { return }
                try? await Task.sleep(for: .seconds(AppConfig.zoomNoteTime))
                if !Task.isCancelled { showsZoom = false }
            }
            .task(id: skips) {
                guard skips != nil else { return }
                try? await Task.sleep(for: .seconds(AppConfig.tapSeriesGap))
                if !Task.isCancelled { skips = nil }
            }
            .animation(.snappy, value: sceneNote)
            .task(id: sceneNote) {
                guard sceneNote != nil else { return }
                try? await Task.sleep(for: .seconds(AppConfig.sceneNoteTime))
                if !Task.isCancelled { sceneNote = nil }
            }
            .onChange(of: model.hasEnded) { _, hasEnded in
                guard hasEnded else { return }
                if repeated == nil { findNext() } else { playAgain() }
            }
            .onChange(of: isOccupied) { _, isOccupied in if isOccupied { upNext = nil } }
            .onChange(of: fetchesPictures) { _, fetches in thumbnails.isPaused = !fetches }
            .sensoryFeedback(.impact, trigger: isHurrying) { _, isHurrying in isHurrying }
            .sensoryFeedback(.impact, trigger: isCancelling)
    }

    /// The stage with stepping and repeating.
    private var show: some View {
        stage
            .onChange(of: model.isPlaying) { _, isPlaying in if isPlaying { reader.endSteps() } }
            .onChange(of: model.jumps) { reader.endSteps() }
            .onChange(of: model.positionMs) { watchRepeat() }
            .onChange(of: model.isSettled) { findRepeatPlace() }
            .onChange(of: tags) { tagsChanged() }
            .animation(.snappy, value: jumpedTag)
            .task(id: jumpedTag) {
                guard jumpedTag != nil else { return }
                try? await Task.sleep(for: .seconds(AppConfig.tagJumpNoteTime))
                if !Task.isCancelled { jumpedTag = nil }
            }
    }

    var body: some View {
        show
            .foregroundStyle(.white)
            .tint(.white)
            .preferredColorScheme(.dark)
            .statusBarHidden(!showControls)
            .persistentSystemOverlays(showControls ? .automatic : .hidden)
            .onAppear(perform: start)
            .onDisappear {
                hideTask?.cancel()
                swipeHold?.cancel()
                restTask?.cancel()
                saveProgress()
                preview.stop()
                reader.stop()
                model.stop()
            }
            .onChange(of: needsPreview) { _, isNeeded in
                if isNeeded {
                    warmUp()
                } else {
                    preview.rest()
                }
            }
            .onChange(of: reader.isUsable) { _, isUsable in
                guard !isUsable, isNeededNow else { return }
                // It could not read this file: the drag goes on with the other kind of preview.
                if let scrubbing {
                    preview.begin(item, map: model.seekMap)
                    preview.show(ms: Int32(scrubbing))
                } else {
                    warmUp()
                }
            }
            .task(id: showControls || scrubbing != nil) {
                guard !showControls, scrubbing == nil else { return }
                try? await Task.sleep(for: .seconds(AppConfig.previewIdleTime))
                guard !Task.isCancelled else { return }
                preview.closeIfIdle()
                reader.hangUp()
            }
            .task { thumbnail = await thumbnails.storedScene(for: item.source) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                preview.closeIfIdle()
                reader.forget()
            }
            .onChange(of: model.pictureAspect) { turnToFit() }
            .onChange(of: model.lengthMs) { _, length in
                store.change { _ = $0.opened(item.source, title: item.title, lengthMs: length) }
            }
            .onChange(of: model.positionMs / AppConfig.progressSaveIntervalMs) { saveProgress() }
            .onChange(of: scenePhase) { _, phase in phaseChanged(to: phase) }
            .onChange(of: holdsControls) { _, holds in
                if holds { showControls = showControls || scrubbing == nil }
                scheduleHide()
            }
            .onChange(of: pictureFrame) { zoom = fills ? filled : pictureFrame.clamped(zoom) }
            .sensoryFeedback(.success, trigger: savedCount)
            .sensoryFeedback(.selection, trigger: swipeTicks)
    }

    /// Control Center or a banner only makes the app inactive; that must not stop the video.
    private func phaseChanged(to phase: ScenePhase) {
        if phase != .active { saveProgress() }
        if phase == .background {
            isAway = true
            swipeHold?.cancel()
            swipe = nil
            if scrubbing != nil { endScrubbing(seeks: false) }
            hold(false)
            model.leave()
            preview.stop()
            reader.hangUp()
        } else if phase == .active, isAway {
            model.comeBack()
            isAway = false
        }
    }

    // MARK: Tags

    private var tagPanel: some View {
        TagPanel(
            moments: moments, item: item, positionMs: tagMs, repeatedID: repeated?.tagID, seek: go,
            repeats: toggleRepeat, close: closePanel)
    }

    @ViewBuilder private func list(_ panel: Panel) -> some View {
        switch panel {
        case .tags: tagPanel
        case .videos: VideoPanel(folder: folder, item: item, play: change, close: closePanel)
        }
    }

    private func change(to next: PlayItem) {
        // A sheet would outlive the screen that shows it.
        panel = nil
        play(next)
    }

    /// By the order of the list, so that it is the one below in there.
    private func findNext() {
        guard playback.playsNext, case .smb = item.source, !isOccupied else { return }
        let url = item.url.deletingLastPathComponent()
        guard folder.isLoaded(url) else {
            return folder.load(url, serverID: item.source.serverID, options: item.options) {
                if folder.isLoaded(url) { offerNext() }
            }
        }
        offerNext()
    }

    private func offerNext() {
        guard !isOccupied else { return }
        let videos = playback.listRules.arranged(folder.entries, history: watched.history, current: item.source)
        guard let place = videos.firstIndex(where: { $0.source == item.source }), place + 1 < videos.count else { return }
        upNext = videos[place + 1].playItem(options: item.options)
    }

    private func saveScene() {
        guard !isSavingScene else { return }
        isSavingScene = true
        let visible = pictureFrame.visible(zoom), aspect = model.pictureAspect, step = reader.step
        Task {
            // First the picture: the question about the permission would let the video run on.
            let whole: UIImage? = if let step { step.image } else { await model.picture() }
            sceneNote = await SceneSaver.save(whole, visible: visible, aspect: aspect)
            isSavingScene = false
        }
    }

    private func toggle(_ next: Panel) { withAnimation(.snappy) { panel = panel == next ? nil : next } }

    private func closePanel() { withAnimation(.snappy) { panel = nil } }

    private func addTag() {
        let step = reader.step
        let added = store.change {
            $0.add(ms: shownMs, to: item.source, title: item.title, lengthMs: model.lengthMs)
        }
        showSaved(added.tag.id)
        guard added.isNew else { return }
        Task {
            let whole: UIImage? = if let step { step.image } else { await model.picture(width: AppConfig.tagPictureWidth) }
            await tagPictures.keep(whole, for: added.tag.id)
        }
    }

    private func showSaved(_ id: UUID) {
        savedCount += 1
        savedTag = moments.first { $0.id == id }
    }

    private func endRange(_ id: UUID) {
        guard store.change({ $0.setEnd(id, toMs: shownMs) }) else { return }
        openRange = nil
        showSaved(id)
    }

    private func jump(to tag: TimeTag) {
        go(toMs: tag.ms)
        jumpedTag = tag
    }

    /// By its time alone a jump in a recording can end up seconds behind the tag. So the key frame before it is
    /// looked for first.
    private func go(toMs ms: Int32) {
        let wish = Goal(ms: ms, jump: model.jumps)
        goal = wish
        func leave(_ place: SeekPlace?) {
            // Meanwhile the user may have gone somewhere else.
            guard goal == wish, wish.jump == model.jumps, scrubbing == nil else { return }
            model.seek(toMs: place?.ms ?? ms, position: place?.position)
            goal = Goal(ms: ms, jump: model.jumps, isOnTheWay: false)
        }
        reader.findKey(beforeMs: ms, map: model.seekMap, found: leave)
        guard goal == wish else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(AppConfig.tagKeyPatience))
            leave(nil)
        }
    }

    // MARK: Repeating

    private func toggleRepeat(_ tag: TimeTag) {
        guard repeated?.tagID != tag.id, let range = RangeRepeat(tag) else { return repeated = nil }
        repeated = range
        repeatPlace = nil
        findRepeatPlace()
        if !model.isPlaying {
            reader.endSteps()
            model.togglePlay()
        }
        go(toMs: range.startMs)
    }

    /// By its time alone a jump in a recording can miss the first seconds of the stretch.
    private func findRepeatPlace() {
        guard let repeated, repeatPlace == nil, model.isSettled else { return }
        reader.findKey(beforeMs: repeated.startMs, map: model.seekMap) { place in
            if self.repeated == repeated { repeatPlace = place }
        }
    }

    private func watchRepeat() {
        let isOnTheWay = goal.map { $0.isOnTheWay && $0.jump == model.jumps } ?? false
        guard let repeated, scrubbing == nil, model.isAtUserPosition, !isOnTheWay else { return }
        switch repeated.verdict(at: model.positionMs) {
        case .inside: break
        case .over: if model.isPlaying { playAgain() }
        case .left: self.repeated = nil
        }
    }

    private func playAgain() {
        guard let repeated else { return }
        model.seek(toMs: repeatPlace?.ms ?? repeated.startMs, position: repeatPlace?.position)
    }

    /// The tags in use here may have been changed or deleted in the list.
    private func tagsChanged() {
        if let openRange, !tags.contains(where: { $0.id == openRange && $0.endMs == nil }) { self.openRange = nil }
        if let repeated { self.repeated = tags.first { $0.id == repeated.tagID }.flatMap(RangeRepeat.init) }
    }

    // MARK: Single pictures

    private func step(_ count: Int) {
        reader.step(by: count, fromMs: model.positionMs, map: model.seekMap) {
            await model.picture(width: CGFloat(PictureMatch.width))
        }
    }

    private func togglePlay() {
        if let step = reader.step, abs(step.ms - model.positionMs) > AppConfig.stepAwayMs {
            model.seek(toMs: step.key.ms, position: step.key.position)
        }
        reader.endSteps()
        model.togglePlay()
    }

    @ViewBuilder private var tagNote: some View {
        if showsTagNote {
            VStack {
                if let savedTag {
                    savedNote(savedTag)
                } else if let openRange, let tag = tags.first(where: { $0.id == openRange }) {
                    GlassToast(
                        text: "\(Clock.text(tag.ms))부터", action: "여기까지", isEnabled: tag.canEnd(atMs: shownMs),
                        act: { endRange(openRange) }, second: ToastAction(title: "취소") { self.openRange = nil }
                    ) {
                        Image(systemName: "arrow.right.to.line").foregroundStyle(TagStyle.accent).accessibilityHidden(true)
                    }
                } else if let repeated {
                    GlassToast(
                        text: Clock.text(repeated.startMs) + "–" + Clock.text(repeated.endMs), action: "반복 끝내기",
                        act: { self.repeated = nil }
                    ) {
                        Image(systemName: "repeat").foregroundStyle(TagStyle.accent).accessibilityHidden(true)
                    }
                }
                Spacer()
            }
            // Below the top bar.
            .padding(.top, showControls ? 68 : 8)
            .transition(.sliding(from: .top, reduced: reducesMotion))
        }
    }

    private func savedNote(_ saved: TagMoment) -> some View {
        let tag = saved.tag
        let second = tag.endMs == nil
            ? ToastAction(title: "구간 시작") {
                openRange = tag.id
                savedTag = nil
            }
            : ToastAction(title: "반복") {
                toggleRepeat(tag)
                savedTag = nil
            }
        return GlassToast(
            text: tag.timeText, action: "이름",
            act: {
                // Only one sheet at a time.
                if !isLandscape { panel = nil }
                editing.renaming = saved
                savedTag = nil
            },
            second: second
        ) {
            SavedPicture(moment: saved, item: item).id(saved.id)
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
        // Until the list of videos is opened, also when this one was chosen from it.
        thumbnails.isPaused = true
        model.otherReaders = { [weak preview] in preview?.summary ?? "" }
        reader.use(item)
        repeated = item.repeats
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
            doubleTapped: doubleTapped,
            tappedAgain: { skip(isForward: skips?.isForward) },
            held: hold,
            pinched: { factor, middle, moved in
                isPinching = true
                showsZoom = true
                zoom = pictureFrame.pinched(zoom, by: factor, at: middle, moved: moved)
            },
            pinchEnded: {
                isPinching = false
                let snapped = pictureFrame.snapped(zoom)
                withAnimation { zoom = snapped }
                fills = !snapped.isFit && snapped.scale == pictureFrame.fillScale
            },
            dragKind: dragKind,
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
                case .brightness:
                    brighten(step: step.height)
                }
            },
            dragEnded: { drag, isCompleted in
                if drag == .brightness { isBrightening = false }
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

    /// Where there is nothing left to pan, a drag does the same as on the whole picture.
    private func dragKind(_ isHorizontal: Bool, _ start: CGPoint) -> PictureGestures.Drag? {
        let reach = pictureFrame.reach(at: zoom.scale)
        guard zoom.isFit || (isHorizontal ? reach.width : reach.height) < 1 else { return .pan }
        if isHorizontal { return model.lengthMs > 0 ? .seek : nil }
        let isBrightness = BrightnessDrag.begins(
            x: start.x, y: start.y, width: screen.width, height: screen.height)
        if isBrightness { return .brightness }
        return zoom.isFit ? nil : .pan
    }

    private func brighten(step: CGFloat) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let display = scenes.first?.screen else { return }
        // Asked anew for every drag: it may have been changed elsewhere since the last one.
        var next = BrightnessDrag(from: display.brightness)
        if isBrightening, let brightness { next = brightness }
        isBrightening = true
        next.move(step: step)
        brightness = next
        display.brightness = next.level
    }

    private func toggleControls() {
        if panel != nil { return closePanel() }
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

    private func doubleTapped(at point: CGPoint, width: CGFloat) -> Bool {
        guard let isForward = SkipSeries.isForward(x: point.x, width: width) else {
            toggleZoom()
            return false
        }
        skips = nil
        skip(isForward: isForward)
        return true
    }

    private func skip(isForward: Bool?) {
        guard let isForward else { return }
        var next = skips ?? SkipSeries(isForward: isForward)
        next.add(playback.skipSeconds)
        skips = next
        model.skip(seconds: Int32(isForward ? playback.skipSeconds : -playback.skipSeconds))
        scheduleHide()
    }

    /// Only a video that runs can run faster.
    private func hold(_ isResting: Bool) {
        guard isResting != isHurrying, !isResting || (model.isPlaying && scrubbing == nil) else { return }
        isHurrying = isResting
        model.hurry(isResting ? playback.holdRate : nil)
    }

    /// The jump waits until the finger comes back down or is lifted.
    private func setPull(_ value: CancelPull) {
        pull = value
        if value.isActive { restTask?.cancel() }
    }

    private func scrub(to ms: Double) {
        let clamped = min(max(0, ms), Double(model.lengthMs))
        guard clamped != scrubbing else { return }
        if scrubbing == nil {
            dragFromMs = model.positionMs
            if reader.isUsable { reader.begin(map: model.seekMap) } else { preview.begin(item, map: model.seekMap) }
        }
        scrubbing = clamped
        if reader.isUsable { reader.show(ms: Int32(clamped)) } else { preview.show(ms: Int32(clamped)) }
        restTask?.cancel()
        restTask = Task { @MainActor in
            let delay = reader.isUsable ? AppConfig.holdDelayWhileReading : AppConfig.holdDelay
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { model.hold(at: place(ofMs: Int32(clamped))) }
        }
    }

    private func endScrubbing(seeks: Bool) {
        restTask?.cancel()
        let targetMs = seeks ? scrubbing.map { Int32($0) } : nil
        model.letGo(at: targetMs.map(place), picture: targetMs.flatMap(lastPicture))
        // After giving up, the scene from before fades back in.
        withAnimation(seeks ? nil : .smooth(duration: 0.3)) {
            scrubbing = nil
            pull = CancelPull()
        }
        preview.end()
        reader.end()
    }

    /// The very place of the picture on the screen, so that the video goes on from exactly there.
    private func place(ofMs ms: Int32) -> SeekPlace {
        guard reader.isUsable, let picture = reader.picture, picture.targetMs == ms, isClose(picture) else {
            return SeekPlace(ms: ms)
        }
        return SeekPlace(ms: picture.ms, position: picture.position)
    }

    /// With key frames far apart the picture can be from quite another place. Then the time under the finger
    /// counts, if VLC can go there; in MPEG-TS it cannot.
    private func isClose(_ picture: ScrubReader.Picture) -> Bool {
        picture.position != nil || abs(picture.ms - picture.targetMs) < AppConfig.coverToleranceMs
    }

    /// What was seen last during the drag, if it belongs to the place of letting go.
    private func lastPicture(forMs ms: Int32) -> UIView? {
        guard reader.isUsable else { return preview.lastPicture }
        guard let picture = reader.picture, abs(picture.targetMs - ms) < AppConfig.coverToleranceMs, isClose(picture),
              model.pictureAspect > 0 else { return nil }
        let view = UIImageView(image: picture.image)
        // The pixels of the file may not be square.
        view.frame.size.width = view.frame.height * model.pictureAspect
        return view
    }

    private func warmUp() {
        if reader.isUsable {
            reader.warmUp(map: model.seekMap, ms: model.positionMs)
        } else {
            preview.warmUp(item, map: model.seekMap, ms: model.positionMs)
        }
    }

    private func scrubPicture(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .aspectRatio(model.pictureAspect > 0 ? model.pictureAspect : 16.0 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var notice: some View {
        if model.isWaiting, !showControls, scrubbing == nil {
            centred { ProgressView().controlSize(.large) }.allowsHitTesting(false)
        }
    }

    /// What a finger on the picture is doing.
    @ViewBuilder private var touchNotes: some View {
        if let skips {
            Label("\(skips.seconds)초", systemImage: skips.isForward ? "forward.fill" : "backward.fill")
                .font(.title3.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
                .touchNote()
                .frame(maxWidth: .infinity, alignment: skips.isForward ? .trailing : .leading)
                .padding(.horizontal, 48)
                .accessibilityLabel("\(skips.seconds)초 \(skips.isForward ? "앞으로" : "뒤로")")
        }
        if let jumpedTag, !showsTagNote, sceneNote == nil, brightness == nil {
            Label(jumpedTag.name.isEmpty ? jumpedTag.timeText : jumpedTag.name, systemImage: "bookmark.fill")
                .font(.subheadline.weight(.medium).monospacedDigit())
                .lineLimit(1)
                .touchNote()
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, showControls ? 68 : 16)
        }
        if let sceneNote {
            Label(sceneNote.text, systemImage: sceneNote.symbol)
                .font(.subheadline.weight(.medium))
                .touchNote()
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, showControls ? 68 : 16)
        }
        if let brightness {
            BrightnessNote(level: brightness.level)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, showControls ? 68 : 16)
                .task(id: isBrightening) {
                    guard !isBrightening else { return }
                    try? await Task.sleep(for: .seconds(AppConfig.brightnessNoteTime))
                    if !Task.isCancelled { withAnimation(.snappy) { self.brightness = nil } }
                }
        }
        if showsZoom, !isHurrying, sceneNote == nil, brightness == nil {
            Label("\(Double(zoom.scale).formatted(.number.precision(.fractionLength(1))))배", systemImage: "magnifyingglass")
                .font(.headline.monospacedDigit())
                .touchNote()
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, showControls ? 68 : 16)
        }
        if isHurrying {
            Label(PlaybackSettings.rateText(playback.holdRate), systemImage: "forward.fill")
                .font(.headline.monospacedDigit())
                .touchNote()
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, showControls ? 68 : 16)
        }
    }

    // MARK: Controls

    /// Puts something into the middle of the whole screen, not of the safe area, whatever the bars take up.
    /// Beside the open tag panel it is the middle of what is left.
    private func centred(@ViewBuilder _ content: () -> some View) -> some View {
        let content = content()
        return GeometryReader { area in
            let insets = area.safeAreaInsets
            let right = panel != nil && isLandscape
                ? area.size.width - Self.margin - AppConfig.tagPanelWidth - Self.panelGap
                : area.size.width + insets.trailing
            content.position(x: (right - insets.leading) / 2, y: (area.size.height + insets.bottom - insets.top) / 2)
        }
    }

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
                if showControls || isScrubbing { bottomBar }
            }
        }
    }

    private var failure: some View {
        HStack(spacing: 12) {
            Label("재생하지 못했습니다. 설정 → 진단에서 로그를 확인하세요.", systemImage: "exclamationmark.triangle")
                .font(.subheadline)
            Button { act { model.togglePlay() } } label: {
                Text("다시 시도").font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 2)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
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
        HStack(spacing: showsSteps ? 18 : 36) {
            Button { act { model.skip(seconds: -Int32(playback.skipSeconds)) } } label: {
                Image(systemName: "gobackward.\(playback.skipSeconds)")
            }
            .buttonStyle(GlassCircleStyle(size: 56, font: .title2))
            .accessibilityLabel("\(playback.skipSeconds)초 뒤로")
            if showsSteps { stepButton(-1, "backward.frame.fill", "한 장 뒤로") }
            Button { act(togglePlay) } label: {
                if model.isWaiting {
                    ProgressView()
                } else {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                }
            }
            .buttonStyle(GlassCircleStyle(size: 72, font: .largeTitle))
            .accessibilityLabel(model.isPlaying ? "일시정지" : "재생")
            if showsSteps { stepButton(1, "forward.frame.fill", "한 장 앞으로") }
            Button { act { model.skip(seconds: Int32(playback.skipSeconds)) } } label: {
                Image(systemName: "goforward.\(playback.skipSeconds)")
            }
            .buttonStyle(GlassCircleStyle(size: 56, font: .title2))
            .accessibilityLabel("\(playback.skipSeconds)초 앞으로")
        }
    }

    /// Goes on for as long as it is pressed.
    private func stepButton(_ count: Int, _ symbol: String, _ label: String) -> some View {
        Button { act { step(count) } } label: { Image(systemName: symbol) }
            .buttonStyle(GlassCircleStyle(size: 48))
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel(label)
            .transition(.opacity)
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            if let scrubbing {
                // Swiping on the picture has no bar to pull away from.
                if swipe == nil { CancelHint(pull: pull, fromMs: dragFromMs) }
                ZStack {
                    // Glass does not fade, it can only leave. The small picture stays: VLC draws into it.
                    if !isCancelling || !reader.isUsable {
                        previewRow(ms: scrubbing).opacity(isCancelling ? 0 : 1).transition(.opacity)
                    }
                }
                .frame(height: reader.isUsable ? SeekLabel.height : SeekPreview.height)
                .animation(.smooth(duration: 0.25), value: isCancelling)
            } else {
                HStack(spacing: 10) {
                    if !tags.isEmpty { tagsButton }
                    Spacer(minLength: 0)
                    Button { act(saveScene) } label: { Image(systemName: "camera") }
                        .buttonStyle(GlassCircleStyle())
                        .accessibilityLabel("지금 장면을 사진 앱에 저장")
                    if case .smb = item.source { videosButton }
                    Button { act(addTag) } label: {
                        Image(systemName: "bookmark").symbolEffect(.bounce, value: reducesMotion ? 0 : savedCount)
                    }
                        .buttonStyle(GlassCircleStyle())
                        .accessibilityLabel("지금 시간에 태그 달기")
                }
            }
            timeRow
        }
        .coordinateSpace(.named(Self.bottomSpace))
    }

    /// The glass is slimmer than what can be touched.
    private var timeRow: some View {
        let ms = isCancelling ? Double(dragFromMs) : scrubbing ?? Double(shownMs)
        let isExact = reader.step != nil && scrubbing == nil
        return HStack(spacing: 12) {
            Text(isExact ? Clock.exactText(Int32(ms)) : Clock.text(Int32(ms)))
                .fixedSize()
                .contentTransition(.numericText())
                .animation(reducesMotion ? nil : .smooth(duration: 0.35), value: isCancelling)
            SeekBar(
                ms: ms, lengthMs: Double(model.lengthMs), marks: tags, isScrubbing: scrubbing != nil,
                scrub: scrub, pulled: setPull, ended: endScrubbing)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.bottomSpace)) } action: { track = $0 }
            Button { act { showsRemaining.toggle() } } label: {
                Text(lengthText(atMs: Int32(ms)))
                    .fixedSize()
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle().inset(by: -AppConfig.barReach))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsRemaining ? "남은 시간" : "전체 길이")
            .accessibilityValue(lengthText(atMs: Int32(ms)))
        }
        .font(.footnote.weight(.medium).monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(height: AppConfig.barHeight)
        // On the row itself: with glass in its background the texts came out dark. Tinted, because thin white
        // lines get lost over a bright scene.
        .glassEffect(.regular.tint(.black.opacity(0.35)), in: .capsule)
        // The gaps around the line belong to the bar, not to the picture behind it.
        .contentShape(Rectangle().inset(by: -AppConfig.barReach))
        .onTapGesture { scheduleHide() }
        .padding(.vertical, AppConfig.barReach)
    }

    private func lengthText(atMs ms: Int32) -> String {
        guard model.lengthMs > 0 else { return "-:--:--" }
        return showsRemaining ? "−" + Clock.text(max(0, model.lengthMs - ms)) : Clock.text(model.lengthMs)
    }

    private func previewRow(ms: Double) -> some View {
        let reach = Double(AppConfig.tagMarkReach / max(1, track.width)) * Double(model.lengthMs)
        let tag = tags.nearest(to: ms, within: reach)
        return GeometryReader { area in
            let share = model.lengthMs > 0 ? CGFloat(ms) / CGFloat(model.lengthMs) : 0
            let knob = track.minX + share * track.width
            // The glass frame adds its padding to the picture.
            let half = AppConfig.previewWidth / 2 + 8
            Group {
                if reader.isUsable {
                    SeekLabel(ms: Int32(ms), fromMs: dragFromMs, tag: tag)
                } else {
                    SeekPreview(preview: preview, placeholder: thumbnail, ms: Int32(ms), fromMs: dragFromMs, tag: tag)
                }
            }
            .fixedSize()
            .position(
                x: min(max(knob, half), max(half, area.size.width - half)),
                y: area.size.height / 2)
        }
        .frame(height: reader.isUsable ? SeekLabel.height : SeekPreview.height)
    }

    private var videosButton: some View {
        Button { act { toggle(.videos) } } label: { Image(systemName: "rectangle.stack") }
            .buttonStyle(GlassCircleStyle())
            .accessibilityLabel("이 폴더의 다른 영상")
    }

    /// The list of tags between the ways to the one before and the one after.
    private var tagsButton: some View {
        HStack(spacing: 0) {
            tagJump("backward.end.fill", "이전 태그", to: tags.previous(before: tagMs))
            Button { act { toggle(.tags) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bookmark.fill").foregroundStyle(TagStyle.accent)
                    Text("\(tags.count)").monospacedDigit()
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 4)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("태그 \(tags.count)개 보기")
            tagJump("forward.end.fill", "다음 태그", to: tags.next(after: tagMs))
        }
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func tagJump(_ symbol: String, _ label: String, to tag: TimeTag?) -> some View {
        Button { if let tag { act { jump(to: tag) } } } label: {
            Image(systemName: symbol).font(.footnote).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(tag == nil)
        .opacity(tag == nil ? 0.35 : 1)
        .accessibilityLabel(label)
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
