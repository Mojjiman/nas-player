import SwiftUI

/// Defaults for every video; the player's own menu changes only the video being watched.
final class PlaybackSettings: ObservableObject {
    @AppStorage("playbackRate") var rate = 1.0
    @AppStorage("skipSeconds") var skipSeconds = AppConfig.defaultSkipSeconds
    @AppStorage("holdRate") var holdRate = AppConfig.defaultHoldRate
    @AppStorage("resumePlayback") var resumes = true
    @AppStorage("turnsToLandscape") var turnsToLandscape = true
    @AppStorage("fillScreen") var fillsScreen = false

    static func rateText(_ rate: Double) -> String { "\(rate.formatted())배" }
}
