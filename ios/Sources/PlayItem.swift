import Foundation

struct PlayItem: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
    let options: [String: Any]
    let source: VideoSource
    /// Set when opened from a tag.
    var startMs: Int32?
    /// From an earlier viewing: lets files without a stated length jump right away.
    var knownLengthMs: Int32 = 0
}
