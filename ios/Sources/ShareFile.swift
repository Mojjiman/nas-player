import Foundation

/// Reads parts of a file on the NAS. Only for one serial queue, see `ShareConnection`.
final class ShareFile {
    typealias Failure = ShareConnection.Failure

    private let path: String
    private let connection: ShareConnection
    private var file: OpaquePointer?
    private(set) var size: UInt64 = 0
    private(set) var bytesRead = 0

    /// nil for anything that is not a file on an SMB share.
    convenience init?(_ item: PlayItem) {
        guard let place = SMBPlace(item.url) else { return nil }
        self.init(path: place.path, on: ShareConnection(ShareAccess(place, options: item.options)))
    }

    init(path: String, on connection: ShareConnection) {
        self.path = path
        self.connection = connection
    }

    func open() throws {
        guard file == nil || !connection.isOpen else { return }
        file = nil
        let opened = try connection.ask("열기") { smb2_open_async($0, path, O_RDONLY, ShareConnection.answered, $1) }
        guard let file = opened.data.map({ OpaquePointer($0) }) else {
            close()
            throw Failure(step: "열기", code: 0)
        }
        // libsmb2 fills in its own idea of this struct, and from 7.0.0 on that is longer than the copy in the
        // bridging header.
        let room = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 8)
        defer { room.deallocate() }
        room.initializeMemory(as: UInt8.self, repeating: 0, count: 256)
        let facts = room.assumingMemoryBound(to: smb2_stat_64.self)
        _ = try connection.ask("크기") { smb2_fstat_async($0, file, facts, ShareConnection.answered, $1) }
        let size = facts.pointee.smb2_size
        guard size > 0 else {
            close()
            throw Failure(step: "크기", code: 0)
        }
        self.size = size
        self.file = file
    }

    /// Shorter only at the end of the file.
    func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        try open()
        guard let file, offset < size else { return [] }
        let count = Int(min(UInt64(count), size - offset))
        let bytes = try [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while filled < count, let begin = buffer.baseAddress {
                let done = filled
                // The server grants only so much at a time.
                let answer = try connection.ask("읽기") {
                    smb2_pread_async(
                        $0, file, begin + done, UInt32(count - done), offset + UInt64(done),
                        ShareConnection.answered, $1)
                }
                guard answer.status > 0 else {
                    close()
                    throw Failure(step: "읽기", code: 0)
                }
                filled += Int(answer.status)
            }
        }
        bytesRead += count
        return bytes
    }

    func close() {
        connection.close()
        file = nil
    }
}

/// A folder on the NAS that belongs to the app. Only for one serial queue, see `ShareConnection`.
final class ShareFolder {
    private let path: String
    private let access: ShareAccess
    /// More patient than for playing: the disks of the NAS may have to start up first.
    private lazy var connection = ShareConnection(access, timeout: AppConfig.backupTimeout)

    /// `path` begins behind the shared folder.
    init(path: String, access: ShareAccess) {
        self.path = path
        self.access = access
    }

    /// The names of the files. Empty as long as there is no such folder.
    func names() throws -> [String] {
        let opened: ShareConnection.Answer
        do {
            opened = try connection.ask("목록") { smb2_opendir_async($0, path, ShareConnection.answered, $1) }
        } catch let error as ShareConnection.Failure where error.step == "목록" && error.code == -ENOENT {
            return []
        }
        return try connection.entries(of: opened)
    }

    func read(_ name: String) throws -> Data {
        let file = ShareFile(path: path + "/" + name, on: connection)
        do {
            try file.open()
        } catch let error as ShareConnection.Failure where error.step == "크기" && error.code == 0 {
            // Empty: writing it was interrupted.
            return Data()
        }
        return Data(try file.read(at: 0, count: Int(file.size)))
    }

    /// Empties the file or makes a new one.
    private func create(_ place: String) throws -> ShareConnection.Answer {
        try connection.ask("만들기") {
            smb2_open_async($0, place, O_WRONLY | O_CREAT | O_TRUNC, ShareConnection.answered, $1)
        }
    }

    /// Replaces the file, and reads it again to be sure of it. Not in one step: libsmb2 cannot put a finished
    /// file in the place of another.
    func write(_ data: Data, as name: String) throws {
        let place = path + "/" + name
        let opened: ShareConnection.Answer
        do {
            opened = try create(place)
        } catch let error as ShareConnection.Failure where error.step == "만들기" && error.code == -ENOENT {
            // The first backup finds no folder.
            _ = try connection.ask("폴더") { smb2_mkdir_async($0, path, ShareConnection.answered, $1) }
            opened = try create(place)
        }
        guard let file = opened.data.map({ OpaquePointer($0) }) else {
            throw ShareConnection.Failure(step: "만들기", code: 0)
        }
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let begin = bytes.bindMemory(to: UInt8.self).baseAddress else { return }
            var done = 0
            while done < bytes.count {
                let answer = try connection.ask("쓰기") {
                    smb2_pwrite_async(
                        $0, file, begin + done, UInt32(bytes.count - done), UInt64(done), ShareConnection.answered, $1)
                }
                guard answer.status > 0 else {
                    connection.close()
                    throw ShareConnection.Failure(step: "쓰기", code: 0)
                }
                done += Int(answer.status)
            }
        }
        _ = try connection.ask("닫기") { smb2_close_async($0, file, ShareConnection.answered, $1) }
        guard try read(name) == data else { throw ShareConnection.Failure(step: "확인", code: 0) }
    }

    func close() { connection.close() }
}
