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

    private static func request(_ mask: UIInterfaceOrientationMask) {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                AppLog.shared.add("화면을 돌리지 못했습니다: \(error.localizedDescription)")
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
