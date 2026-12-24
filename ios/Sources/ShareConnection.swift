import Foundation

/// Where on the NAS, and as whom.
struct ShareAccess {
    let place: SMBPlace
    let user: String
    let password: String

    init(_ place: SMBPlace, options: [String: Any]) {
        self.place = place
        user = options["smb-user"] as? String ?? ""
        password = options["smb-pwd"] as? String ?? ""
    }
}

/// One connection to a shared folder, by the SMB client inside of VLC. Every call waits for the server, and
/// libsmb2 must not be used from two places at once: only for one serial queue.
final class ShareConnection {
    struct Failure: Error {
        let step: String
        let code: Int32
    }

    private let access: ShareAccess
    private let timeout: TimeInterval
    private var context: OpaquePointer?

    init(_ access: ShareAccess, timeout: TimeInterval = AppConfig.shareTimeout) {
        self.access = access
        self.timeout = timeout
    }

    deinit { close() }

    /// False again after anything has failed.
    var isOpen: Bool { context != nil }

    private func connect() throws {
        guard context == nil else { return }
        guard let context = smb2_init_context() else { throw Failure(step: "준비", code: 0) }
        self.context = context
        // The same as VLC does: signing is offered (SMB2_NEGOTIATE_SIGNING_ENABLED), not demanded.
        smb2_set_security_mode(context, 1)
        // "domain;user", as in SMB addresses.
        let names = access.user.split(separator: ";", maxSplits: 1).map(String.init)
        smb2_set_domain(context, names.count == 2 ? names[0] : "")
        if !access.password.isEmpty { smb2_set_password(context, access.password) }
        _ = try ask("연결", context) {
            smb2_connect_share_async(
                context, access.place.server, access.place.share, names.last ?? "Guest", Self.answered, $0)
        }
    }

    final class Answer {
        var isThere = false
        var status: Int32 = 0
        var data: UnsafeMutableRawPointer?
    }

    static let answered: smb2_command_cb = { _, status, data, answer in
        guard let answer else { return }
        let waiting = Unmanaged<Answer>.fromOpaque(answer).takeUnretainedValue()
        waiting.status = status
        waiting.data = data
        waiting.isThere = true
    }

    /// Sends a question and waits for its answer. When that fails, the connection is closed before this returns:
    /// afterwards nothing may write into `Answer` or the caller's memory any more.
    func ask(
        _ step: String, _ send: (_ context: OpaquePointer, _ answer: UnsafeMutableRawPointer) -> Int32
    ) throws -> Answer {
        try connect()
        guard let context else { throw Failure(step: step, code: -ENOTCONN) }
        return try ask(step, context) { send(context, $0) }
    }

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

    /// The names of the files in a folder that was just opened.
    func entries(of opened: Answer) throws -> [String] {
        guard let context, let folder = opened.data.map({ OpaquePointer($0) }) else {
            throw Failure(step: "목록", code: 0)
        }
        defer { smb2_closedir(context, folder) }
        var names: [String] = []
        while let entry = smb2_readdir(context, folder) {
            if entry.pointee.st.smb2_type == 0, let name = entry.pointee.name { names.append(String(cString: name)) }
        }
        return names
    }

    /// 0 or an error. Gives up when nothing at all has arrived for a while: a connection that died says nothing.
    private func wait(for answer: Answer, _ context: OpaquePointer) -> Int32 {
        func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
        var deadline = now() + timeout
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
            deadline = now() + timeout
        }
        return 0
    }

    /// Hangs up without a word: saying goodbye over a dead connection would only take time.
    func close() {
        // Frees open files too.
        if let context { smb2_destroy_context(context) }
        context = nil
    }
}
