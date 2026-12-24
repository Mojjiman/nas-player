import Foundation

/// Consecutive pictures of a recording, still packed, beginning with a key frame.
struct FrameStrip {
    struct Frame {
        /// Playing time in ticks of 1/90000 s.
        let ticks: Int64
        /// Place in the file.
        let start: UInt64
        let isKey: Bool
        let data: [UInt8]
    }

    /// In the order of the file, which is the order of decoding.
    let frames: [Frame]
    /// Numbers into `frames` in the order in which they are shown.
    private let order: [Int]

    /// Left out are pictures that build on others from before the strip, and the last ones when more follow in
    /// the file: some that belong between them may not be here yet.
    init(_ frames: [Frame], isAtEnd: Bool) {
        self.frames = frames
        let begin = frames.first?.ticks ?? 0
        let newest = frames.map(\.ticks).max() ?? 0
        let end = isAtEnd ? newest : newest - AppConfig.stepSettleTicks
        order = frames.indices.filter { frames[$0].ticks >= begin && frames[$0].ticks <= end }
            .sorted { frames[$0].ticks < frames[$1].ticks }
    }

    /// Places in the order of showing.
    var places: Range<Int> { order.indices }

    func ticks(at place: Int) -> Int64 { frames[order[place]].ticks }

    /// nil when there is nothing to show.
    func nearest(to ticks: Int64) -> Int? {
        places.min { abs(self.ticks(at: $0) - ticks) < abs(self.ticks(at: $1) - ticks) }
    }

    /// The last key frame up to that time.
    func key(before ticks: Int64) -> Frame? { frames.last { $0.isKey && $0.ticks <= ticks } }

    /// What has to be decoded, one after the other, to see the pictures at these places.
    func needed(for shown: ClosedRange<Int>) -> ArraySlice<Frame> {
        let begin = ticks(at: shown.lowerBound)
        let first = frames.lastIndex { $0.isKey && $0.ticks <= begin } ?? 0
        let last = shown.map { order[$0] }.max() ?? first
        return frames[first...max(first, last)]
    }
}

/// Tells which picture of a recording is the one VLC shows: the time it reports is only roughly right.
enum PictureMatch {
    static let width = 160
    static let height = 90

    /// Mean difference between two small grey pictures. A different overall brightness does not count: VLC and
    /// iOS do not turn colours into grey in quite the same way.
    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        func mean(_ picture: [UInt8]) -> Double { Double(picture.reduce(0) { $0 + Int($1) }) / Double(picture.count) }
        let shift = mean(a) - mean(b)
        return zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1) - shift) } / Double(a.count)
    }

    /// The best of some pictures. When nothing moves all are alike, and then the one closest in time counts.
    static func best(for shot: [UInt8], at ticks: Int64, among pictures: [Int64: [UInt8]]) -> Int64? {
        func score(_ picture: (key: Int64, value: [UInt8])) -> Double {
            difference(shot, picture.value) + Double(abs(picture.key - ticks)) / 90_000 * AppConfig.stepTimeWeight
        }
        return pictures.map { (ticks: $0.key, score: score($0)) }.min { $0.score < $1.score }?.ticks
    }
}
