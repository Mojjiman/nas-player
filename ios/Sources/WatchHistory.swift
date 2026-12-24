import Foundation

struct WatchedVideo: Codable, Identifiable, Equatable {
    var source: VideoSource
    var title: String
    /// 0 while unknown.
    var lengthMs: Int32
    var positionMs: Int32
    var openedAt: Date
    var id: VideoSource { source }

    var progress: Double {
        lengthMs > 0 ? min(1, max(0, Double(positionMs) / Double(lengthMs))) : 0
    }

    var isFinished: Bool { progress >= AppConfig.finishedShare }
    /// nil when there is nothing worth going back to.
    var resumeMs: Int32? { positionMs >= AppConfig.resumeAfterMs && !isFinished ? positionMs : nil }
}

/// Opened videos and how far each was watched. Plain data, so it can be tested without a phone.
struct WatchHistory: Codable, Equatable {
    var version = 1
    /// Newest first.
    var videos: [WatchedVideo] = []

    func video(for source: VideoSource) -> WatchedVideo? {
        videos.first { $0.source == source }
    }

    var unfinished: [WatchedVideo] { videos.filter { $0.resumeMs != nil } }

    mutating func opened(_ source: VideoSource, title: String, now: Date = Date()) {
        var video = video(for: source)
            ?? WatchedVideo(source: source, title: title, lengthMs: 0, positionMs: 0, openedAt: now)
        video.title = title
        video.openedAt = now
        videos.removeAll { $0.source == source }
        videos.insert(video, at: 0)
        if videos.count > AppConfig.maxHistory { videos.removeLast(videos.count - AppConfig.maxHistory) }
    }

    mutating func watched(_ source: VideoSource, toMs positionMs: Int32, lengthMs: Int32) {
        guard let index = videos.firstIndex(where: { $0.source == source }) else { return }
        videos[index].positionMs = positionMs
        if lengthMs > 0 { videos[index].lengthMs = lengthMs }
    }

    mutating func remove(_ source: VideoSource) {
        videos.removeAll { $0.source == source }
    }
}
