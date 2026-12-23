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
        do {
            // Without it a connection that died would be waited for forever.
            smb2_set_timeout(context, AppConfig.shareTimeoutSeconds)
            // The same as VLC does: signing is offered (SMB2_NEGOTIATE_SIGNING_ENABLED), not demanded.
            smb2_set_security_mode(context, 1)
            // "domain;user", as in SMB addresses.
            let names = user.split(separator: ";", maxSplits: 1).map(String.init)
            smb2_set_domain(context, names.count == 2 ? names[0] : "")
            if !password.isEmpty { smb2_set_password(context, password) }
            let connected = smb2_connect_share(context, place.server, place.share, names.last ?? "Guest")
            guard connected == 0 else { throw Failure(step: "연결", code: connected) }
            guard let file = smb2_open(context, place.path, O_RDONLY) else { throw Failure(step: "열기", code: 0) }
            self.file = file
            var facts = smb2_stat_64()
            let asked = smb2_fstat(context, file, &facts)
            guard asked == 0, facts.smb2_size > 0 else { throw Failure(step: "크기", code: asked) }
            size = facts.smb2_size
        } catch {
            close()
            throw error
        }
    }

    /// Shorter only at the end of the file.
    func read(at offset: UInt64, count: Int) throws -> [UInt8] {
        try open()
        guard let context, let file, offset < size else { return [] }
        let count = Int(min(UInt64(count), size - offset))
        var done = 0
        var code: Int32 = 0
        let bytes = [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while done < count, let begin = buffer.baseAddress {
                // The server grants only so much at a time.
                code = smb2_pread(context, file, begin + done, UInt32(count - done), offset + UInt64(done))
                guard code > 0 else { break }
                done += Int(code)
            }
            filled = done
        }
        bytesRead += done
        guard code > 0 else {
            close()
            throw Failure(step: "읽기", code: code)
        }
        return bytes
    }

    /// Hangs up without a word: saying goodbye over a dead connection would only take time.
    func close() {
        // Frees the file too.
        if let context { smb2_destroy_context(context) }
        context = nil
        file = nil
    }
}
