import Foundation

struct NASServer: Codable, Identifiable, Equatable {
    /// The server from before there could be several. Tags and history made then name no server.
    static let firstID = "first"

    /// Stays the same when the address changes, so that tags keep pointing here.
    let id: String
    var host: String
    var user: String
    /// Kept, so that tags can say what is missing and adding it again revives them.
    var isRemoved = false

    /// Names a folder in saved pictures. The first server's folders go by their path alone, as before there could
    /// be several.
    static func folderKey(path: String, serverID: String) -> String { serverID == firstID ? path : serverID + path }

    func isAt(_ host: String) -> Bool { self.host.caseInsensitiveCompare(host) == .orderedSame }
}

struct NASFolder: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var serverID: String
    /// Begins with the shared folder: "/share/folder".
    var path: String
}

/// The user's NAS folders and the servers they are on, without passwords. Plain data, so it can be
/// tested without a phone.
struct NASSetup: Codable, Equatable {
    var version = 1
    var servers: [NASServer] = []
    /// In the user's order.
    var folders: [NASFolder] = []

    func server(_ id: String) -> NASServer? { servers.first { $0.id == id } }

    /// The ones in use, with or without folders.
    var connected: [NASServer] { servers.filter { !$0.isRemoved } }

    /// A server in use at this address.
    func server(host: String) -> NASServer? { connected.first { $0.isAt(host) } }

    func folders(on serverID: String) -> [NASFolder] { folders.filter { $0.serverID == serverID } }

    func contains(path: String, serverID: String) -> Bool {
        folders.contains { $0.serverID == serverID && $0.path == path }
    }

    /// Adds a server, or changes the one with this id. Returns its id.
    mutating func saveServer(_ id: String?, host: String, user: String) -> String {
        // An address known from before is the same server again, so that its tags come back.
        let known = id ?? server(host: host)?.id ?? servers.first { $0.isAt(host) }?.id
        guard let index = servers.firstIndex(where: { $0.id == known }) else {
            let id = servers.isEmpty ? NASServer.firstID : UUID().uuidString
            servers.append(NASServer(id: id, host: host, user: user))
            return id
        }
        servers[index].host = host
        servers[index].user = user
        servers[index].isRemoved = false
        return servers[index].id
    }

    /// Takes its folders along.
    mutating func removeServer(_ id: String) {
        folders.removeAll { $0.serverID == id }
        for s in servers.indices where servers[s].id == id { servers[s].isRemoved = true }
    }

    /// Does nothing for a folder that is already there.
    mutating func addFolder(name: String, path: String, serverID: String) {
        guard !contains(path: path, serverID: serverID) else { return }
        folders.append(NASFolder(name: Self.shownName(name, path), serverID: serverID, path: path))
    }

    mutating func changeFolder(_ id: UUID, name: String, path: String) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].name = Self.shownName(name, path)
        folders[index].path = path
    }

    mutating func removeFolder(_ id: UUID) { folders.removeAll { $0.id == id } }

    private static func shownName(_ name: String, _ path: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? path.split(separator: "/").last.map(String.init) ?? path : trimmed
    }

    /// From the single address of version 0.2.2 and older.
    static func migrated(address: String, user: String) -> NASSetup {
        var setup = NASSetup()
        guard let address = SMBAddress(address) else { return setup }
        let id = setup.saveServer(nil, host: address.host, user: user)
        if address.path != "/" { setup.addFolder(name: "", path: address.path, serverID: id) }
        return setup
    }
}

struct SMBAddress: Equatable {
    var host: String
    /// Begins with "/"; only that when no shared folder is given.
    var path: String

    /// Accepts "host/share/folder", "smb://host/share" and "\\host\share".
    init?(_ text: String) {
        var text = Self.clean(text).replacingOccurrences(of: "\\", with: "/")
        if text.lowercased().hasPrefix("smb://") { text = String(text.dropFirst(6)) }
        let parts = text.split(separator: "/").map(String.init)
        guard let host = parts.first else { return nil }
        self.host = host
        path = "/" + parts.dropFirst().joined(separator: "/")
    }

    var lastPart: String { path.split(separator: "/").last.map(String.init) ?? host }

    /// nil when the address cannot be written as a URL.
    var url: URL? {
        var components = URLComponents()
        components.scheme = "smb"
        components.host = host
        components.path = path
        return components.url
    }

    /// Pasted addresses can carry invisible direction marks (U+202A...U+202C), which make
    /// the server look for a folder that does not exist.
    static func clean(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
