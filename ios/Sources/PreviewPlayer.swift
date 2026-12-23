import MobileVLCKit
import UIKit

/// The small picture shown while dragging: a second, silent player on the same video that jumps
/// after the finger. It opens when the controls appear, so that the first drag already finds it
/// ready, and waits, paused, in between.
final class PreviewPlayer: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    /// Stays true between drags: the last picture is better than none.
    @Published private(set) var hasPicture = false
    /// Opening it again did not help; the next drag tries once more.
    @Published private(set) var hasGivenUp = false

    /// VLC needs a size from the start, also before the first drag shows this view.
    let surface = UIView(frame: CGRect(
        x: 0, y: 0, width: AppConfig.previewWidth, height: AppConfig.previewWidth * 9 / 16))
    private var player: VLCMediaPlayer?
    private var item: PlayItem?
    /// A copy: what the hurried jumps here report must not disturb the map used for real seeking.
    private var map: TimeMap?
    /// Runs during a drag and while getting ready.
    private var timer: Timer?
    private var isDragging = false
    private var targetMs: Int32 = 0
    private var isOpen = false
    private var jump: Jump?
    /// The time at which the stream broke off; opening it again there would only repeat that.
    private var brokenMs: Int32?
    private var report = Report()
    private var openedAt = Date()
    private var closedAt: Date?
    /// Since when a picture has been due. nil while there is nothing to wait for.
    private var waitingSince: Date?
    /// During this drag or this warm-up.
    private var reopens = 0
    /// The last drag ended while a picture was overdue.
    private var isSuspect = false
    /// Two hardware decoders at once are suspected of blocking each other. A preview that gets stuck
    /// changes to the other kind.
    private var usesSoftware = true

    private struct Jump {
        let targetMs: Int32
        /// Where the player was before.
        let fromMs: Int32
        var position: Double
        var sentAt = Date()
        var tries = 1
        var hasLanded = false
        /// nil until VLC reports a time from the new place: pictures up to then are from the old one.
        var shownBefore: Int32?
        var hasShown = false
        /// VLC's counts when the jump was sent.
        var decodedBefore: Int32 = 0
        var lostBefore: Int32 = 0
    }

    /// One log line per drag, to see on the phone where the time goes.
    private struct Report {
        var beganAt = Date()
        var openAfter: TimeInterval?
        var pictureAfter: TimeInterval?
        var jumps = 0
        var pictures = 0
        var reopens = 0

        var text: String {
            func seconds(_ value: TimeInterval?) -> String { value.map { String(format: "%.1f초", $0) } ?? "없음" }
            return "미리보기: 열림 \(seconds(openAfter)), 첫 그림 \(seconds(pictureAfter)), 이동 \(jumps)번, 그림 \(pictures)번, 다시 열기 \(reopens)번"
        }
    }

    /// Opens the video at the place being watched and shows one picture there.
    func warmUp(_ item: PlayItem, map: TimeMap?, ms: Int32) {
        guard !isDragging else { return }
        self.item = item
        self.map = map
        targetMs = ms
        beginAnew()
    }

    /// The main video needs the network, or nobody is about to drag.
    func rest() {
        guard !isDragging else { return }
        if let since = waitingSince, Date().timeIntervalSince(since) > AppConfig.previewPatience { isSuspect = true }
        waitingSince = nil
        stopTimer()
        if player?.isPlaying == true { player?.pause() }
    }

    func begin(_ item: PlayItem, map: TimeMap?) {
        self.item = item
        self.map = map
        isDragging = true
        report = Report()
        beginAnew()
        if isOpen { report.openAfter = 0 }
    }

    private func beginAnew() {
        jump = nil
        brokenMs = nil
        waitingSince = nil
        reopens = 0
        hasGivenUp = false
        if isSuspect, player != nil {
            AppLog.shared.add("그림이 없던 미리보기를 바꿈: \(condition)")
            replace()
        }
        startTimer()
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: AppConfig.previewCheckInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // The slider tracks the finger in another run loop mode, where plain timers stand still.
        timer.map { RunLoop.main.add($0, forMode: .common) }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    func show(ms: Int32) { targetMs = ms }

    /// The picture on the screen, if it is the one of the place asked for last.
    var lastPicture: UIView? {
        guard hasPicture, let jump, jump.hasShown,
              abs(jump.targetMs - targetMs) < AppConfig.coverToleranceMs else { return nil }
        return surface.snapshotView(afterScreenUpdates: false)
    }

    func end() {
        guard isDragging else { return }
        report.reopens = reopens
        AppLog.shared.add(report.text)
        isDragging = false
        rest()
    }

    /// Gives the connection back, unless a drag is using it.
    func closeIfIdle() {
        guard !isDragging, player != nil else { return }
        stop()
        AppLog.shared.add("미리보기를 닫음")
    }

    func stop() {
        isDragging = false
        stopTimer()
        if isSuspect { replace() } else { close() }
    }

    private func close() {
        if player != nil { closedAt = Date() }
        player?.retire()
        player = nil
        jump = nil
        waitingSince = nil
        isSuspect = false
        isOpen = false
        hasPicture = false
    }

    /// For a player that is stuck: the next `tick` opens a new one.
    private func replace() {
        close()
        usesSoftware.toggle()
    }

    private func isStuck(at now: Date) -> Bool {
        guard isOpen else { return now.timeIntervalSince(openedAt) > AppConfig.previewOpenTimeout }
        guard let jump, let since = waitingSince else { return false }
        return now.timeIntervalSince(since) > AppConfig.previewStuckMovingTime
            || (jump.targetMs == targetMs && now.timeIntervalSince(jump.sentAt) > AppConfig.previewStuckTime)
    }

    private func recover() {
        AppLog.shared.add("미리보기가 멈춤 (\(reopens + 1)번째): \(condition)")
        replace()
        if reopens < AppConfig.previewReopens { reopens += 1 } else { hasGivenUp = true }
    }

    /// For the log of the main player: whether this one was reading from the NAS too.
    var summary: String {
        if let player { return "미리보기 " + (isOpen ? "열림" : "여는 중") + (player.isPlaying ? ", 재생 중" : ", 멈춤") }
        return closedAt.map { "미리보기 \(Int(Date().timeIntervalSince($0)))초 전에 닫힘" } ?? "미리보기 없음"
    }

    /// What the log needs to tell one kind of hang from another.
    private var condition: String {
        guard let player else { return "플레이어 없음" }
        let counts = player.media?.statistics
        let parts: [String] = [
            "\(PlayerModel.name(of: player.state)), 재생 중 \(player.isPlaying), 열림 \(isOpen)",
            "시간 \(player.time.intValue / 1000)초, 목표 \(targetMs / 1000)초",
            String(format: "위치 %.4f", player.position),
            "디코드 \(counts?.decodedVideo ?? 0), 표시 \(counts?.displayedPictures ?? 0)",
            "버림 \(counts?.lostPictures ?? 0)",
            "화면에 붙음 \(surface.window != nil) \(Int(surface.bounds.width))×\(Int(surface.bounds.height))",
            usesSoftware ? "소프트웨어 디코딩" : "하드웨어 디코딩",
        ]
        return parts.joined(separator: ", ")
    }

    private func open() {
        guard let item else { return }
        surface.backgroundColor = .black
        surface.isUserInteractionEnabled = false
        let media = VLCMedia(url: item.url)
        media.addOptions(item.options)
        media.addOptions(["network-caching": AppConfig.previewCachingMilliseconds])
        media.addOptions(AppConfig.shortReadOptions)
        media.addOption(":no-audio")
        media.addOption(":no-spu")
        if usesSoftware { AppConfig.previewSoftwareOptions.forEach { media.addOption($0) } }
        let next = VLCMediaPlayer()
        next.drawable = surface
        next.delegate = self
        next.media = media
        player = next
        jump = nil
        openedAt = Date()
        next.play()
    }

    /// Runs several times a second during a drag. A moving finger gets the next jump only when the
    /// current one has shown its picture: jumping sooner would drop every picture before it appears.
    private func tick() {
        guard !hasGivenUp else { return }
        guard let player else {
            if brokenMs != targetMs { open() }
            return
        }
        if jump != nil { countPictures() }
        if isStuck(at: Date()) { return recover() }
        guard isOpen, let map else { return }
        if let jump {
            let waited = Date().timeIntervalSince(jump.sentAt)
            if !isDragging, jump.hasShown || waited > AppConfig.previewWarmTimeout { return rest() }
            if jump.targetMs == targetMs {
                if jump.hasShown, player.isPlaying, waited > AppConfig.previewHoldTime { player.pause() }
                return
            }
            guard jump.hasShown || waited > AppConfig.previewPatience else { return }
        }
        let counts = player.media?.statistics
        jump = Jump(
            targetMs: targetMs, fromMs: player.time.intValue, position: Self.safe(map.position(forMs: targetMs)),
            decodedBefore: counts?.decodedVideo ?? 0, lostBefore: counts?.lostPictures ?? 0)
        if waitingSince == nil { waitingSince = Date() }
        report.jumps += 1
        send()
    }

    private func countPictures() {
        guard var jump, !jump.hasShown,
              Date().timeIntervalSince(jump.sentAt) > AppConfig.previewCountDelay else { return }
        if let before = jump.shownBefore {
            let isAtTarget = hasBeenAtTarget(jump)
            // Better the picture that is there than a spinner. Without decoded pictures it stays overdue.
            if isAtTarget { hasPicture = true }
            guard displayed > before || (isAtTarget && isDecoding(since: jump)) else { return }
            jump.hasShown = true
            hasPicture = true
            waitingSince = nil
            report.pictures += 1
            if report.pictureAfter == nil { report.pictureAfter = Date().timeIntervalSince(report.beganAt) }
        } else if hasLeft(jump) {
            jump.shownBefore = displayed
        } else {
            return
        }
        self.jump = jump
    }

    private func hasBeenAtTarget(_ jump: Jump) -> Bool {
        guard let player, player.isPlaying else { return false }
        let waited = Date().timeIntervalSince(jump.sentAt)
        let offBy = abs(Int(player.time.intValue) - Int(jump.targetMs))
        return waited > AppConfig.previewLandedTime
            && offBy < Int(AppConfig.seekToleranceMs) + Self.played(in: waited)
    }

    /// How far the video can have got by itself, in milliseconds.
    private static func played(in seconds: TimeInterval) -> Int { Int(seconds * 1000 * Double(AppConfig.previewRate)) }

    private func isDecoding(since jump: Jump) -> Bool {
        guard let counts = player?.media?.statistics else { return false }
        return counts.decodedVideo - jump.decodedBefore > max(0, counts.lostPictures - jump.lostBefore)
    }

    private func hasLeft(_ jump: Jump) -> Bool {
        let now = Int(player?.time.intValue ?? 0)
        let target = Int(jump.targetMs), from = Int(jump.fromMs)
        return abs(target - from) < Int(AppConfig.previewShortJumpMs) || abs(now - target) < abs(now - from)
    }

    private func send() {
        guard let player, let jump else { return }
        player.position = Float(jump.position)
        if !player.isPlaying { player.play() }
    }

    /// At the very end the stream would close.
    private static func safe(_ position: Double) -> Double { min(position, AppConfig.lengthProbePositions[0]) }

    private var displayed: Int32 { player?.media?.statistics.displayedPictures ?? 0 }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { self.timeChanged() }
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async {
            guard let state = self.player?.state, state == .ended || state == .error else { return }
            if state == .error { AppLog.shared.add("미리보기를 열지 못했습니다.") }
            self.brokenMs = self.targetMs
            self.close()
            if !self.isDragging { self.stopTimer() }
        }
    }

    private func timeChanged() {
        guard let player else { return }
        if !isOpen, isDragging { report.openAfter = Date().timeIntervalSince(report.beganAt) }
        if !isOpen { player.rate = AppConfig.previewRate }
        isOpen = true
        // The finger (or the need) was gone before the stream had opened.
        guard timer != nil else {
            player.pause()
            return
        }
        // Only a resting finger is worth a correction; a moving one is already somewhere else.
        guard var jump, !jump.hasLanded, jump.targetMs == targetMs,
              Date().timeIntervalSince(jump.sentAt) > AppConfig.previewSettleTime else { return }
        let landed = player.time.intValue
        guard landed > 0 else { return }
        let offBy = Int(landed) - Int(jump.targetMs)
        let played = Self.played(in: Date().timeIntervalSince(jump.sentAt))
        if offBy < -Int(AppConfig.seekToleranceMs) || offBy > Int(AppConfig.seekToleranceMs) + played, jump.tries < AppConfig.previewTries {
            map?.add(position: jump.position, ms: landed)
            jump.position = Self.safe(map?.position(forMs: jump.targetMs) ?? jump.position)
            jump.sentAt = Date()
            jump.tries += 1
            jump.shownBefore = nil
            jump.hasShown = false
            self.jump = jump
            send()
        } else {
            jump.hasLanded = true
            self.jump = jump
        }
    }
}
