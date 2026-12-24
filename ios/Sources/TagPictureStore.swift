import UIKit

/// The picture of each tag. Kept beside the tags, not in the cache: a tag's moment may be gone from the NAS.
@MainActor
final class TagPictureStore: ObservableObject {
    /// Grows when the player has saved a picture; cards on the screen then look again.
    @Published private(set) var round = 0
    private let folder = URL.applicationSupportDirectory.appendingPathComponent(AppConfig.tagPicturesFolderName)
    private let memory = NSCache<NSString, UIImage>()
    /// Not tried again until the app restarts.
    private var failed: Set<UUID> = []

    init() { memory.countLimit = AppConfig.tagPicturesInMemory }

    private func fileURL(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".jpg") }

    func picture(for id: UUID) async -> UIImage? {
        if let picture = memory.object(forKey: id.uuidString as NSString) { return picture }
        let path = fileURL(id).path
        let picture = await Task.detached { UIImage(contentsOfFile: path)?.preparingForDisplay() }.value
        if let picture { memory.setObject(picture, forKey: id.uuidString as NSString) }
        return picture
    }

    /// Keeps what the player shows right now.
    func takeSnapshot(for id: UUID, from model: PlayerModel) async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        // Without one the lists take a frame from the file later.
        guard await model.saveSnapshot(to: file) else { return AppLog.shared.add("태그 그림: 지금은 화면을 저장할 수 없음") }
        let path = file.path
        let full = await Task.detached { UIImage(contentsOfFile: path) }.value
        if let picture = await full?.shrunk(toWidth: AppConfig.tagPictureWidth) {
            store(picture, id)
            round += 1
        } else {
            AppLog.shared.add("태그 그림을 풀지 못했습니다.")
        }
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            AppLog.shared.add("임시 그림을 지우지 못했습니다: \(error.localizedDescription)")
        }
    }

    /// For tags without a picture: takes the frame from the video, in turn with the thumbnails.
    func grab(_ tag: TimeTag, of item: PlayItem, with thumbnails: ThumbnailStore, order: Int) async -> UIImage? {
        guard !failed.contains(tag.id), thumbnails.knownLengthMs(of: item) > 0 else { return nil }
        guard let found = await thumbnails.frame(of: item, atMs: tag.ms, order: order) else {
            if !Task.isCancelled { failed.insert(tag.id) }
            return nil
        }
        store(found, tag.id)
        return found
    }

    /// Deleted tags leave their pictures behind for as long as the deletion can be undone.
    func removeOrphans(keeping library: TagLibrary) {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let used = Set(library.videos.flatMap(\.tags).map(\.id.uuidString))
        do {
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where !used.contains(file.deletingPathExtension().lastPathComponent) {
                try FileManager.default.removeItem(at: file)
            }
        } catch {
            AppLog.shared.add("지운 태그의 그림을 정리하지 못했습니다: \(error.localizedDescription)")
        }
    }

    private func store(_ picture: UIImage, _ id: UUID) {
        memory.setObject(picture, forKey: id.uuidString as NSString)
        guard let data = picture.jpegData(compressionQuality: AppConfig.thumbnailQuality) else {
            return AppLog.shared.add("태그 그림을 JPEG로 바꾸지 못했습니다.")
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: fileURL(id), options: .atomic)
        } catch {
            AppLog.shared.add("태그 그림을 저장하지 못했습니다: \(error.localizedDescription)")
        }
    }
}
