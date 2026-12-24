import Foundation
import MobileVLCKit

/// In-app log. There is no Xcode debugger in this setup, so this is how problems on the phone are read.
final class AppLog: ObservableObject {
    static let shared = AppLog()
    @Published private(set) var lines: [String] = []
    /// Apart from `lines`: VLC warns so often that the app's own lines would be gone within seconds.
    @Published private(set) var vlcLines: [String] = []
    /// The app's own lines from before this start, to see what led to a crash.
    @Published private(set) var earlier: [String] = []
    private let queue = DispatchQueue(label: "local.nasplayer.log", qos: .utility)
    /// Only for `queue`.
    private var file: FileHandle?
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private init() { queue.async { self.openFile() } }

    private func openFile() {
        let url = URL.cachesDirectory.appendingPathComponent(AppConfig.logFileName)
        do {
            var kept: [String] = []
            if FileManager.default.fileExists(atPath: url.path) {
                let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
                kept = text.split(separator: "\n").suffix(AppConfig.maxLogLines).map(String.init)
                DispatchQueue.main.async { self.earlier = kept }
            }
            kept.append("--- \(Date().formatted(date: .numeric, time: .standard)) 시작\n")
            try Data(kept.joined(separator: "\n").utf8).write(to: url, options: .atomic)
            let file = try FileHandle(forWritingTo: url)
            try file.seekToEnd()
            self.file = file
        } catch {
            add("로그 파일을 열지 못했습니다: \(error.localizedDescription)")
        }
    }

    private func keep(_ line: String) {
        queue.async {
            guard let file = self.file else { return }
            do {
                try file.write(contentsOf: Data((line + "\n").utf8))
            } catch {
                self.file = nil
                self.add("로그 파일에 쓰지 못했습니다: \(error.localizedDescription)")
            }
        }
    }

    func add(_ text: String) { add(text, to: \.lines) }

    func addVLC(_ text: String) { add(text, to: \.vlcLines) }

    private func add(_ text: String, to list: ReferenceWritableKeyPath<AppLog, [String]>) {
        let clean = Self.redact(text)
        DispatchQueue.main.async {
            let line = "\(self.formatter.string(from: Date())) \(clean)"
            self[keyPath: list].append(line)
            if list == \AppLog.lines { self.keep(line) }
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
