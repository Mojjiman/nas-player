import Foundation

/// Reads parts of a file on the NAS with the SMB client inside of VLC. Every call waits for the server, and
/// libsmb2 must not be used from two places at once: only for one serial queue.
final class ShareFile {
    struct Failure: Error {
        let step: String
        let code: Int32
    }

    private let place: SMBPlace
    private let user: String
    private let password: String
    private var context: OpaquePointer?
    private var file: OpaquePointer?
    private(set) var size: UInt64 = 0
    private(set) var bytesRead = 0

    /// nil for anything that is not a file on an SMB share.
    init?(_ item: PlayItem) {
        guard let place = SMBPlace(item.url) else { return nil }
        self.place = place
        user = item.options["smb-user"] as? String ?? ""
        password = item.options["smb-pwd"] as? String ?? ""
    }

    deinit { close() }

    func open() throws {
        guard file == nil else { return }
        close()
        guard let context = smb2_init_context() else { throw Failure(step: "준비", code: 0) }
        self.context = context
        // The same as VLC does: signing is offered (SMB2_NEGOTIATE_SIGNING_ENABLED), not demanded.
        smb2_set_security_mode(context, 1)
        // "domain;user", as in SMB addresses.
        let names = user.split(separator: ";", maxSplits: 1).map(String.init)
        smb2_set_domain(context, names.count == 2 ? names[0] : "")
        if !password.isEmpty { smb2_set_password(context, password) }
        _ = try ask("연결", context) {
            smb2_connect_share_async(context, place.server, place.share, names.last ?? "Guest", Self.answered, $0)
        }
        let opened = try ask("열기", context) { smb2_open_async(context, place.path, O_RDONLY, Self.answered, $0) }
        guard let file = opened.data.map({ OpaquePointer($0) }) else {
            close()
            throw Failure(step: "열기", code: 0)
        }
        var facts = smb2_stat_64()
        try withUnsafeMutablePointer(to: &facts) { facts in
            _ = try ask("크기", context) { smb2_fstat_async(context, file, facts, Self.answered, $0) }
        }
        guard facts.smb2_size > 0 else {
            close()
            throw Failure(step: "크기", code: 0)
        }
        size = facts.smb2_size
        self.file = file
    }

    /// Shorter only at the end of the file.
    func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        try open()
        guard let context, let file, offset < size else { return [] }
        let count = Int(min(UInt64(count), size - offset))
        let bytes = try [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while filled < count, let begin = buffer.baseAddress {
                let done = filled
                // The server grants only so much at a time.
                let answer = try ask("읽기", context) {
                    smb2_pread_async(
                        context, file, begin + done, UInt32(count - done), offset + UInt64(done), Self.answered, $0)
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

    private final class Answer {
        var isThere = false
        var status: Int32 = 0
        var data: UnsafeMutableRawPointer?
    }

    private static let answered: smb2_command_cb = { _, status, data, answer in
        guard let answer else { return }
        let waiting = Unmanaged<Answer>.fromOpaque(answer).takeUnretainedValue()
        waiting.status = status
        waiting.data = data
        waiting.isThere = true
    }

    /// Sends a question and waits for its answer. When that fails, the connection is closed before this returns:
    /// afterwards nothing may write into `Answer` or the caller's memory any more.
    private func ask(
        _ step: String, _ context: OpaquePointer, _ send: (UnsafeMutableRawPointer) -> Int32
    ) throws -> Answer {
        let answer = Answer()
        return try withExtendedLifetime(answer) {
            var code = send(Unmanaged.passUnretained(answer).toOpaque())
            if code == 0 { code = wait(for: answer, context) }
            if code == 0 { code = min(0, answer.status) }
            guard code == 0 else {
                close()
                throw Failure(step: step, code: code)
            }
            return answer
        }
    }

    /// 0 or an error. Gives up when nothing at all has arrived for a while: a connection that died says nothing.
    private func wait(for answer: Answer, _ context: OpaquePointer) -> Int32 {
        func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
        var deadline = now() + AppConfig.shareTimeout
        while !answer.isThere {
            let left = Int32((deadline - now()) * 1000)
            guard left > 0 else { return -ETIMEDOUT }
            // Until it is connected there can be several, one for each address of the server.
            var count = 0
            var nextAddress: Int32 = -1
            guard let sockets = smb2_get_fds(context, &count, &nextAddress), count > 0 else { return -ENOTCONN }
            let events = Int16(truncatingIfNeeded: smb2_which_events(context))
            var polled = (0..<count).map { pollfd(fd: sockets[$0], events: events, revents: 0) }
            // Writing to a dead connection would end the app; VLC blocks that signal in its own threads.
            var on: Int32 = 1
            for entry in polled {
                setsockopt(entry.fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            }
            let ready = poll(&polled, nfds_t(count), nextAddress < 0 ? left : min(left, nextAddress))
            if ready < 0 {
                if errno == EINTR { continue }
                return -errno
            }
            if ready == 0 {
                // Tries the next address too.
                if nextAddress >= 0, smb2_service_fd(context, -1, 0) < 0 { return -EHOSTUNREACH }
                continue
            }
            for entry in polled where entry.revents != 0 {
                guard smb2_service_fd(context, entry.fd, Int32(entry.revents)) >= 0 else { return -EIO }
            }
            deadline = now() + AppConfig.shareTimeout
        }
        return 0
    }

    /// Hangs up without a word: saying goodbye over a dead connection would only take time.
    func close() {
        // Frees the file too.
        if let context { smb2_destroy_context(context) }
        context = nil
        file = nil
    }
}
