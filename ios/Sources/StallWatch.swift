import Foundation

/// Decides whether playback is stuck for good. VLC waits for an answer of the server without any time
/// limit, so a connection that died silently would keep the picture frozen forever.
struct StallWatch {
    struct Sample {
        let at: TimeInterval
        /// False while the user has paused, and after the end.
        let shouldPlay: Bool
        let timeMs: Int32
        /// VLC's counter; it wraps around in files over 2 GB.
        let readBytes: Int32
    }

    enum Verdict { case idle, moving, slow, stalled }

    private var last: Sample?
    /// When the time last moved.
    private var movedAt: TimeInterval = 0
    /// When data last arrived.
    private var readAt: TimeInterval = 0

    /// How long the picture has stood still.
    var secondsStopped: TimeInterval { last.map { $0.at - movedAt } ?? 0 }

    mutating func reset() { last = nil }

    mutating func check(_ next: Sample) -> Verdict {
        let before = last
        last = next
        // A long gap means that the app was asleep; then nothing is known about the time in between.
        guard next.shouldPlay, let before, before.shouldPlay, next.at - before.at < AppConfig.stallSampleGap,
              next.timeMs == before.timeMs else {
            movedAt = next.at
            readAt = next.at
            return next.shouldPlay ? .moving : .idle
        }
        if next.readBytes != before.readBytes { readAt = next.at }
        let patience = next.timeMs > 0 ? AppConfig.stallTime : AppConfig.stallOpenTime
        return next.at - readAt >= patience ? .stalled : .slow
    }

    /// VLC reports a lost connection as the end of the file. `share` is how much of the file was played.
    static func brokeOff(atShare share: Double, lengthMs: Int32) -> Bool {
        share > 0 && share < AppConfig.finishedShare && (1 - share) * Double(lengthMs) > AppConfig.brokenOffMs
    }
}

/// Notices sound that iOS has stopped without VLC knowing. The pictures go on alone for a while, but the next jump
/// waits for the sound without end.
struct SilenceWatch {
    private var shown: Int32 = 0
    private var played: Int32 = 0
    private var silentSince: TimeInterval = 0
    /// Sound was heard since the last alarm. A video without sound, or with a long gap in it, gives one at most.
    private var isArmed = false

    /// `shown` and `played` are VLC's counts of pictures and pieces of sound.
    mutating func check(at now: TimeInterval, isRunning: Bool, shown: Int32, played: Int32) -> Bool {
        let hasSound = played != self.played
        if hasSound { isArmed = true }
        if hasSound || !isRunning || shown == self.shown { silentSince = now }
        self.shown = shown
        self.played = played
        guard isArmed, now - silentSince >= AppConfig.silenceTime else { return false }
        isArmed = false
        return true
    }
}
