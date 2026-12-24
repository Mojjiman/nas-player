import Foundation

/// Changes the brightness by dragging up and down on the left half of the picture. Plain numbers, so it can be
/// tested without a phone.
struct BrightnessDrag: Equatable {
    /// 0...1
    private(set) var level: Double

    init(from level: Double) { self.level = min(1, max(0, level)) }

    /// `step` is in points since the last call, downwards. Cut off at every step, so turning back at a limit
    /// works at once.
    mutating func move(step: Double) { level = min(1, max(0, level - step / AppConfig.brightnessReach)) }

    /// Drags from the upper and lower edge belong to the system.
    static func begins(x: Double, y: Double, width: Double, height: Double) -> Bool {
        x < width / 2 && y > AppConfig.brightnessEdge && y < height - AppConfig.brightnessEdge
    }
}
