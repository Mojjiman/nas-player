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
    /// Stash has a cover picture; for files on the NAS one has to be taken from the video.
    var pictureURL: URL?
    var start: PlayStart = .resume
    /// From an earlier viewing: lets files without a stated length jump right away.
    var knownLengthMs: Int32 = 0
}
