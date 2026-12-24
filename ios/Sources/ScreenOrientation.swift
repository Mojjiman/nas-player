import UIKit

/// SwiftUI has no way to turn the screen, so the app delegate answers for the whole app from one value.
@MainActor
enum ScreenOrientation {
    /// The same as in Info.plist: the lists turn with the phone.
    private static let free: UIInterfaceOrientationMask = .allButUpsideDown
    private(set) static var allowed = free

    /// Turns the screen and keeps it there, also while the phone's rotation lock is on.
    static func lock(_ mask: UIInterfaceOrientationMask) {
        guard allowed != mask else { return }
        allowed = mask
        request(mask)
    }

    static func release() {
        guard allowed != free else { return }
        allowed = free
        request(.portrait)
    }

    /// Counts the requests, so that a late retry does not undo a newer one.
    private static var latest = 0

    private static func request(_ mask: UIInterfaceOrientationMask) {
        latest += 1
        let number = latest
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            turn(scene, to: mask, number, triesLeft: AppConfig.turnTries)
        }
    }

    /// While the player is still opening, iOS can go by the old orientations and refuse.
    private static func turn(
        _ scene: UIWindowScene, to mask: UIInterfaceOrientationMask, _ number: Int, triesLeft: Int
    ) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(AppConfig.turnDelay))
            let now = scene.effectiveGeometry.interfaceOrientation
            guard number == latest, now == .unknown || !mask.contains(.init(rawValue: 1 << UInt(now.rawValue))) else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                let reason = error.localizedDescription
                Task { @MainActor in
                    guard triesLeft <= 1 else { return turn(scene, to: mask, number, triesLeft: triesLeft - 1) }
                    AppLog.shared.add("화면을 돌리지 못했습니다: \(reason)")
                }
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        ScreenOrientation.allowed
    }
}
