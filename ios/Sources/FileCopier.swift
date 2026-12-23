import Foundation
import MobileVLCKit

/// Copies a small file from the NAS. The app has no SMB client of its own, but VLC can write what it
/// reads to a file instead of playing it. The bundled VLC cannot decode JPEG, so pictures come this way.
final class FileCopier: NSObject, VLCMediaPlayerDelegate {
    private let player = VLCMediaPlayer()
    private var completion: ((Bool) -> Void)?
    private var timeout: Timer?

    /// Reports false when it took too long. A missing file still counts as done, without a copy.
    init(_ url: URL, options: [String: Any], to file: URL, completion: @escaping (Bool) -> Void) {
        self.completion = completion
        super.init()
        let media = VLCMedia(url: url)
        media.addOptions(options)
        media.addOption(":demux=dump")
        media.addOption(":demuxdump-file=\(file.path)")
        player.delegate = self
        player.media = media
        timeout = Timer.scheduledTimer(withTimeInterval: AppConfig.pictureCopyTimeout, repeats: false) { [weak self] _ in
            self?.finish(false)
        }
        player.play()
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async {
            if self.player.state == .ended || self.player.state == .error { self.finish(true) }
        }
    }

    private func finish(_ isDone: Bool) {
        guard let completion else { return }
        self.completion = nil
        timeout?.invalidate()
        player.delegate = nil
        player.stop()
        completion(isDone)
    }
}
