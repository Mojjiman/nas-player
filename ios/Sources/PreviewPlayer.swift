import MobileVLCKit
import UIKit

/// The small picture shown while dragging: a second, silent player on the same video that jumps
/// after the finger. It opens when the controls appear, so that the first drag already finds it
/// ready, and waits, paused, in between.
final class PreviewPlayer: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    /// Stays true between drags: the last picture is better than none.
    @Published private(set) var hasPicture = false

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
    }

    /// One log line per drag, to see on the phone where the time goes.
    private struct Report {
        var beganAt = Date()
        var openAfter: TimeInterval?
        var pictureAfter: TimeInterval?
        var jumps = 0
        var pictures = 0

        var text: String {
            func seconds(_ value: TimeInterval?) -> String { value.map { String(format: "%.1f초", $0) } ?? "없음" }
            return "미리보기: 열림 \(seconds(openAfter)), 첫 그림 \(seconds(pictureAfter)), 이동 \(jumps)번, 그림 \(pictures)번"
        }
    }

    /// Opens the video at the place being watched and shows one picture there.
    func warmUp(_ item: PlayItem, map: TimeMap?, ms: Int32) {
        guard !isDragging else { return }
        self.item = item
        self.map = map
        targetMs = ms
        jump = nil
        brokenMs = nil
        startTimer()
    }

    /// The main video needs the network, or nobody is about to drag.
    func rest() {
        guard !isDragging else { return }
        stopTimer()
        if player?.isPlaying == true { player?.pause() }
    }

    func begin(_ item: PlayItem, map: TimeMap?) {
        self.item = item
        self.map = map
        isDragging = true
        jump = nil
        brokenMs = nil
        report = Report()
        if isOpen { report.openAfter = 0 }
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

    func end() {
        guard isDragging else { return }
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
        close()
    }

    private func close() {
        player?.delegate = nil
        player?.stop()
        player?.drawable = nil
        player = nil
        isOpen = false
        hasPicture = false
    }

    private func open() {
        guard let item else { return }
        surface.backgroundColor = .black
        surface.isUserInteractionEnabled = false
        let media = VLCMedia(url: item.url)
        media.addOptions(item.options)
        media.addOptions(["network-caching": AppConfig.previewCachingMilliseconds])
        media.addOption(":no-audio")
        media.addOption(":no-spu")
        let next = VLCMediaPlayer()
        next.drawable = surface
        next.delegate = self
        next.media = media
        player = next
        jump = nil
        next.play()
    }

    /// Runs several times a second during a drag. A moving finger gets the next jump only when the
    /// current one has shown its picture: jumping sooner would drop every picture before it appears.
    private func tick() {
        guard let player else {
            if brokenMs != targetMs { open() }
            return
        }
        guard isOpen, let map else { return }
        if jump != nil { countPictures() }
        if let jump {
            let waited = Date().timeIntervalSince(jump.sentAt)
            if !isDragging, jump.hasShown || waited > AppConfig.previewWarmTimeout { return rest() }
            if jump.targetMs == targetMs {
                if jump.hasShown, player.isPlaying, waited > AppConfig.previewHoldTime { player.pause() }
                return
            }
            guard jump.hasShown || waited > AppConfig.previewPatience else { return }
        }
        jump = Jump(
            targetMs: targetMs, fromMs: player.time.intValue, position: Self.safe(map.position(forMs: targetMs)))
        report.jumps += 1
        send()
    }

    private func countPictures() {
        guard var jump, !jump.hasShown,
              Date().timeIntervalSince(jump.sentAt) > AppConfig.previewCountDelay else { return }
        if let before = jump.shownBefore {
            guard displayed > before else { return }
            jump.hasShown = true
            hasPicture = true
            report.pictures += 1
            if report.pictureAfter == nil { report.pictureAfter = Date().timeIntervalSince(report.beganAt) }
        } else if hasLeft(jump) {
            jump.shownBefore = displayed
        } else {
            return
        }
        self.jump = jump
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
        if abs(landed - jump.targetMs) > AppConfig.seekToleranceMs, jump.tries < AppConfig.previewTries {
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
