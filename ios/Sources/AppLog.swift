import Foundation
import MobileVLCKit

/// In-app log. There is no Xcode debugger in this setup, so this is how problems on the phone are read.
final class AppLog: ObservableObject {
    static let shared = AppLog()
    @Published private(set) var lines: [String] = []
    /// Apart from `lines`: VLC warns so often that the app's own lines would be gone within seconds.
    @Published private(set) var vlcLines: [String] = []
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    func add(_ text: String) { add(text, to: \.lines) }

    func addVLC(_ text: String) { add(text, to: \.vlcLines) }

    private func add(_ text: String, to list: ReferenceWritableKeyPath<AppLog, [String]>) {
        let clean = Self.redact(text)
        DispatchQueue.main.async {
            self[keyPath: list].append("\(self.formatter.string(from: Date())) \(clean)")
            let extra = self[keyPath: list].count - AppConfig.maxLogLines
            if extra > 0 { self[keyPath: list].removeFirst(extra) }
        }
    }

    /// VLC prints whole URLs, and the Stash stream URL carries the API key.
    static func redact(_ text: String) -> String {
        text
            .replacingOccurrences(of: #"(?i)(apikey=)[^&\s'"]+"#, with: "$1***", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(smb-pwd=).*"#, with: "$1***", options: .regularExpression)
            .replacingOccurrences(of: #"://[^/\s@]+@"#, with: "://***@", options: .regularExpression)
    }
}

final class VLCLogBridge: NSObject, VLCLogging {
    // 2 = info: VideoToolbox (hardware decoding) announces itself at this level.
    var level: VLCLogLevel = VLCLogLevel(rawValue: 2)!

    func handleMessage(_ message: String, logLevel level: VLCLogLevel, context: VLCLogContext?) {
        AppLog.shared.addVLC("[vlc\(level.rawValue) \(context?.module ?? "-")] \(message)")
    }
}
