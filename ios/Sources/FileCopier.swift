import Foundation
import MobileVLCKit

/// Copies a small file from the NAS. The app has no SMB client of its own, but VLC can write what it
/// reads to a file instead of playing it. The bundled VLC cannot decode JPEG, so pictures come this way.
final class FileCopier: NSObject, VLCMediaPlayerDelegate {
    private let media: () -> VLCMedia
    private var player: VLCMediaPlayer?
    private var absence: AbsenceWatch?
    private var completion: ((Bool) -> Void)?
    private var timeout: Timer?

    /// Reports false when it took too long. A missing file still counts as done, without a copy.
    init(_ url: URL, options: [String: Any], to file: URL, completion: @escaping (Bool) -> Void) {
        self.completion = completion
        media = {
            let media = VLCMedia(url: url)
            media.addOptions(options)
            media.addOption(":demux=dump")
            media.addOption(":demuxdump-file=\(file.path)")
            return media
        }
        super.init()
        absence = AbsenceWatch(left: { [weak self] in self?.close() }, returned: { [weak self] in self?.begin() })
        begin()
    }

    private func begin() {
        let next = VLCMediaPlayer()
        next.delegate = self
        next.media = media()
        player = next
        timeout = Timer.scheduledTimer(withTimeInterval: AppConfig.pictureCopyTimeout, repeats: false) { [weak self] _ in
            self?.finish(false)
        }
        next.play()
    }

    private func close() {
        timeout?.invalidate()
        player?.delegate = nil
        player?.stop()
        player = nil
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async {
            if self.player?.state == .ended || self.player?.state == .error { self.finish(true) }
        }
    }

    private func finish(_ isDone: Bool) {
        guard let completion else { return }
        self.completion = nil
        absence = nil
        close()
        completion(isDone)
    }
}
