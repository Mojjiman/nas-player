import Foundation

/// Hands on only the newest of many wishes. Whoever works through them never sees the ones in between.
final class NewestWish<Wish> {
    private let lock = NSLock()
    private var wish: Wish?
    private var isBusy = false

    /// True when somebody has to start working.
    func put(_ next: Wish) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        wish = next
        defer { isBusy = true }
        return !isBusy
    }

    /// nil when there is nothing left to do; the next `put` then asks for a new start.
    func take() -> Wish? {
        lock.lock()
        defer { lock.unlock() }
        defer { wish = nil }
        if wish == nil { isBusy = false }
        return wish
    }

    /// Tries a wish once more, unless there is a newer one.
    func putBack(_ old: Wish) {
        lock.lock()
        defer { lock.unlock() }
        if wish == nil { wish = old }
    }

    var hasNext: Bool {
        lock.lock()
        defer { lock.unlock() }
        return wish != nil
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        wish = nil
    }
}

/// Keeps what was used last, up to a total size.
struct Shelf<Key: Hashable, Value> {
    let limit: Int
    private var items: [Key: (value: Value, size: Int)] = [:]
    /// The one used longest ago comes first.
    private var order: [Key] = []
    private(set) var size = 0

    init(limit: Int) { self.limit = limit }

    mutating func value(_ key: Key) -> Value? {
        guard let item = items[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return item.value
    }

    func contains(_ key: Key) -> Bool { items[key] != nil }

    mutating func put(_ value: Value, size newSize: Int, for key: Key) {
        remove(key)
        guard newSize <= limit else { return }
        items[key] = (value, newSize)
        order.append(key)
        size += newSize
        while size > limit, let oldest = order.first { remove(oldest) }
    }

    private mutating func remove(_ key: Key) {
        guard let old = items.removeValue(forKey: key) else { return }
        size -= old.size
        order.removeAll { $0 == key }
    }

    mutating func removeAll() {
        items = [:]
        order = []
        size = 0
    }
}

/// On the seek bar one point can be half a minute. Once the finger has rested, small movements around that
/// place go in small steps; a larger one takes the position back to the finger.
struct FineScrub {
    private var anchor: (x: Double, ms: Double)?
    var isActive: Bool { anchor != nil }

    mutating func rest(atX x: Double, ms: Double) { anchor = (x, ms) }

    mutating func end() { anchor = nil }

    mutating func ms(atX x: Double, coarseMs: Double, lengthMs: Double) -> Double {
        guard let anchor, abs(x - anchor.x) <= AppConfig.fineReach else {
            self.anchor = nil
            return coarseMs
        }
        return min(max(0, anchor.ms + (x - anchor.x) * AppConfig.fineMsPerPoint), lengthMs)
    }
}

/// Pulling the finger up from the seek bar gives up the jump.
struct CancelPull: Equatable {
    private(set) var isActive = false
    /// How far on the way to giving up the finger is, 0...1.
    private(set) var share = 0.0

    /// `up` is how far above the place it came down the finger is.
    mutating func move(up: Double) {
        isActive = up > (isActive ? AppConfig.cancelReturn : AppConfig.cancelReach)
        share = min(1, max(0, (up - AppConfig.cancelSlack) / (AppConfig.cancelReach - AppConfig.cancelSlack)))
    }
}

/// Taps one after the other on one side of the picture. Each one skips a little further.
struct SkipSeries: Equatable {
    let isForward: Bool
    private(set) var seconds = 0

    init(isForward: Bool) { self.isForward = isForward }

    mutating func add(_ step: Int) { seconds += step }

    /// Whether a tap there skips forward or back; nil in the middle.
    static func isForward(x: Double, width: Double) -> Bool? {
        guard width > 0 else { return nil }
        if x < width * AppConfig.tapSideShare { return false }
        return x > width * (1 - AppConfig.tapSideShare) ? true : nil
    }
}
