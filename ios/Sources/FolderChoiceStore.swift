import UIKit

/// Keeps the folder pictures the user chose. Unlike thumbnails they cannot be made again, so they
/// live beside the tags and not in the cache.
final class FolderChoiceStore: ObservableObject {
    @Published private(set) var choices = FolderChoices()
    private let fileURL = URL.applicationSupportDirectory.appendingPathComponent(AppConfig.folderChoicesFileName)
    private static let photoFolder = URL.applicationSupportDirectory.appendingPathComponent(AppConfig.folderPhotosFolderName)

    init() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            choices = try JSONDecoder().decode(FolderChoices.self, from: Data(contentsOf: fileURL))
        } catch {
            AppLog.shared.add("폴더 그림 목록을 읽지 못했습니다: \(error.localizedDescription)")
            do {
                try fileURL.keepUnreadableCopy()
            } catch {
                AppLog.shared.add("읽지 못한 폴더 그림 목록을 따로 보관하지 못했습니다: \(error.localizedDescription)")
            }
        }
    }

    func choice(for folder: String) -> FolderChoice? { choices.byFolder[folder] }

    /// nil goes back to the automatic picture.
    func choose(_ choice: FolderChoice?, for folder: String) {
        let old = choices.byFolder[folder]
        guard old != choice else { return }
        var next = choices
        next.byFolder[folder] = choice
        guard save(next) else { return }
        guard case .photo(let file) = old else { return }
        do {
            try FileManager.default.removeItem(at: Self.photoFolder.appendingPathComponent(file))
        } catch {
            AppLog.shared.add("전에 고른 사진을 지우지 못했습니다: \(error.localizedDescription)")
        }
    }

    private func save(_ next: FolderChoices) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: fileURL, options: .atomic)
            choices = next
            return true
        } catch {
            AppLog.shared.add("폴더 그림을 저장하지 못했습니다: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: Backup

    /// The user's own photos, by their file names. One that is gone is left out. Not for the main thread.
    static func photoFiles(_ choices: FolderChoices) throws -> [String: Data] {
        var photos: [String: Data] = [:]
        for file in choices.photos {
            let place = photoFolder.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: place.path) { photos[file] = try Data(contentsOf: place) }
        }
        return photos
    }

    /// Adds the pictures of a backup to folders that have none of their own.
    func merge(_ old: FolderChoices, photos: [String: Data], servers: [String: String]) {
        var next = choices
        next.merge(old, servers: servers)
        guard next != choices else { return }
        do {
            try FileManager.default.createDirectory(at: Self.photoFolder, withIntermediateDirectories: true)
            for file in next.photos where !choices.photos.contains(file) {
                try photos[file]?.write(to: Self.photoFolder.appendingPathComponent(file), options: .atomic)
            }
        } catch {
            AppLog.shared.add("백업의 폴더 사진을 저장하지 못했습니다: \(error.localizedDescription)")
        }
        _ = save(next)
    }

    /// Returns whether the picture could be used.
    @MainActor
    func choosePhoto(_ data: Data, for folder: String) async -> Bool {
        guard let full = UIImage(data: data), let photo = await full.shrunk(toWidth: AppConfig.folderPhotoWidth),
              let jpeg = photo.jpegData(compressionQuality: AppConfig.thumbnailQuality) else {
            AppLog.shared.add("고른 사진을 풀지 못했습니다.")
            return false
        }
        let file = UUID().uuidString + ".jpg"
        do {
            try FileManager.default.createDirectory(at: Self.photoFolder, withIntermediateDirectories: true)
            try jpeg.write(to: Self.photoFolder.appendingPathComponent(file), options: .atomic)
        } catch {
            AppLog.shared.add("고른 사진을 저장하지 못했습니다: \(error.localizedDescription)")
            return false
        }
        choose(.photo(file: file), for: folder)
        return choice(for: folder) == .photo(file: file)
    }

    func photo(_ file: String) async -> UIImage? {
        let path = Self.photoFolder.appendingPathComponent(file).path
        return await Task.detached { UIImage(contentsOfFile: path)?.preparingForDisplay() }.value
    }
}

extension URL {
    func removeTemporary() {
        do {
            try FileManager.default.removeItem(at: self)
        } catch {
            AppLog.shared.add("임시 그림을 지우지 못했습니다: \(error.localizedDescription)")
        }
    }

    /// The next save would overwrite a file that could not be read, and with it everything in it.
    func keepUnreadableCopy() throws {
        let copy = appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970))")
        try FileManager.default.copyItem(at: self, to: copy)
    }
}

extension UIImage {
    func shrunk(toWidth width: CGFloat) async -> UIImage? {
        guard size.width > 0 else { return nil }
        return await byPreparingThumbnail(ofSize: CGSize(width: width, height: width * size.height / size.width))
    }
}
