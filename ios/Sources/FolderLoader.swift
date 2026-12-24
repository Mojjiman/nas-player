import Foundation
import MobileVLCKit

struct FolderEntry: Identifiable, Hashable {
    let url: URL
    let name: String
    let isFolder: Bool
    let serverID: String
    var id: URL { url }

    /// Names the folder in saved pictures. The first server's folders go by their path alone, as before.
    var folderKey: String { serverID == NASServer.firstID ? url.path : serverID + url.path }

    /// Of a video.
    var source: VideoSource { .nas(path: url.path, serverID: serverID) }

    func playItem(options: [String: Any]) -> PlayItem {
        PlayItem(title: name, url: url, options: options, source: source)
    }
}

enum LoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
}

/// Lists an SMB folder with VLC's own SMB client, so browsing and playback use the same connection code.
final class FolderLoader: NSObject, ObservableObject, VLCMediaDelegate {
    /// Only failures go into the log: many folders read in a row would push out everything else.
    var isQuiet = false
    @Published private(set) var entries: [FolderEntry] = []
    @Published private(set) var state: LoadState = .idle
    private(set) var url: URL?
    private var serverID = ""
    private var media: VLCMedia?
    private var finished: (() -> Void)?
    private var absence: AbsenceWatch?

    func isLoaded(_ url: URL) -> Bool { self.url == url && state == .loaded }

    /// `finished` is called once, whether or not the folder could be read.
    func load(
        _ url: URL, serverID: String, options: [String: Any], finished: (() -> Void)? = nil
    ) {
        self.serverID = serverID
        self.finished = finished
        absence = AbsenceWatch(left: { [weak self] in self?.media = nil }, returned: { [weak self] in
            guard let self, self.state == .loading else { return }
            self.load(url, serverID: serverID, options: options, finished: self.finished)
        })
        state = .loading
        self.url = url
        let media = VLCMedia(url: url)
        media.addOptions(options)
        media.delegate = self
        self.media = media
        if !isQuiet { AppLog.shared.add("폴더 열기 \(url.absoluteString)") }
        let network = VLCMediaParsingOptions(rawValue: 1)  // VLCMediaParseNetwork
        let result = media.parse(options: network, timeout: AppConfig.folderParseTimeoutMilliseconds)
        if result != 0 { fail("폴더 읽기를 시작하지 못했습니다 (\(result))") }
    }

    func mediaDidFinishParsing(_ aMedia: VLCMedia) {
        DispatchQueue.main.async {
            guard aMedia === self.media else { return }
            self.finish(aMedia)
        }
    }

    private func finish(_ media: VLCMedia) {
        let done: UInt32 = 4  // VLCMediaParsedStatusDone
        guard media.parsedStatus.rawValue == done else {
            fail("폴더를 읽지 못했습니다 (상태 \(media.parsedStatus.rawValue)). 주소와 계정을 확인하세요.")
            return
        }
        var found: [FolderEntry] = []
        if let list = media.subitems {
            for index in 0..<max(0, list.count) {
                guard let child = list.media(at: UInt(index)), let url = child.url else { continue }
                guard !AppConfig.hiddenFileExtensions.contains(url.pathExtension.lowercased()) else { continue }
                let name = child.metaData.title ?? url.lastPathComponent
                found.append(FolderEntry(url: url, name: name, isFolder: child.mediaType == .directory, serverID: serverID))
            }
        }
        entries = found.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        state = .loaded
        if !isQuiet { AppLog.shared.add("폴더 항목 \(entries.count)개") }
        reportFinished()
    }

    private func fail(_ message: String) {
        state = .failed(message)
        AppLog.shared.add(message)
        reportFinished()
    }

    private func reportFinished() {
        absence = nil
        let report = finished
        finished = nil
        report?()
    }
}
