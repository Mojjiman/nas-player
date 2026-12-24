import Foundation

/// Where a video comes from, without addresses or passwords: those stay in the settings,
/// so tags survive a new NAS address or API key.
enum VideoSource: Codable, Hashable {
    /// `server` is missing for the first server, as in everything saved before there could be several.
    /// Make these with `nas`, so that the same video never has two forms.
    case smb(path: String, server: String? = nil)
    case stash(id: String)

    static func nas(path: String, serverID: String) -> VideoSource {
        .smb(path: path, server: serverID == NASServer.firstID ? nil : serverID)
    }

    /// Empty for Stash.
    var serverID: String {
        guard case .smb(_, let server) = self else { return "" }
        return server ?? NASServer.firstID
    }
}

struct TimeTag: Codable, Identifiable, Equatable {
    var id = UUID()
    var ms: Int32
    var name: String
    /// Missing in tags from before 0.3.0.
    var createdAt: Date?
    /// Only for a stretch of the video. Missing for a single moment and in tags from before 0.8.0.
    var endMs: Int32?
}

struct TaggedVideo: Codable, Identifiable, Equatable {
    var id = UUID()
    var source: VideoSource
    var title: String
    /// 0 while unknown.
    var lengthMs: Int32
    var tags: [TimeTag]
    var updatedAt: Date
}

/// All time tags. Plain data, so it can be tested without a phone.
struct TagLibrary: Codable, Equatable {
    var version = 1
    var videos: [TaggedVideo] = []

    var tagCount: Int { videos.reduce(0) { $0 + $1.tags.count } }

    func video(for source: VideoSource) -> TaggedVideo? {
        videos.first { $0.source == source }
    }

    /// A tag this close to an existing one is a double tap, not a new moment.
    static let sameMomentMs: Int32 = 1000
    static let sameLengthMs: Int32 = 2000

    /// Returns the tag at that moment and whether it is new.
    mutating func add(
        ms: Int32, to source: VideoSource, title: String, lengthMs: Int32, now: Date = Date()
    ) -> (tag: TimeTag, isNew: Bool) {
        let index: Int
        if let found = videos.firstIndex(where: { $0.source == source }) {
            index = found
        } else {
            videos.append(TaggedVideo(source: source, title: title, lengthMs: lengthMs, tags: [], updatedAt: now))
            index = videos.count - 1
        }
        if let known = videos[index].tags.first(where: { abs($0.ms - ms) < Self.sameMomentMs }) { return (known, false) }
        let tag = TimeTag(ms: ms, name: "", createdAt: now)
        videos[index].tags.append(tag)
        videos[index].tags.sort { $0.ms < $1.ms }
        videos[index].updatedAt = now
        if lengthMs > 0 { videos[index].lengthMs = lengthMs }
        return (tag, true)
    }

    mutating func rename(_ tagID: UUID, to name: String) {
        for v in videos.indices {
            for t in videos[v].tags.indices where videos[v].tags[t].id == tagID {
                videos[v].tags[t].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    /// Makes the tag a stretch that ends there, or a single moment again. Returns whether that is possible.
    @discardableResult
    mutating func setEnd(_ tagID: UUID, toMs endMs: Int32?) -> Bool {
        for v in videos.indices {
            guard let t = videos[v].tags.firstIndex(where: { $0.id == tagID }) else { continue }
            if let endMs, !videos[v].tags[t].canEnd(atMs: endMs) { return false }
            videos[v].tags[t].endMs = endMs
            return true
        }
        return false
    }

    mutating func remove(_ tagID: UUID) {
        for v in videos.indices { videos[v].tags.removeAll { $0.id == tagID } }
        videos.removeAll { $0.tags.isEmpty }
    }

    /// Called once the length of an opened video is known. A file that was moved keeps its
    /// tags: same name and same length means the same recording. Returns whether anything changed.
    mutating func opened(_ source: VideoSource, title: String, lengthMs: Int32) -> Bool {
        guard lengthMs > 0 else { return false }
        if let index = videos.firstIndex(where: { $0.source == source }) {
            guard videos[index].lengthMs <= 0 else { return false }
            videos[index].lengthMs = lengthMs
            return true
        }
        guard case .smb = source, let index = videos.firstIndex(where: {
            guard case .smb = $0.source else { return false }
            return $0.title == title && $0.lengthMs > 0 && abs($0.lengthMs - lengthMs) <= Self.sameLengthMs
        }) else { return false }
        videos[index].source = source
        return true
    }
}
