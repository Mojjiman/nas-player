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
    /// Only Stash knows one; for files on the NAS see `pictureURL`.
    var coverURL: URL?
    var start: PlayStart = .resume
    /// From an earlier viewing: lets files without a stated length jump right away.
    var knownLengthMs: Int32 = 0

    /// Where a ready-made picture of the video should be. It may be missing.
    var pictureURL: URL? {
        switch source {
        case .stash: return coverURL
        case .smb: return Self.pictureURL(beside: url)
        }
    }

    /// Works on the escaped text, so that the name reaches the server exactly as it was listed.
    static func pictureURL(beside video: URL) -> URL? {
        guard var parts = URLComponents(url: video, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.percentEncodedPath
        guard let dot = path.lastIndex(of: "."), !path[dot...].contains("/") else { return nil }
        parts.percentEncodedPath = String(path[..<dot]) + AppConfig.pictureSuffix
        return parts.url
    }
}
