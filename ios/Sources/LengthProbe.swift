import Foundation
import MobileVLCKit

/// Finds the length of a file that does not state it: opens it a second time without
/// sound or picture, jumps close to the end and reads the time there.
final class LengthProbe: NSObject, VLCMediaPlayerDelegate {
    private let item: PlayItem
    private let completion: (TimeMap?) -> Void
    private var positions = AppConfig.lengthProbePositions
    private var player: VLCMediaPlayer?
    private var soughtAt: Date?
    private var timeout: Timer?
    private var absence: AbsenceWatch?

    init(_ item: PlayItem, completion: @escaping (TimeMap?) -> Void) {
        self.item = item
        self.completion = completion
        super.init()
        absence = AbsenceWatch(left: { [weak self] in self?.close() }, returned: { [weak self] in self?.tryNext() })
        tryNext()
    }

    func cancel() {
        absence = nil
        close()
    }

    private func close() {
        timeout?.invalidate()
        timeout = nil
        player?.retire()
        player = nil
        soughtAt = nil
    }

    private func tryNext() {
        close()
        guard !positions.isEmpty else {
            absence = nil
            return completion(nil)
        }
        let media = VLCMedia(url: item.url)
        media.addOptions(item.options)
        media.addOptions(AppConfig.shortReadOptions)
        media.addOption(":no-audio")
        media.addOption(":no-video")
        let next = VLCMediaPlayer()
        next.delegate = self
        next.media = media
        player = next
        timeout = Timer.scheduledTimer(withTimeInterval: AppConfig.lengthProbeTimeout, repeats: false) { [weak self] _ in
            self?.failed()
        }
        next.play()
    }

    private func failed() {
        guard player != nil else { return }
        positions.removeFirst()
        tryNext()
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { self.timeChanged() }
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async {
            // A short file can end before a time arrives.
            if self.player?.state == .ended || self.player?.state == .error { self.failed() }
        }
    }

    private func timeChanged() {
        guard let player, let position = positions.first else { return }
        let statedMs = player.media?.length.intValue ?? 0
        if statedMs > 0 {
            cancel()
            return completion(TimeMap(lengthMs: statedMs))
        }
        guard let soughtAt else {
            self.soughtAt = Date()
            player.position = Float(position)
            return
        }
        guard Date().timeIntervalSince(soughtAt) > AppConfig.seekSettleTime else { return }
        let ms = player.time.intValue
        guard ms > 0 else { return }
        cancel()
        completion(TimeMap(position: position, ms: ms))
    }
}
