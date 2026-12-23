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
    static let statsInterval: TimeInterval = 1
    static let controlsHideDelay: TimeInterval = 4
}
