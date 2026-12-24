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
        guard !nas.servers.isEmpty else { return }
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

    // MARK: NAS

    /// Adds a server, or changes the one with this id. nil when it could not be saved; `error` says why.
    func saveServer(_ id: String?, host: String, user: String, password: String) -> String? {
        error = nil
        var next = nas
        let serverID = next.saveServer(id, host: host, user: user)
        do {
            try KeychainStore.save(password, for: .smbPassword(serverID: serverID))
        } catch {
            report("설정 저장 실패: \(error.localizedDescription)")
            return nil
        }
        guard store(next) else { return nil }
        passwords[serverID] = password
        return serverID
    }

    func removeServer(_ id: String) {
        var next = nas
        next.removeServer(id)
        if store(next) { forgetUnusedPasswords() }
    }

    func addFolders(_ paths: [String], serverID: String) -> Bool {
        error = nil
        var next = nas
        for path in paths { next.addFolder(name: "", path: path, serverID: serverID) }
        return store(next)
    }

    func changeFolder(_ id: UUID, name: String, path: String) -> Bool {
        error = nil
        var next = nas
        next.changeFolder(id, name: name, path: path)
        return store(next)
    }

    /// Puts a folder that is already being browsed into the list.
    func pin(_ folder: FolderEntry) {
        var next = nas
        next.addFolder(name: folder.name, path: folder.url.path, serverID: folder.serverID)
        store(next)
    }

    func removeFolder(_ id: UUID) {
        var next = nas
        next.removeFolder(id)
        store(next)
    }

    func moveFolders(from old: IndexSet, to new: Int) {
        var next = nas
        next.folders.move(fromOffsets: old, toOffset: new)
        store(next)
    }

    /// Adds what a backup has and this iPhone lacks. Returns the ids its servers have here, nil when it could
    /// not be saved; `error` says why.
    func merge(_ old: NASSetup, stashAddress address: String) -> [String: String]? {
        error = nil
        var next = nas
        let ids = next.merge(old)
        guard store(next) else { return nil }
        // The keychain can outlive the app: then the servers are ready at once.
        for server in nas.connected where passwords[server.id] == nil {
            do {
                passwords[server.id] = try KeychainStore.load(.smbPassword(serverID: server.id))
            } catch {
                report("저장한 비밀번호를 읽지 못했습니다: \(error.localizedDescription)")
            }
        }
        if savedStashAddress.isEmpty, !address.isEmpty {
            stashAddress = address
            saveStash()
        }
        return ids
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

    func url(path: String, serverID: String) -> URL? {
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

    var savedStashAddress: String { UserDefaults.standard.string(forKey: Key.stashAddress) ?? "" }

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
