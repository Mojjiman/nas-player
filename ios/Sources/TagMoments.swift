import Foundation

/// One tag together with the video it is in.
struct TagMoment: Identifiable, Equatable {
    let tag: TimeTag
    let video: TaggedVideo
    var id: UUID { tag.id }

    /// Tags from before 0.3.0 do not know when they were made.
    var createdAt: Date { tag.createdAt ?? video.updatedAt }
}

/// A video with its tags in the order of their times.
struct TagGroup: Identifiable {
    let video: TaggedVideo
    let moments: [TagMoment]
    var id: UUID { video.id }
}

enum TagOrder: String, CaseIterable, Identifiable {
    case newest = "최근에 단 순"
    case time = "영상 시간 순"
    case name = "이름순"
    var id: String { rawValue }
}

extension TagLibrary {
    /// Every tag that fits the search, across all videos.
    func moments(_ order: TagOrder, search: String = "") -> [TagMoment] {
        let found = matches(search).flatMap { video in video.tags.map { TagMoment(tag: $0, video: video) } }
        return Self.sorted(found, order)
    }

    /// Videos with the tags that fit the search; all of them when the title fits. The order is that of the
    /// videos.
    func groups(_ order: TagOrder, search: String = "") -> [TagGroup] {
        matches(search)
            .sorted {
                if order == .name { return Self.isBefore(VideoName($0.title).title, VideoName($1.title).title) }
                return $0.updatedAt > $1.updatedAt
            }
            .map { video in
                TagGroup(
                    video: video, moments: Self.sorted(video.tags.map { TagMoment(tag: $0, video: video) }, .time))
            }
    }

    private func matches(_ search: String) -> [TaggedVideo] {
        guard !search.isEmpty else { return videos }
        return videos.compactMap { video in
            if video.title.localizedCaseInsensitiveContains(search) { return video }
            var match = video
            match.tags = video.tags.filter { $0.name.localizedCaseInsensitiveContains(search) }
            return match.tags.isEmpty ? nil : match
        }
    }

    private static func sorted(_ moments: [TagMoment], _ order: TagOrder) -> [TagMoment] {
        moments.sorted { a, b in
            switch order {
            case .newest:
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            case .time:
                break
            case .name:
                // Without a name last.
                if a.tag.name.isEmpty != b.tag.name.isEmpty { return b.tag.name.isEmpty }
                if a.tag.name != b.tag.name { return isBefore(a.tag.name, b.tag.name) }
            }
            if a.video.title != b.video.title { return isBefore(a.video.title, b.video.title) }
            return a.tag.ms < b.tag.ms
        }
    }

    private static func isBefore(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }

    /// The names used most, to pick from when naming another tag.
    func commonNames(_ limit: Int) -> [String] {
        var counts: [String: Int] = [:]
        for tag in videos.flatMap(\.tags) where !tag.name.isEmpty { counts[tag.name, default: 0] += 1 }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : Self.isBefore($0.key, $1.key) }
            .prefix(limit).map(\.key)
    }

    /// Puts a deleted tag back where it was.
    mutating func restore(_ moment: TagMoment) {
        guard !videos.contains(where: { $0.tags.contains { $0.id == moment.id } }) else { return }
        if let index = videos.firstIndex(where: { $0.source == moment.video.source }) {
            videos[index].tags.append(moment.tag)
            videos[index].tags.sort { $0.ms < $1.ms }
        } else {
            var video = moment.video
            video.tags = [moment.tag]
            videos.append(video)
        }
    }
}

/// The tags of one video, in the order of their times.
extension [TimeTag] {
    /// The moment being watched: the last tag that was passed.
    func current(at ms: Int32) -> TimeTag? { last { $0.ms <= ms + AppConfig.tagReachedMs } }

    func next(after ms: Int32) -> TimeTag? { first { $0.ms > ms + AppConfig.tagReachedMs } }

    /// Shortly after a tag the one before it is meant, as with songs.
    func previous(before ms: Int32) -> TimeTag? { last { $0.ms < ms - AppConfig.tagBackMs } }

    /// The tag closest to `ms`, if it is within `reach`.
    func nearest(to ms: Double, within reach: Double) -> TimeTag? {
        self.min { abs(Double($0.ms) - ms) < abs(Double($1.ms) - ms) }
            .flatMap { abs(Double($0.ms) - ms) <= reach ? $0 : nil }
    }
}
