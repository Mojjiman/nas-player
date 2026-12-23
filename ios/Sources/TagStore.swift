import Foundation

/// Keeps the tags in one JSON file on the iPhone.
final class TagStore: ObservableObject {
    @Published private(set) var library = TagLibrary()
    @Published private(set) var error: String?
    let fileURL: URL

    init() {
        fileURL = URL.applicationSupportDirectory.appendingPathComponent(AppConfig.tagFileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            library = try JSONDecoder().decode(TagLibrary.self, from: Data(contentsOf: fileURL))
        } catch {
            report("태그 파일을 읽지 못했습니다: \(error.localizedDescription)")
            keepUnreadableFile()
        }
    }

    func change(_ body: (inout TagLibrary) -> Void) {
        var next = library
        body(&next)
        guard next != library else { return }
        library = next
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(next).write(to: fileURL, options: .atomic)
            error = nil
        } catch {
            report("태그를 저장하지 못했습니다: \(error.localizedDescription)")
        }
    }

    /// The next save would overwrite it, and with it every tag.
    private func keepUnreadableFile() {
        let copy = fileURL.appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")
        do {
            try FileManager.default.copyItem(at: fileURL, to: copy)
        } catch {
            report("읽지 못한 태그 파일을 따로 보관하지 못했습니다: \(error.localizedDescription)")
        }
    }

    private func report(_ message: String) {
        error = message
        AppLog.shared.add(message)
    }
}
