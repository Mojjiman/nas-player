import Foundation

enum PlayStart {
    /// Where the last viewing stopped, if the user wants that.
    case resume
    case beginning
    case at(ms: Int32)
}

struct PlayItem: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
    let options: [String: Any]
    let source: VideoSource
    /// Only Stash has one; files on the NAS can have pictures beside them, see `pictureURL(beside:suffix:)`.
    var coverURL: URL?
    var start: PlayStart = .resume
    /// The stretch to play over and over.
    var repeats: RangeRepeat?
    /// From an earlier viewing: lets files without a stated length jump right away.
    var knownLengthMs: Int32 = 0

    /// Where a picture made for the video would be. It may be missing. Works on the escaped
    /// text, so that the name reaches the server exactly as it was listed.
    static func pictureURL(beside video: URL, suffix: String) -> URL? {
        guard var parts = URLComponents(url: video, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.percentEncodedPath
        guard let dot = path.lastIndex(of: "."), !path[dot...].contains("/") else { return nil }
        parts.percentEncodedPath = String(path[..<dot]) + suffix
        return parts.url
    }
}
