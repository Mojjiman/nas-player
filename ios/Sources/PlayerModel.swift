import MobileVLCKit
import UIKit

struct PlayerStats {
    var codec = "-"
    var size = "-"
    var fps = "-"
    var inputMbps = 0.0
    var decoded = 0
    var displayed = 0
    var lost = 0
    var memoryMB = 0.0
    var thermal = "-"
}

struct MediaTrack: Identifiable, Hashable {
    /// VLC's own number; -1 turns the track off.
    let id: Int32
    let name: String
}

enum PictureShape: String, CaseIterable, Identifiable {
    case original = "원본"
    case wide = "16:9"
    case classic = "4:3"
    case cinema = "21:9"
    var id: String { rawValue }
    /// Width divided by height; nil leaves it to the file.
    var aspect: CGFloat? {
        switch self {
        case .original: return nil
        case .wide: return 16.0 / 9
        case .classic: return 4.0 / 3
        case .cinema: return 21.0 / 9
        }
    }
}

struct SeekPlace {
    let ms: Int32
    /// Share of the file (0...1), when a picture was found exactly there.
    var position: Double?
}

final class PlayerModel: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    @Published private(set) var stateText = "준비"
    @Published private(set) var isPlaying = false
    @Published private(set) var positionMs: Int32 = 0
    @Published private(set) var lengthMs: Int32 = 0
    @Published private(set) var stats = PlayerStats()
    /// Nothing to see yet: opening, stalled, or on the way to the place to start from.
    @Published private(set) var isWaiting = true
    @Published private(set) var hasEnded = false
    @Published private(set) var hasFailed = false
    /// Grows with every jump.
    @Published private(set) var jumps = 0
    @Published private(set) var rate = 1.0
    @Published private(set) var shape = PictureShape.original
    /// Shape of the file's picture, 0 while unknown.
    @Published private var fileAspect: CGFloat = 0
    @Published private(set) var audioTracks: [MediaTrack] = []
    @Published private(set) var subtitleTracks: [MediaTrack] = []
    @Published private(set) var audioTrackID: Int32 = -1
    @Published private(set) var subtitleTrackID: Int32 = -1

    let surface = UIView()
    private var player = VLCMediaPlayer()
    /// The view this player draws into. Every player gets its own: a stuck one may never let go of it.
    private var canvas = UIView()
    /// Covers the canvas while the video is being opened again.
    private var lastPicture: UIView?
    /// Whether the user wants the video to run.
    private var shouldPlay = true
    private var watch = StallWatch()
    private var silence = SilenceWatch()
    /// The sound is being started again.
    private var isReviving = false
    private var retries = 0
    private var secondsMoving = 0
    private var retryTask: Task<Void, Never>?
    /// The picture stands still for lack of data, although VLC may call it playing.
    private var isStarved = false
    /// How much of the file was played, by bytes. Tells the end from a lost connection.
    private var playedShare = 0.0
    /// Chosen by the user; put back after opening the video again.
    private var chosenAudio: Int32?
    private var chosenSubtitle: Int32?
    private var tracksNeedRestoring = false
    /// Where a stream ended too early. Ending there once more means that it is over.
    private var brokeOffMs: Int32?
    /// Since when the app is not on the screen, and what the player did then.
    private var away: (since: Date, state: String)?
    /// Paused since before the app was left: the picture stays, but the connection is not to be trusted.
    private var isStale = false
    /// Opened again for a video that was paused.
    private var pausesOnArrival = false
    private var returnedAt: Date?
    private var sound: SoundWatch?
    /// Paused because something else needed the sound.
    private var isInterrupted = false
    /// During a drag the video waits, paused, where the finger rests.
    private var held: Held?
    /// VLC's count when the last jump landed: later pictures are from the new place.
    private var shownBefore: Int32 = 0
    private var landedAt = Date.distantPast
    /// Who else reads from the NAS, for the log.
    var otherReaders: () -> String = { "" }
    private var timer: Timer?
    private var lastRead: (bytes: Int32, at: Date)?
    private var item: PlayItem?
    /// Only for files without a stated length.
    private var probe: LengthProbe?
    private var timeMap: TimeMap?
    private var pendingSeek: PendingSeek?
    private var startMs: Int32?
    private var statedLengthMs: Int32 = 0
    private var rateIsApplied = false
    /// While a finger rests on the picture.
    private var hurriedRate: Double?
    private var lengthIsUnknowable = false
    private var probeIsDone = false
    private var soughtAt = Date.distantPast
    /// Taking a snapshot waits for the next picture, which must not hold up the app.
    private let snapshots = DispatchQueue(label: "local.nasplayer.snapshots")

    private struct Held {
        let fromMs: Int32
        let wasPlaying: Bool
        var atMs: Int32
        /// The scene from before the drag, for when it is broken off.
        let picture: UIView?
    }

    private struct PendingSeek {
        let targetMs: Int32
        var position: Double
        /// The place of a picture found in the file, not a guess.
        var isExact = false
        var sentAt = Date()
        var tries = 1
    }

    // Order of VLCMediaPlayerState.
    private static let stateNames = ["정지", "여는 중", "버퍼링", "끝", "오류", "재생", "일시정지", "트랙 추가"]

    static func name(of state: VLCMediaPlayerState) -> String {
        let raw = state.rawValue
        return stateNames.indices.contains(raw) ? stateNames[raw] : "상태 \(raw)"
    }

    var pictureAspect: CGFloat { shape.aspect ?? fileAspect }
    /// False while the position is not yet the user's: the video has to reach the place to start from first.
    var isAtUserPosition: Bool { isUnderWay && held == nil }
    private var isUnderWay: Bool { startMs == nil && positionMs > 0 }
    /// Turns times into positions for the preview, the same way seeking does.
    var seekMap: TimeMap? { statedLengthMs > 0 ? TimeMap(lengthMs: statedLengthMs) : timeMap }

    /// The video runs and nothing else is being read for it: time for the preview to get ready.
    var isSettled: Bool {
        isUnderWay && !isWaiting && !hasEnded && !hasFailed && lengthMs > 0 && (statedLengthMs > 0 || probeIsDone)
    }

    func start(_ item: PlayItem, fromMs startMs: Int32?, rate: Double) {
        SoundWatch.enter()
        sound = SoundWatch { [weak self] in self?.soundChanged($0) }
        self.item = item
        self.rate = rate
        surface.backgroundColor = .black
        // VLC puts its own tap recognizer on this view.
        surface.isUserInteractionEnabled = false
        usePlayer(player)
        AppLog.shared.add("재생 시작: \(item.title)")
        open(item, fromMs: startMs)
        timer = Timer.scheduledTimer(withTimeInterval: AppConfig.statsInterval, repeats: true) { [weak self] _ in
            self?.updateStats()
        }
    }

    /// VLC does not start its sound again by itself after an interruption, only after a pause.
    private func soundChanged(_ change: SoundWatch.Change) {
        guard timer != nil else { return }
        switch change {
        case .interrupted:
            // During a drag it is paused already.
            guard shouldPlay, away == nil, held == nil, retryTask == nil, !hasEnded, !hasFailed else { return }
            isInterrupted = true
            shouldPlay = false
            player.pause()
        case .mayGoOn where isInterrupted:
            isInterrupted = false
            shouldPlay = true
            guard away == nil else { return }
            if isStale { reopen(atMs: positionMs) } else { player.play() }
        case .mayGoOn, .over:
            isInterrupted = false
            // VLC now takes the sound of a paused video for running, and the next jump would wait for it.
            if !player.isPlaying { SoundWatch.releaseWaitingPlayers() }
        case .lost:
            guard away == nil, !isStale, !hasEnded, !hasFailed else { return }
            reopen(atMs: positionMs, paused: !shouldPlay)
        }
    }

    private func usePlayer(_ next: VLCMediaPlayer) {
        player = next
        canvas = UIView(frame: surface.bounds)
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        surface.insertSubview(canvas, at: 0)
        next.drawable = canvas
        next.delegate = self
    }

    /// Changes to a new player; the last picture stays in sight until that one has arrived.
    private func replacePlayer() {
        let old = player, oldCanvas = canvas
        // After several attempts in a row only the first canvas had a picture.
        if lastPicture == nil, let picture = oldCanvas.snapshotView(afterScreenUpdates: false) {
            cover(with: picture)
        }
        usePlayer(VLCMediaPlayer())
        oldCanvas.removeFromSuperview()
        // The new one has no sound yet.
        SoundWatch.releaseWaitingPlayers()
        retire(old)
    }

    private func cover(with picture: UIView) {
        lastPicture?.removeFromSuperview()
        picture.center = CGPoint(x: surface.bounds.midX, y: surface.bounds.midY)
        // On a turned phone it stays in the middle.
        picture.autoresizingMask = [
            .flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin,
        ]
        surface.addSubview(picture)
        lastPicture = picture
    }

    private func uncover() {
        lastPicture?.removeFromSuperview()
        lastPicture = nil
    }

    /// Shows the small picture of a drag in the place and size of the video, until the video is there itself.
    private func coverWithPreview(_ picture: UIView) {
        guard shape == .original, fileAspect > 0, picture.bounds.width > 0, picture.bounds.height > 0 else { return }
        func width(in size: CGSize) -> CGFloat { min(size.width, size.height * fileAspect) }
        let scale = width(in: surface.bounds.size) / width(in: picture.bounds.size)
        let whole = UIView(frame: surface.bounds)
        whole.backgroundColor = .black
        picture.center = CGPoint(x: whole.bounds.midX, y: whole.bounds.midY)
        picture.transform = CGAffineTransform(scaleX: scale, y: scale)
        whole.addSubview(picture)
        cover(with: whole)
    }

    private func retire(_ old: VLCMediaPlayer, then done: @escaping () -> Void = {}) {
        old.delegate = nil
        // VLC raises an exception when the picture goes away under a snapshot.
        snapshots.async { old.retire(then: done) }
    }

    private func open(_ item: PlayItem, fromMs startMs: Int32?) {
        self.startMs = startMs
        shouldPlay = true
        isStale = false
        watch.reset()
        silence = SilenceWatch()
        isReviving = false
        isStarved = false
        lastRead = nil
        held = nil
        shownBefore = 0
        landedAt = Date()
        // Shown right away, although the video gets there a moment later.
        if let startMs { positionMs = startMs }
        rateIsApplied = false
        pendingSeek = nil
        let media = VLCMedia(url: item.url)
        media.addOptions(item.options)
        media.addOptions([
            "network-caching": AppConfig.networkCachingMilliseconds, "prefetch-buffer-size": AppConfig.readAheadKiB,
        ])
        player.media = media
        player.play()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pendingSeek = nil
        probe?.cancel()
        retryTask?.cancel()
        AppLog.shared.add("재생 끝: \(summary)")
        sound = nil
        if isStarved { SoundWatch.releaseWaitingPlayers() }
        retire(player) { SoundWatch.leave() }
    }

    /// The app goes off the screen.
    func leave() {
        guard timer != nil, away == nil else { return }
        // What is under way starts anew on returning.
        retryTask?.cancel()
        retryTask = nil
        if !probeIsDone {
            probe?.cancel()
            probe = nil
        }
        let state = "\(stateText), \(isPlaying ? "재생 중" : "멈춤")\(isWaiting ? ", 기다리는 중" : ""), \(positionMs / 1000)초"
        away = (Date(), state)
        AppLog.shared.add("화면을 떠남: \(state)")
        if player.isPlaying { player.pause() }
        isPlaying = false
        DispatchQueue.main.asyncAfter(deadline: .now() + AppConfig.soundOffDelay) { [weak self] in
            if self?.away != nil { SoundWatch.turnOff() }
        }
    }

    /// The app is on the screen again. Its old connection may be dead without VLC noticing.
    func comeBack() {
        guard let away else { return }
        self.away = nil
        let isOver = hasEnded || hasFailed
        let paused = !shouldPlay || pausesOnArrival
        let reopens = !isOver && (!paused || isWaiting)
        isStale = !isOver && !reopens
        AppLog.shared.add(
            "돌아옴: \(Int(Date().timeIntervalSince(away.since)))초 만에, 떠날 때 \(away.state), "
                + (reopens ? "다시 엶" : isStale ? "이어 볼 때 다시 엶" : "그대로 둠"))
        guard reopens else { return }
        retries = 0
        reopen(atMs: positionMs, paused: paused)
        returnedAt = Date()
    }

    /// The video runs at the place it was sent to.
    private func arrived() {
        let isShown = player.media.map { $0.statistics.displayedPictures > shownBefore } ?? false
        guard isShown || Date().timeIntervalSince(landedAt) > AppConfig.coverPatience else { return }
        uncover()
        if let returnedAt {
            AppLog.shared.add(String(
                format: "돌아온 뒤 %.1f초 만에 그림이 다시 움직임", Date().timeIntervalSince(returnedAt)))
            self.returnedAt = nil
        }
        // Right after the jump the picture could still be another one.
        guard pausesOnArrival, Date().timeIntervalSince(soughtAt) > AppConfig.tagPictureSettleTime else { return }
        pausesOnArrival = false
        shouldPlay = false
        player.pause()
    }

    /// The finger rests during a drag: goes there already, so that letting go only has to start the video.
    func hold(at place: SeekPlace) {
        let ms = place.ms
        guard isUnderWay, retryTask == nil, away == nil, !isStale, !hasEnded, !hasFailed, lengthMs > 0 else { return }
        if let held, abs(held.atMs - ms) < AppConfig.holdToleranceMs { return }
        if held == nil {
            held = Held(
                fromMs: positionMs, wasPlaying: shouldPlay, atMs: ms,
                picture: canvas.snapshotView(afterScreenUpdates: false))
            shouldPlay = false
            if player.isPlaying { player.pause() }
        }
        held?.atMs = ms
        seek(toMs: ms, position: place.position)
    }

    /// The drag is over. Without a time it was broken off, and the video goes on where it was.
    func letGo(at place: SeekPlace?, picture: UIView?) {
        guard let held else {
            guard let place else { return }
            if let picture { coverWithPreview(picture) }
            return seek(toMs: place.ms, position: place.position)
        }
        self.held = nil
        let target = place?.ms ?? held.fromMs
        if place != nil {
            if let picture { coverWithPreview(picture) }
        } else if let picture = held.picture {
            cover(with: picture)
        }
        if held.wasPlaying { shouldPlay = true }
        if abs(target - held.atMs) >= AppConfig.holdToleranceMs { seek(toMs: target, position: place?.position) }
        // Without asking whether it plays: a pause from a moment ago may not have reached VLC yet.
        if held.wasPlaying, retryTask == nil { player.play() }
    }

    func togglePlay() {
        guard retryTask == nil else { return }
        isInterrupted = false
        if isStale {
            reopen(atMs: positionMs)
        } else if pausesOnArrival {
            pausesOnArrival = false
        } else if hasEnded || hasFailed {
            // A lost connection also looks like the end: then go on from where it broke off.
            let sawAll = lengthMs > 0 && Double(positionMs) >= Double(lengthMs) * AppConfig.finishedShare
            retries = 0
            reopen(atMs: sawAll ? 0 : positionMs)
        } else if player.isPlaying {
            shouldPlay = false
            player.pause()
        } else {
            shouldPlay = true
            player.play()
        }
    }

    /// VLC does not seek in a stream that is over.
    private func reopen(atMs ms: Int32, paused: Bool = false) {
        guard let item else { return }
        hasEnded = false
        hasFailed = false
        isWaiting = true
        positionMs = ms
        replacePlayer()
        if shape != .original { setShape(shape) }
        tracksNeedRestoring = true
        open(item, fromMs: ms > 0 ? ms : nil)
        pausesOnArrival = paused
    }

    /// Playback broke off or got stuck: opens the video again where it was, a few times at most.
    private func recover(_ reason: String) {
        guard retryTask == nil else { return }
        let counts = player.media?.statistics
        let parts: [String] = [
            "재생이 멈춤(\(reason), \(retries + 1)번째): \(Self.name(of: player.state)), 재생 중 \(player.isPlaying)",
            "\(Int(watch.secondsStopped))초 동안, 시간 \(player.time.intValue / 1000)초, 자리 \(positionMs / 1000)초",
            String(format: "위치 %.4f, 읽은 양 %d, %.1fMbps", player.position, counts?.readBytes ?? 0, stats.inputMbps),
            "디코드 \(counts?.decodedVideo ?? 0), 표시 \(counts?.displayedPictures ?? 0), 버림 \(counts?.lostPictures ?? 0)",
            "소리 \(SoundWatch.route)", otherReaders(),
        ]
        AppLog.shared.add(parts.joined(separator: ", "))
        probe?.cancel()
        if !probeIsDone { probe = nil }
        pendingSeek = nil
        secondsMoving = 0
        hasEnded = false
        guard retries < AppConfig.stallRetryGaps.count else {
            AppLog.shared.add("다시 열기를 그만둡니다.")
            replacePlayer()
            isWaiting = false
            isPlaying = false
            hasFailed = true
            return
        }
        let gap = AppConfig.stallRetryGaps[retries]
        let paused = !(held?.wasPlaying ?? shouldPlay) || pausesOnArrival
        held = nil
        retries += 1
        hasFailed = false
        isWaiting = true
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(gap))
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            // The user may have moved on in the meantime.
            self.reopen(atMs: self.positionMs, paused: paused)
        }
    }

    private func watchForStall(readBytes: Int32) {
        let isMeantToRun = shouldPlay && !hasEnded && !hasFailed && player.state != .paused
        let verdict = watch.check(StallWatch.Sample(
            at: ProcessInfo.processInfo.systemUptime, shouldPlay: isMeantToRun, timeMs: player.time.intValue,
            readBytes: readBytes))
        switch verdict {
        case .stalled:
            recover("소식 없음")
        case .slow:
            setStarved(watch.secondsStopped >= AppConfig.stallShownAfter)
        case .moving:
            setStarved(false)
            secondsMoving += 1
            if secondsMoving >= AppConfig.stallForgivenAfter { retries = 0 }
        case .idle:
            setStarved(false)
        }
    }

    private func watchForSilence(shown: Int32, played: Int32) {
        let isRunning = shouldPlay && retryTask == nil && held == nil && pendingSeek == nil && !isReviving
            && player.isPlaying && !isStarved
        guard silence.check(
            at: ProcessInfo.processInfo.systemUptime, isRunning: isRunning, shown: shown, played: played) else { return }
        AppLog.shared.add("그림만 가고 소리가 멈춤: \(positionMs / 1000)초, 소리 \(SoundWatch.route)")
        reviveSound()
    }

    /// VLC starts its sound anew after a pause.
    private func reviveSound() {
        isReviving = true
        SoundWatch.releaseWaitingPlayers()
        let stuck = player
        stuck.pause()
        Task { @MainActor [weak self] in
            let start = Date()
            // VLC drops a pause that is followed by a play too soon.
            while stuck.isPlaying, Date().timeIntervalSince(start) < AppConfig.revivePatience {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, self.player === stuck, self.isReviving else { return }
            self.isReviving = false
            guard self.shouldPlay, self.held == nil, self.away == nil else { return }
            if stuck.isPlaying { self.recover("소리가 멈춤") } else { stuck.play() }
        }
    }

    private func setStarved(_ value: Bool) {
        guard value != isStarved else { return }
        isStarved = value
        if value, !probeIsDone {
            // It starts again once the video runs.
            probe?.cancel()
            probe = nil
        }
        refresh(logState: false)
    }

    func setRate(_ value: Double) {
        rate = value
        player.rate = Float(value)
    }

    /// Plays faster for as long as it is asked to; nil goes back to the chosen speed.
    func hurry(_ value: Double?) {
        guard hurriedRate != value else { return }
        hurriedRate = value
        player.rate = Float(value ?? rate)
    }

    func setShape(_ value: PictureShape) {
        shape = value
        guard value != .original else {
            player.videoAspectRatio = nil
            return
        }
        // VLC copies the text.
        value.rawValue.withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
    }

    func selectAudio(_ id: Int32) {
        chosenAudio = id
        player.currentAudioTrackIndex = id
        audioTrackID = id
    }

    func selectSubtitle(_ id: Int32) {
        chosenSubtitle = id
        player.currentVideoSubTitleIndex = id
        subtitleTrackID = id
    }

    /// `position` is where that time is in the file, if it is known exactly.
    func seek(toMs target: Int32, position: Double? = nil) {
        let clamped = max(0, lengthMs > 0 ? min(target, lengthMs) : target)
        // The next attempt starts from there.
        jumps += 1
        guard retryTask == nil else {
            positionMs = clamped
            return
        }
        if isStale { return reopen(atMs: clamped, paused: true) }
        watch.reset()
        if hasEnded || hasFailed { return reopen(atMs: clamped) }
        positionMs = clamped
        soughtAt = Date()
        // Without a length VLC cannot jump yet; `refresh` does it as soon as there is one.
        guard lengthMs > 0 || lengthIsUnknowable else {
            startMs = clamped
            return
        }
        startMs = nil
        if let position {
            pendingSeek = PendingSeek(targetMs: clamped, position: position, isExact: true)
            player.position = Float(position)
        } else if statedLengthMs <= 0, let map = timeMap {
            pendingSeek = PendingSeek(targetMs: clamped, position: map.position(forMs: clamped))
            player.position = Float(pendingSeek?.position ?? 0)
        } else {
            let share = lengthMs > 0 ? Double(clamped) / Double(lengthMs) : 0
            pendingSeek = PendingSeek(targetMs: clamped, position: share)
            player.time = VLCTime(int: clamped)
        }
        playedShare = pendingSeek?.position ?? 0
    }

    /// The first time VLC reports after a jump is where it really landed.
    private func checkLanding() {
        guard var seek = pendingSeek, Date().timeIntervalSince(seek.sentAt) > AppConfig.seekSettleTime else { return }
        let landed = player.time.intValue
        // With a stated length VLC finds the place by itself.
        let isGuessed = statedLengthMs <= 0
        if isGuessed { timeMap?.add(position: seek.position, ms: landed) }
        let isOff = abs(landed - seek.targetMs) > AppConfig.seekToleranceMs
        if isGuessed, !seek.isExact, isOff, seek.tries < AppConfig.seekTries, let map = timeMap {
            seek.position = map.position(forMs: seek.targetMs)
            seek.sentAt = Date()
            seek.tries += 1
            pendingSeek = seek
            player.position = Float(seek.position)
        } else {
            shownBefore = player.media?.statistics.displayedPictures ?? 0
            landedAt = Date()
            AppLog.shared.add("이동: 목표 \(seek.targetMs / 1000)초, 도착 \(landed / 1000)초, \(seek.tries)번")
            pendingSeek = nil
        }
    }

    /// The picture on the screen, without a width in the size of the file. nil when there is none, or when it
    /// could still be from before a jump.
    @MainActor func picture(width: CGFloat = 0) async -> UIImage? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        guard await saveSnapshot(to: file, width: width) else { return nil }
        defer { file.removeTemporary() }
        do {
            let data = try await Task.detached { try Data(contentsOf: file) }.value
            if let picture = UIImage(data: data) { return picture }
            AppLog.shared.add("화면 그림을 풀지 못했습니다.")
        } catch {
            AppLog.shared.add("화면 그림을 읽지 못했습니다: \(error.localizedDescription)")
        }
        return nil
    }

    @MainActor private func saveSnapshot(to file: URL, width: CGFloat) async -> Bool {
        guard isAtUserPosition, !isWaiting, !hasEnded, !hasFailed, pendingSeek == nil, player.hasVideoOut,
              Date().timeIntervalSince(soughtAt) > AppConfig.tagPictureSettleTime else { return false }
        let playing = player
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            snapshots.async {
                // A height of 0 keeps the shape, a width of 0 as well the size. VLC raises an exception without a picture.
                if playing.hasVideoOut {
                    playing.saveVideoSnapshot(at: file.path, withWidth: Int32(width), andHeight: 0)
                }
                done.resume()
            }
        }
        return FileManager.default.fileExists(atPath: file.path)
    }

    private func findLengthIfMissing() {
        guard statedLengthMs <= 0, player.time.intValue > 0, let item else { return }
        if timeMap == nil, item.knownLengthMs > 0 { timeMap = TimeMap(lengthMs: item.knownLengthMs) }
        guard probe == nil, !probeIsDone, !isStarved,
              LengthProbe.isQuick(item) || player.time.intValue >= AppConfig.lengthProbeAfterMs else { return }
        probe = LengthProbe(item) { [weak self] map in
            self?.probeIsDone = true
            if let map { self?.timeMap = map }
            // Then there is no way to get to the start place either; do not wait for it.
            if self?.timeMap == nil {
                self?.lengthIsUnknowable = true
                self?.startMs = nil
            }
            AppLog.shared.add(map.map { "길이를 파일 끝에서 찾음: \($0.lengthMs / 1000)초" } ?? "길이를 찾지 못했습니다.")
        }
    }

    func skip(seconds: Int32) { seek(toMs: positionMs + seconds * 1000) }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { self.refresh(logState: true) }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async {
            self.checkLanding()
            self.refresh(logState: false)
        }
    }

    private func refresh(logState: Bool) {
        guard timer != nil, retryTask == nil, away == nil, !isStale else { return }
        let name = Self.name(of: player.state)
        if logState, name != stateText { AppLog.shared.add("상태: \(name)") }
        stateText = name
        isPlaying = player.isPlaying
        let brokeOff = StallWatch.brokeOff(atShare: playedShare, lengthMs: lengthMs)
        let isKnownEnd = brokeOffMs.map { abs(Double(positionMs - $0)) < AppConfig.brokenOffMs } ?? false
        if player.state == .ended, brokeOff, !isKnownEnd {
            brokeOffMs = positionMs
            return recover("너무 일찍 끝남")
        }
        if player.state == .error, playedShare > 0, !hasFailed { return recover("연결 끊김") }
        hasEnded = player.state == .ended
        hasFailed = player.state == .error || (hasFailed && player.state == .stopped)
        // VLC says "buffering" during normal playback too.
        let isLoading = shouldPlay && !player.isPlaying && (player.state == .opening || player.state == .buffering)
        isWaiting = !hasEnded && !hasFailed && (isLoading || isStarved || startMs != nil)
        // A player that is over reports time 0, which would erase how far the user got.
        guard !hasEnded, !hasFailed, player.state != .stopped else { return }
        if pendingSeek == nil, startMs == nil {
            positionMs = player.time.intValue
            if player.position > 0 { playedShare = Double(player.position) }
            if player.isPlaying, player.time.intValue > 0 { arrived() }
        }
        if !rateIsApplied, player.time.intValue > 0 {
            rateIsApplied = true
            let wanted = hurriedRate ?? rate
            if wanted != 1 { player.rate = Float(wanted) }
        }
        statedLengthMs = player.media?.length.intValue ?? 0
        findLengthIfMissing()
        lengthMs = statedLengthMs > 0 ? statedLengthMs : timeMap?.lengthMs ?? 0
        if let start = startMs, lengthMs > 0, player.time.intValue > 0 { seek(toMs: start) }
    }

    private func updateStats() {
        guard retryTask == nil, away == nil, !isStale, let media = player.media else { return }
        var next = PlayerStats()
        for case let track as [String: Any] in media.tracksInformation
        where track[VLCMediaTracksInformationType] as? String == VLCMediaTracksInformationTypeVideo {
            if let code = track[VLCMediaTracksInformationCodec] as? NSNumber {
                next.codec = VLCMedia.codecName(
                    forFourCC: code.uint32Value, trackType: VLCMediaTracksInformationTypeVideo)
            }
            let width = (track[VLCMediaTracksInformationVideoWidth] as? NSNumber)?.intValue ?? 0
            let height = (track[VLCMediaTracksInformationVideoHeight] as? NSNumber)?.intValue ?? 0
            next.size = "\(width)×\(height)"
            fileAspect = Self.aspect(of: track, width: width, height: height)
            let rate = (track[VLCMediaTracksInformationFrameRate] as? NSNumber)?.doubleValue ?? 0
            let base = (track[VLCMediaTracksInformationFrameRateDenominator] as? NSNumber)?.doubleValue ?? 0
            if base > 0 { next.fps = String(format: "%.2f", rate / base) }
        }
        let counters = media.statistics
        let now = Date()
        if let last = lastRead, counters.readBytes >= last.bytes {
            let seconds = now.timeIntervalSince(last.at)
            if seconds > 0 { next.inputMbps = Double(counters.readBytes - last.bytes) * 8 / seconds / 1_000_000 }
        }
        lastRead = (counters.readBytes, now)
        next.decoded = Int(counters.decodedVideo)
        next.displayed = Int(counters.displayedPictures)
        next.lost = Int(counters.lostPictures)
        next.memoryMB = Self.memoryFootprintMB()
        next.thermal = Self.thermalName(ProcessInfo.processInfo.thermalState)
        stats = next
        updateTracks()
        watchForStall(readBytes: counters.readBytes)
        watchForSilence(shown: counters.displayedPictures, played: counters.playedAudioBuffers)
    }

    private static func aspect(of track: [String: Any], width: Int, height: Int) -> CGFloat {
        guard width > 0, height > 0 else { return 0 }
        // Broadcast recordings can have pixels that are not square.
        let pixel = (track[VLCMediaTracksInformationSourceAspectRatio] as? NSNumber)?.doubleValue ?? 0
        let pixelBase = (track[VLCMediaTracksInformationSourceAspectRatioDenominator] as? NSNumber)?.doubleValue ?? 0
        let square = pixel > 0 && pixelBase > 0 ? pixel / pixelBase : 1
        let aspect = Double(width) * square / Double(height)
        // From libvlc_video_orient_left_top on, the picture is stored lying on its side.
        let orientation = (track[VLCMediaTracksInformationVideoOrientation] as? NSNumber)?.intValue ?? 0
        return CGFloat(orientation >= 4 ? 1 / aspect : aspect)
    }

    private func updateTracks() {
        audioTracks = Self.tracks(player.audioTrackIndexes, player.audioTrackNames)
        subtitleTracks = Self.tracks(player.videoSubTitlesIndexes, player.videoSubTitlesNames)
        audioTrackID = player.currentAudioTrackIndex
        subtitleTrackID = player.currentVideoSubTitleIndex
        guard tracksNeedRestoring, !audioTracks.isEmpty else { return }
        tracksNeedRestoring = false
        if let id = chosenAudio, audioTracks.contains(where: { $0.id == id }) { selectAudio(id) }
        if let id = chosenSubtitle, subtitleTracks.contains(where: { $0.id == id }) { selectSubtitle(id) }
    }

    private static func tracks(_ ids: [Any], _ names: [Any]) -> [MediaTrack] {
        zip(ids, names).compactMap { id, name in
            guard let id = (id as? NSNumber)?.int32Value else { return nil }
            return MediaTrack(id: id, name: id == -1 ? "끔" : name as? String ?? "트랙 \(id)")
        }
    }

    private var summary: String {
        "\(stats.codec) \(stats.size) \(stats.fps)fps, 표시 \(stats.displayed), 버림 \(stats.lost), "
            + String(format: "메모리 %.0fMB", stats.memoryMB) + ", 발열 \(stats.thermal)"
    }

    private static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "정상"
        case .fair: return "약간"
        case .serious: return "높음"
        case .critical: return "위험"
        @unknown default: return "알 수 없음"
        }
    }

    /// The number iOS compares with the app's memory limit.
    private static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
