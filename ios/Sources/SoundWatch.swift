import AVFoundation
import Combine

private let quietMark = "local.nasplayer.quiet"
/// AVAudioSession.InterruptionReason.appWasSuspended, which is marked as deprecated.
private let appWasSuspended: UInt = 1

/// Keeps VLC's sound running. When iOS stops the sound behind VLC's back, VLC waits for it without end, and the
/// picture stands still with it.
final class SoundWatch {
    enum Change {
        case interrupted
        /// The interruption is over, and iOS wants the video to go on or not.
        case mayGoOn, over
        /// Everything about sound has to be set up again.
        case lost
    }

    private var links: Set<AnyCancellable> = []
    private static var screens = 0

    /// Counted by VLC like one of its players, see `holdSession`.
    private static let placeholder = NSObject()

    init(changed: @escaping (Change) -> Void) {
        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.interruptionNotification).sink { note in
            let info = note.userInfo ?? [:]
            guard info[quietMark] == nil else { return }
            let began = info[AVAudioSessionInterruptionTypeKey] as? UInt
                == AVAudioSession.InterruptionType.began.rawValue
            let options = AVAudioSession.InterruptionOptions(
                rawValue: info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            let reason = info[AVAudioSessionInterruptionReasonKey] as? UInt
            // iOS reports on returning that the app was asleep. The video is opened again then anyway.
            guard reason != appWasSuspended else { return }
            // Later, so that VLC has dealt with it by then.
            DispatchQueue.main.async {
                AppLog.shared.add("소리 중단: \(began ? "시작" : "끝"), 이유 \(reason.map(String.init) ?? "-"), "
                    + "이어도 됨 \(options.contains(.shouldResume))")
                changed(began ? .interrupted : options.contains(.shouldResume) ? .mayGoOn : .over)
            }
        }.store(in: &links)
        center.publisher(for: AVAudioSession.mediaServicesWereResetNotification).sink { _ in
            DispatchQueue.main.async {
                AppLog.shared.add("iOS의 소리 서비스가 다시 시작됨")
                changed(.lost)
            }
        }.store(in: &links)
        center.publisher(for: AVAudioSession.routeChangeNotification).sink { note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            AppLog.shared.add("소리 나가는 곳 바뀜: 이유 \(reason.map(String.init) ?? "-"), \(Self.route)")
        }.store(in: &links)
    }

    static var route: String {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue)
        return outputs.isEmpty ? "없음" : outputs.joined(separator: "+")
    }

    /// VLC writes sound into a buffer and sleeps until iOS has played it. If iOS has stopped, that never ends, and
    /// the player cannot even be closed. VLC gives up waiting when it hears of an interruption, so it is told of one.
    /// This reaches every player that has sound at the moment.
    static func releaseWaitingPlayers() {
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(),
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue, quietMark: true,
            ])
    }

    // MARK: Session

    /// A video opens; the sound session stays on until the last one is closed.
    static func enter() {
        screens += 1
        holdSession()
        do {
            // Without the playback category the silent switch mutes videos.
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            AppLog.shared.add("오디오 세션 오류: \(error.localizedDescription)")
        }
    }

    /// Called when the player has really stopped.
    static func leave() {
        screens -= 1
        if screens == 0 { turnOff() }
    }

    /// Otherwise iOS interrupts the sound of an app that sleeps with its session on.
    static func turnOff() {
        do {
            // Music of another app goes on.
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            AppLog.shared.add("오디오 세션을 끄지 못함: \(error.localizedDescription)")
        }
    }

    /// VLC turns the session of the whole app off when the last player with sound pauses or closes. If another one
    /// starts at that moment, its sound is cut off without it knowing. With one more in VLC's list, that never
    /// happens.
    private static func holdSession() {
        let shared = Selector(("sharedInstance")), add = Selector(("addAoutInstance:"))
        guard let list = NSClassFromString("SessionManager") as? NSObject.Type, list.responds(to: shared),
              let manager = list.perform(shared)?.takeUnretainedValue() as? NSObject, manager.responds(to: add) else {
            return AppLog.shared.add("VLC의 소리 목록을 찾지 못함")
        }
        manager.perform(add, with: placeholder)
    }
}
