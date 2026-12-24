import SwiftUI

/// Looks through the user's folders for new recordings. What was found is shown right away the next time.
@MainActor
final class NewVideoStore: ObservableObject {
    @Published private(set) var videos: [NewVideo] = []
    private var lookedAt: Date?
    private var lookedIn: [NASFolder] = []
    private let fileURL = URL.cachesDirectory.appendingPathComponent(AppConfig.newVideosFileName)

    init() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            videos = try JSONDecoder().decode([NewVideo].self, from: Data(contentsOf: fileURL))
        } catch {
            AppLog.shared.add("새 영상 목록을 읽지 못했습니다: \(error.localizedDescription)")
        }
    }

    /// `isAsked`: the user wants it now, however short ago the last look was.
    func look(in settings: ServerSettings, with thumbnails: ThumbnailStore, isAsked: Bool = false) async {
        let folders = settings.nas.folders
        let isFresh = lookedAt.map { Date().timeIntervalSince($0) < AppConfig.newVideosFreshTime } ?? false
        guard isAsked || !isFresh || folders != lookedIn else { return }
        let startedAt = Date()
        var found: [NewVideo] = []
        var inside: [FolderEntry] = []
        var missing = 0
        let roots = settings.nas.folders.compactMap(settings.entry)
        for entries in await list(roots, settings, thumbnails) {
            guard let entries else {
                missing += 1
                continue
            }
            found += Self.videos(in: entries)
            inside += entries.filter(\.isFolder)
        }
        for entries in await list(Array(inside.prefix(AppConfig.newVideoFolders)), settings, thumbnails) {
            if let entries { found += Self.videos(in: entries) } else { missing += 1 }
        }
        guard !Task.isCancelled else { return }
        AppLog.shared.add(String(
            format: "새 영상 찾기: 폴더 %d개, 못 읽음 %d개, 영상 %d개, %.1f초", roots.count + inside.count, missing, found.count,
            Date().timeIntervalSince(startedAt)))
        // While the NAS cannot be reached the old list stays.
        guard missing == 0 || !found.isEmpty else { return }
        lookedAt = Date()
        lookedIn = folders
        let next = NewVideoRules.newest(found)
        guard next != videos else { return }
        videos = next
        do {
            try JSONEncoder().encode(next).write(to: fileURL, options: .atomic)
        } catch {
            AppLog.shared.add("새 영상 목록을 저장하지 못했습니다: \(error.localizedDescription)")
        }
    }

    /// nil for each folder that could not be read. The thumbnails' queue sees to it that only a few are read at
    /// once, and none while a video plays.
    private func list(
        _ folders: [FolderEntry], _ settings: ServerSettings, _ thumbnails: ThumbnailStore
    ) async -> [[FolderEntry]?] {
        await withTaskGroup(of: [FolderEntry]?.self) { group in
            for folder in folders {
                let options = settings.smbOptions(serverID: folder.serverID)
                group.addTask { @MainActor in
                    await thumbnails.list(folder, options, AppConfig.newVideosOrder)
                }
            }
            var all: [[FolderEntry]?] = []
            for await entries in group { all.append(entries) }
            return all
        }
    }

    private static func videos(in entries: [FolderEntry]) -> [NewVideo] {
        entries.filter { !$0.isFolder }.map { NewVideo(source: $0.source, title: $0.name) }
    }
}
