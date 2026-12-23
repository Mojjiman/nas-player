import SwiftUI

final class ServerSettings: ObservableObject {
    private enum Key {
        static let nas = "nasSetup"
        static let unreadableNAS = "nasSetup.unreadable"
        static let stashAddress = "stashAddress"
        /// Written by 0.2.2 and older. Still kept, so that a failed migration loses nothing.
        static let oldAddress = "smbAddress"
        static let oldUser = "smbUser"
    }

    @Published private(set) var nas: NASSetup
    /// By server id.
    @Published private var passwords: [String: String] = [:]
    @Published var stashAddress: String
    @Published var stashAPIKey: String
    @Published var error: String?

    init() {
        let defaults = UserDefaults.standard
        stashAddress = defaults.string(forKey: Key.stashAddress) ?? ""
        stashAPIKey = ""
        nas = NASSetup()
        loadNAS()
        do {
            stashAPIKey = try KeychainStore.load(.stashAPIKey)
            for server in nas.servers where !server.isRemoved {
                passwords[server.id] = try KeychainStore.load(.smbPassword(serverID: server.id))
            }
        } catch {
            report("설정 읽기 실패: \(error.localizedDescription)")
        }
    }

    private func loadNAS() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Key.nas) {
            do {
                nas = try JSONDecoder().decode(NASSetup.self, from: data)
                return
            } catch {
                // The next save would overwrite it.
                defaults.set(data, forKey: Key.unreadableNAS)
                report("NAS 폴더 목록을 읽지 못했습니다: \(error.localizedDescription)")
            }
        }
        nas = NASSetup.migrated(
            address: defaults.string(forKey: Key.oldAddress) ?? "", user: defaults.string(forKey: Key.oldUser) ?? "")
        guard !nas.folders.isEmpty else { return }
        store(nas)
        AppLog.shared.add("NAS 주소를 새 목록으로 옮겼습니다.")
    }

    private func report(_ message: String) {
        error = message
        AppLog.shared.add(message)
    }

    @discardableResult
    private func store(_ next: NASSetup) -> Bool {
        do {
            UserDefaults.standard.set(try JSONEncoder().encode(next), forKey: Key.nas)
            nas = next
            return true
        } catch {
            report("NAS 폴더 목록을 저장하지 못했습니다: \(error.localizedDescription)")
            return false
        }
    }

    // MARK: NAS folders

    /// Adds a folder, or changes the one with this id. False when it could not be saved; `error` says why.
    func saveFolder(_ id: UUID?, name: String, address: SMBAddress, user: String, password: String) -> Bool {
        error = nil
        var next = nas
        let serverID = next.save(id, name: name, address: address, user: user)
        do {
            try KeychainStore.save(password, for: .smbPassword(serverID: serverID))
        } catch {
            report("설정 저장 실패: \(error.localizedDescription)")
            return false
        }
        guard store(next) else { return false }
        passwords[serverID] = password
        forgetUnusedPasswords()
        return true
    }

    /// Puts a folder that is already being browsed into the list.
    func pin(_ folder: FolderEntry) {
        guard let server = nas.server(folder.serverID) else { return }
        var next = nas
        var address = SMBAddress(server.host)
        address?.path = folder.url.path
        guard let address else { return }
        _ = next.save(nil, name: folder.name, address: address, user: server.user)
        store(next)
    }

    func removeFolder(_ id: UUID) {
        var next = nas
        next.remove(id)
        if store(next) { forgetUnusedPasswords() }
    }

    func moveFolders(from old: IndexSet, to new: Int) {
        var next = nas
        next.folders.move(fromOffsets: old, toOffset: new)
        store(next)
    }

    private func forgetUnusedPasswords() {
        for server in nas.servers where server.isRemoved && passwords[server.id] != nil {
            do {
                try KeychainStore.save("", for: .smbPassword(serverID: server.id))
                passwords[server.id] = nil
            } catch {
                report("저장한 비밀번호를 지우지 못했습니다: \(error.localizedDescription)")
            }
        }
    }

    func password(serverID: String) -> String { passwords[serverID] ?? "" }

    /// The folder as an entry, like one found while browsing.
    func entry(_ folder: NASFolder) -> FolderEntry? {
        url(path: folder.path, serverID: folder.serverID).map {
            FolderEntry(url: $0, name: folder.name, isFolder: true, serverID: folder.serverID)
        }
    }

    private func url(path: String, serverID: String) -> URL? {
        guard let server = nas.server(serverID), !server.isRemoved else { return nil }
        var address = SMBAddress(server.host)
        address?.path = path
        return address?.url
    }

    /// Passed as VLC options so the password never becomes part of a URL.
    func smbOptions(serverID: String) -> [String: Any] {
        Self.smbOptions(user: nas.server(serverID)?.user ?? "", password: password(serverID: serverID))
    }

    static func smbOptions(user: String, password: String) -> [String: Any] {
        var options: [String: Any] = [:]
        if !user.isEmpty { options["smb-user"] = user }
        if !password.isEmpty { options["smb-pwd"] = password }
        return options
    }

    // MARK: Stash

    func saveStash() {
        UserDefaults.standard.set(stashAddress, forKey: Key.stashAddress)
        do {
            try KeychainStore.save(stashAPIKey, for: .stashAPIKey)
            error = nil
        } catch {
            report("설정 저장 실패: \(error.localizedDescription)")
        }
    }

    var stashRoot: URL? {
        let text = SMBAddress.clean(stashAddress)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }

    var stashClient: StashClient? {
        stashRoot.map { StashClient(root: $0, apiKey: stashAPIKey) }
    }

    // MARK: Videos

    var hasNoSource: Bool { nas.folders.isEmpty && stashRoot == nil }

    /// Rebuilds a playable item from a stored tag or the history; nil when that server is not set up.
    func playItem(source: VideoSource, title: String, lengthMs: Int32, start: PlayStart = .resume) -> PlayItem? {
        let url: URL?
        var coverURL: URL?
        var options: [String: Any] = [:]
        switch source {
        case .smb(let path, _):
            url = self.url(path: path, serverID: source.serverID)
            options = smbOptions(serverID: source.serverID)
        case .stash(let id):
            url = stashClient?.streamURL(sceneID: id)
            coverURL = stashClient?.screenshotURL(sceneID: id)
        }
        return url.map {
            PlayItem(
                title: title, url: $0, options: options, source: source, coverURL: coverURL,
                start: start, knownLengthMs: lengthMs)
        }
    }

    /// What to tell the user about a video that has no `playItem`.
    func missingConnection(of source: VideoSource) -> String {
        guard case .smb = source else { return "Stash 연결이 없습니다" }
        guard let server = nas.server(source.serverID) else { return "NAS 연결이 없습니다" }
        return "NAS ‘\(server.host)’ 연결이 없습니다"
    }
}
