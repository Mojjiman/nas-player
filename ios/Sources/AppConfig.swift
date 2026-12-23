import Foundation

enum AppConfig {
    static let keychainService = "local.nasplayer.secrets"
    static let maxLogLines = 500
    static let visibleLogLines = 200
    static let folderParseTimeoutMilliseconds: Int32 = 20_000
    static let networkCachingMilliseconds = 1500
    static let stashPageSize = 50
    static let stashTimeout: TimeInterval = 15
    static let skipSeconds: Int32 = 10
    /// Not 1.0: too close to the end there is nothing left to play and no time arrives.
    static let lengthProbePositions = [0.99, 0.9]
    static let lengthProbeAfterMs: Int32 = 1500
    static let lengthProbeTimeout: TimeInterval = 8
    /// Time reports sooner than this after a jump can still be from before it.
    static let seekSettleTime: TimeInterval = 0.15
    static let seekToleranceMs: Int32 = 2000
    static let seekTries = 5
    static let statsInterval: TimeInterval = 1
    static let tagFileName = "tags.json"
    static let controlsHideDelay: TimeInterval = 4
}
