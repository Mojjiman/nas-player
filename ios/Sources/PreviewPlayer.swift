import MobileVLCKit
import UIKit

/// The small picture shown while dragging: a second, silent player on the same video that jumps
/// after the finger. It opens on the first drag and waits, paused, for the next one.
final class PreviewPlayer: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    @Published private(set) var hasPicture = false

    let surface = UIView()
    private var player: VLCMediaPlayer?
    private var item: PlayItem?
    /// A copy: what the hurried jumps here report must not disturb the map used for real seeking.
    private var map: TimeMap?
    private var timer: Timer?
    private var targetMs: Int32 = 0
    private var isOpen = false
    private var jump: Jump?
    /// The time at which the stream broke off; opening it again there would only repeat that.
    private var brokenMs: Int32?

    private struct Jump {
        let targetMs: Int32
        var position: Double
        var sentAt = Date()
        var tries = 1
        var hasLanded = false
        let shownBefore: Int32
    }

    func begin(_ item: PlayItem, map: TimeMap?) {
        self.item = item
        self.map = map
        hasPicture = false
        jump = nil
        brokenMs = nil
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: AppConfig.previewSeekInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        // The slider tracks the finger in another run loop mode, where plain timers stand still.
        timer.map { RunLoop.main.add($0, forMode: .common) }
    }

    func show(ms: Int32) { targetMs = ms }

    func end() {
        timer?.invalidate()
        timer = nil
        if player?.isPlaying == true { player?.pause() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        close()
    }

    private func close() {
        player?.delegate = nil
        player?.stop()
        player?.drawable = nil
        player = nil
        isOpen = false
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

    /// Runs a few times a second during a drag, so a fast finger does not flood the server with jumps.
    private func tick() {
        guard let player else {
            if brokenMs != targetMs { open() }
            return
        }
        guard isOpen, let map else { return }
        guard let jump, jump.targetMs == targetMs else {
            self.jump = Jump(
                targetMs: targetMs, position: Self.safe(map.position(forMs: targetMs)), shownBefore: displayed)
            send()
            return
        }
        let isShown = displayed > jump.shownBefore
        if isShown, player.isPlaying, Date().timeIntervalSince(jump.sentAt) > AppConfig.previewHoldTime { player.pause() }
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
        }
    }

    private func timeChanged() {
        guard let player else { return }
        isOpen = true
        // The finger was gone before the stream had opened.
        guard timer != nil else {
            player.pause()
            return
        }
        guard var jump, !jump.hasLanded,
              Date().timeIntervalSince(jump.sentAt) > AppConfig.previewSettleTime else { return }
        let landed = player.time.intValue
        guard landed > 0 else { return }
        hasPicture = true
        if abs(landed - jump.targetMs) > AppConfig.seekToleranceMs, jump.tries < AppConfig.previewTries {
            map?.add(position: jump.position, ms: landed)
            jump.position = Self.safe(map?.position(forMs: jump.targetMs) ?? jump.position)
            jump.sentAt = Date()
            jump.tries += 1
            self.jump = jump
            send()
        } else {
            jump.hasLanded = true
            self.jump = jump
        }
    }
}
