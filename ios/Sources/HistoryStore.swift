import Foundation

/// Keeps the watch history in one JSON file on the iPhone.
final class HistoryStore: ObservableObject {
    @Published private(set) var history = WatchHistory()
    private let fileURL = URL.applicationSupportDirectory.appendingPathComponent(AppConfig.historyFileName)

    init() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            history = try JSONDecoder().decode(WatchHistory.self, from: Data(contentsOf: fileURL))
        } catch {
            AppLog.shared.add("시청 기록을 읽지 못해 새로 시작합니다: \(error.localizedDescription)")
        }
    }

    func change(_ body: (inout WatchHistory) -> Void) {
        var next = history
        body(&next)
        guard next != history else { return }
        history = next
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: fileURL, options: .atomic)
        } catch {
            AppLog.shared.add("시청 기록을 저장하지 못했습니다: \(error.localizedDescription)")
        }
    }
}
