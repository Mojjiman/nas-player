import Foundation

/// A recording found in one of the user's folders.
struct NewVideo: Codable, Equatable, Identifiable {
    let source: VideoSource
    let title: String
    var id: VideoSource { source }
}

enum NewVideoRules {
    /// The recordings of the last days, newest first. Those without a date in their name are left out: VLC's
    /// folder listing has no other.
    static func newest(_ videos: [NewVideo], now: Date = Date(), calendar: Calendar = .current) -> [NewVideo] {
        guard let first = calendar.date(byAdding: .day, value: -AppConfig.newVideoDays, to: now) else { return [] }
        let day = calendar.dateComponents([.year, .month, .day], from: first)
        let since = String(format: "%04d%02d%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
        var seen: Set<VideoSource> = []
        // The same folder can be reached by way of two of the user's folders.
        let recent = videos.filter { (NewestFirst.date(in: $0.title) ?? "") >= since && seen.insert($0.source).inserted }
        return Array(NewestFirst.sorted(recent, name: \.title).prefix(AppConfig.newVideosKept))
    }
}
