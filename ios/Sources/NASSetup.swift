import Foundation

struct NASServer: Codable, Identifiable, Equatable {
    /// The server from before there could be several. Tags and history made then name no server.
    static let firstID = "first"

    /// Stays the same when the address changes, so that tags keep pointing here.
    let id: String
    var host: String
    var user: String
    /// Without folders. Kept, so that tags can say what is missing and adding it again revives them.
    var isRemoved = false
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

    /// A server in use at this address.
    func server(host: String) -> NASServer? {
        servers.first { !$0.isRemoved && $0.host.caseInsensitiveCompare(host) == .orderedSame }
    }

    func contains(path: String, serverID: String) -> Bool {
        folders.contains { $0.serverID == serverID && $0.path == path }
    }

    /// Adds a folder, or changes the one with this id. Returns the server it is on.
    mutating func save(_ folderID: UUID?, name: String, address: SMBAddress, user: String) -> String {
        let index = folderID.flatMap { id in folders.firstIndex { $0.id == id } }
        let serverID = self.serverID(for: address.host, now: index.map { folders[$0].serverID })
        for s in servers.indices where servers[s].id == serverID {
            servers[s].host = address.host
            servers[s].user = user
            servers[s].isRemoved = false
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = trimmed.isEmpty ? address.lastPart : trimmed
        if let index {
            folders[index].name = shown
            folders[index].serverID = serverID
            folders[index].path = address.path
        } else if !contains(path: address.path, serverID: serverID) {
            folders.append(NASFolder(name: shown, serverID: serverID, path: address.path))
        }
        markUnused()
        return serverID
    }

    mutating func remove(_ folderID: UUID) {
        folders.removeAll { $0.id == folderID }
        markUnused()
    }

    private mutating func serverID(for host: String, now current: String?) -> String {
        if let known = servers.first(where: { $0.host.caseInsensitiveCompare(host) == .orderedSame }) { return known.id }
        // A changed address is still the same server.
        if let current { return current }
        let id = servers.isEmpty ? NASServer.firstID : UUID().uuidString
        servers.append(NASServer(id: id, host: host, user: ""))
        return id
    }

    private mutating func markUnused() {
        for s in servers.indices where !folders.contains(where: { $0.serverID == servers[s].id }) {
            servers[s].isRemoved = true
        }
    }

    /// From the single address of version 0.2.2 and older.
    static func migrated(address: String, user: String) -> NASSetup {
        var setup = NASSetup()
        if let address = SMBAddress(address) { _ = setup.save(nil, name: "", address: address, user: user) }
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
