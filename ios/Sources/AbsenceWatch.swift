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
