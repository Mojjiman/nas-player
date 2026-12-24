import Foundation

/// A folder that keeps the backups. Its calls wait: not for the main thread.
protocol BackupPlace {
    /// Tells it apart from other places.
    var key: String { get }
    /// For the user.
    var name: String { get }
    /// The names of the files.
    func names() throws -> [String]
    func read(_ name: String) throws -> Data
    /// Replaces a file of that name.
    func write(_ data: Data, as name: String) throws
    func close()
}

/// A folder of the app at the top of a shared folder on the NAS.
final class NASBackupPlace: BackupPlace {
    let key: String
    let name: String
    private let folder: ShareFolder

    init?(share: String, serverID: String, settings: ServerSettings) {
        guard let url = settings.url(path: "/\(share)/\(AppConfig.backupFolderName)", serverID: serverID),
              let place = SMBPlace(url) else { return nil }
        key = "nas:\(serverID)/\(share)"
        name = "\(share)/\(AppConfig.backupFolderName)"
        folder = ShareFolder(
            path: place.path, access: ShareAccess(place, options: settings.smbOptions(serverID: serverID)))
    }

    func names() throws -> [String] { try folder.names() }
    func read(_ name: String) throws -> Data { try folder.read(name) }
    func write(_ data: Data, as name: String) throws { try folder.write(data, as: name) }
    func close() { folder.close() }
}

/// A folder the user picked in the system's file browser, for example in iCloud Drive. iOS remembers the
/// permission in a bookmark, and iCloud does the copying.
final class PickedBackupPlace: BackupPlace {
    struct Lost: LocalizedError {
        var errorDescription: String? { "폴더를 열 수 없습니다. 다시 골라 주세요" }
    }

    let key: String
    let name: String
    /// To be saved in place of the old one, when iOS asks for it.
    let bookmark: Data
    private let url: URL

    /// From the file browser.
    init(picked url: URL) throws {
        let isOpen = url.startAccessingSecurityScopedResource()
        defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
        bookmark = try url.bookmarkData()
        self.url = url
        name = url.lastPathComponent
        key = "folder:" + url.path
    }

    init(bookmark: Data) throws {
        var isOld = false
        let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isOld)
        let isOpen = url.startAccessingSecurityScopedResource()
        defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
        self.bookmark = try isOld ? url.bookmarkData() : bookmark
        self.url = url
        name = url.lastPathComponent
        key = "folder:" + url.path
    }

    func names() throws -> [String] {
        try access(url, writes: false) { try FileManager.default.contentsOfDirectory(atPath: $0.path) }
    }

    func read(_ name: String) throws -> Data {
        try access(url.appendingPathComponent(name), writes: false) { try Data(contentsOf: $0) }
    }

    func write(_ data: Data, as name: String) throws {
        try access(url.appendingPathComponent(name), writes: true) { try data.write(to: $0, options: .atomic) }
    }

    func close() {}

    /// Coordinated, so that iCloud fetches what is not on the iPhone and notices what is new.
    private func access<Value>(_ file: URL, writes: Bool, _ work: (URL) throws -> Value) throws -> Value {
        guard url.startAccessingSecurityScopedResource() else { throw Lost() }
        defer { url.stopAccessingSecurityScopedResource() }
        var failure: NSError?
        var result: Result<Value, Error>?
        let body: (URL) -> Void = { place in result = Result { try work(place) } }
        let coordinator = NSFileCoordinator()
        if writes {
            coordinator.coordinate(writingItemAt: file, options: .forReplacing, error: &failure, byAccessor: body)
        } else {
            coordinator.coordinate(readingItemAt: file, options: [], error: &failure, byAccessor: body)
        }
        if let failure { throw failure }
        guard let result else { throw Lost() }
        return try result.get()
    }
}
