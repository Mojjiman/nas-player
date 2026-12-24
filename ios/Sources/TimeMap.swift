import Foundation

/// Links byte positions (0...1) of a file to playback times, for files whose container
/// has no length (MPEG-TS). VLC refuses to seek those by time over a network.
struct TimeMap {
    private var points: [(position: Double, ms: Double)]

    /// `ms` is the playback time found at `position`; both must be above zero.
    init(position: Double, ms: Int32) {
        points = [(0, 0), (position, Double(ms)), (1, Double(ms) / position)]
    }

    init(lengthMs: Int32) { points = [(0, 0), (1, Double(lengthMs))] }

    var lengthMs: Int32 { Int32(points[points.count - 1].ms) }

    func position(forMs target: Int32) -> Double {
        let ms = min(max(Double(target), 0), points[points.count - 1].ms)
        for (a, b) in zip(points, points.dropFirst()) where ms <= b.ms {
            return a.position + (b.position - a.position) * (ms - a.ms) / (b.ms - a.ms)
        }
        return 1
    }

    /// Each place a seek really landed makes the next one more exact.
    mutating func add(position: Double, ms: Int32) {
        let ms = Double(ms)
        guard position > 0, position < 1, ms > 0 else { return }
        points.removeAll { point in
            !((point.position < position && point.ms < ms) || (point.position > position && point.ms > ms))
        }
        points.append((position, ms))
        // Landed beyond the estimated end: the file is longer than thought.
        if !points.contains(where: { $0.position == 1 }) { points.append((1, ms / position)) }
        points.sort { $0.position < $1.position }
    }
}
