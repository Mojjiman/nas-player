import Combine
import MobileVLCKit
import UIKit

/// iOS cuts the connections of an app that is not on the screen, and VLC then waits for them forever.
/// Whoever reads from the NAS drops its work on leaving and starts anew on returning.
final class AbsenceWatch {
    private var links: Set<AnyCancellable> = []
    private var isAway = false

    init(left: @escaping () -> Void = {}, returned: @escaping () -> Void) {
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in
            self?.isAway = true
            left()
        }.store(in: &links)
        center.publisher(for: UIApplication.willEnterForegroundNotification).sink { [weak self] _ in
            guard let self, self.isAway else { return }
            self.isAway = false
            returned()
        }.store(in: &links)
    }
}

extension VLCMediaPlayer {
    /// Stopping waits for whatever the player is stuck in, and so does every question to it until then.
    /// So it is stopped elsewhere, and nobody may ask it anything after this.
    func retire() {
        delegate = nil
        // VLC does not hold on to the view it draws into.
        let canvas = drawable
        DispatchQueue.global(qos: .utility).async {
            self.stop()
            DispatchQueue.main.async {
                self.drawable = nil
                withExtendedLifetime(canvas) {}
            }
        }
    }
}
