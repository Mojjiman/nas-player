import Foundation

/// One setting as it is in UserDefaults.
enum SavedSetting: Codable, Equatable {
    case flag(Bool)
    case number(Double)
    case text(String)

    init?(_ value: Any?) {
        switch value {
        // UserDefaults gives numbers and flags as the same class.
        case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): self = .flag(value.boolValue)
        case let value as NSNumber: self = .number(value.doubleValue)
        case let value as String: self = .text(value)
        default: return nil
        }
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let flag = try? value.decode(Bool.self) {
            self = .flag(flag)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else {
            self = .text(try value.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }

    private var raw: AnyEncodable {
        switch self {
        case .flag(let value): AnyEncodable(value)
        case .number(let value): AnyEncodable(value)
        case .text(let value): AnyEncodable(value)
        }
    }

    /// For UserDefaults.
    var value: Any {
        switch self {
        case .flag(let value): value
        case .number(let value): value
        case .text(let value): value
        }
    }

    private struct AnyEncodable: Encodable {
        let value: Encodable
        init(_ value: Encodable) { self.value = value }
        func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    }
}

/// What the user would miss after losing the iPhone or the app. Passwords and keys are not in it: the file lies
/// where others may read it. Plain data, so it can be tested without a phone.
struct Backup: Codable, Equatable {
    static let currentFormat = 1

    struct TooNew: LocalizedError {
        var errorDescription: String? { "더 새로운 Cue가 만든 백업입니다" }
    }

    var format = Backup.currentFormat
    var madeAt: Date
    var tags: TagLibrary
    var history: WatchHistory
    var nas: NASSetup
    var stashAddress: String
    var folderChoices: FolderChoices
    /// The photos in `folderChoices`, by their file names.
    var folderPhotos: [String: Data]
    var settings: [String: SavedSetting]

    /// Nothing in it that could be missed.
    var isEmpty: Bool { tags.videos.isEmpty && history.videos.isEmpty && nas.folders.isEmpty && stashAddress.isEmpty }

    /// The same content gives the same bytes.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    init(
        madeAt: Date, tags: TagLibrary, history: WatchHistory, nas: NASSetup, stashAddress: String,
        folderChoices: FolderChoices, folderPhotos: [String: Data], settings: [String: SavedSetting]
    ) {
        self.madeAt = madeAt
        self.tags = tags
        self.history = history
        self.nas = nas
        self.stashAddress = Self.withoutSecrets(stashAddress)
        self.folderChoices = folderChoices
        self.folderPhotos = folderPhotos
        self.settings = settings
    }

    /// An address may carry a password or a key.
    static func withoutSecrets(_ address: String) -> String {
        guard var parts = URLComponents(string: address), parts.host != nil else { return address }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        return parts.string ?? ""
    }

    init(_ data: Data) throws {
        struct Head: Decodable { let format: Int }
        let decoder = JSONDecoder()
        guard try decoder.decode(Head.self, from: data).format <= Self.currentFormat else { throw TooNew() }
        self = try decoder.decode(Backup.self, from: data)
    }
}

/// One file for each day and installation. A day's file never replaces that of another day, so that a mistake can
/// be undone, and a newly installed app never writes over what the one before it has saved.
struct BackupName: Equatable {
    /// "2026-12-24"
    let day: String
    let install: String

    init(day: String, install: String) {
        self.day = day
        self.install = install
    }

    init(_ date: Date, install: String, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        self.install = install
    }

    /// nil for any other file.
    init?(file: String) {
        // iCloud names a file ".name.icloud" as long as it is not on the device.
        var name = file.precomposedStringWithCanonicalMapping
        if name.hasPrefix("."), name.hasSuffix(".icloud") { name = String(name.dropFirst().dropLast(7)) }
        guard let parts = name.wholeMatch(of: #/cue-(\d{4}-\d{2}-\d{2})-([0-9a-z]+)\.json/#) else { return nil }
        day = String(parts.1)
        install = String(parts.2)
    }

    var file: String { "cue-\(day)-\(install).json" }
    /// See `BackupPlace.save`. One for each installation, and not in any list of backups.
    var spare: String { "cue-spare-\(install).json" }

    static func newestFirst(_ files: [String]) -> [BackupName] {
        files.compactMap { BackupName(file: $0) }.sorted { ($0.day, $0.install) > ($1.day, $1.install) }
    }
}

/// A folder that keeps the backups. Its calls wait: not for the main thread.
protocol BackupPlace {
    /// Tells it apart from other places.
    var key: String { get }
    /// For the user.
    var name: String { get }
    /// Whether a file is replaced in one step, or is empty first and then filled.
    var replacesAtOnce: Bool { get }
    /// The names of the files.
    func names() throws -> [String]
    func read(_ name: String) throws -> Data
    /// Replaces a file of that name.
    func write(_ data: Data, as name: String) throws
    func close()
}

extension BackupPlace {
    /// Whenever this is interrupted, one of the two files is whole. The spare has to come first: as long as it is
    /// not complete, the file of the day must stay as it is.
    func save(_ data: Data, as name: BackupName) throws {
        if !replacesAtOnce { try write(data, as: name.spare) }
        try write(data, as: name.file)
    }

    /// The backup of that name, or the spare when writing it was interrupted.
    func backup(_ name: BackupName) throws -> Backup {
        do {
            return try Backup(try read(name.file))
        } catch let cutOff as DecodingError {
            guard let spare = try? Backup(try read(name.spare)) else { throw cutOff }
            return spare
        }
    }

    /// The newest backup of other installations. One that cannot be understood is skipped; fails only when the
    /// place itself does.
    func newest(notFrom install: String) throws -> (backup: Backup?, skipped: [String]) {
        var newest: Backup?
        var day: String?
        var skipped: [String] = []
        for name in BackupName.newestFirst(try names()) where name.install != install {
            // Several can be from the same day; only their content tells the time.
            if let day, name.day != day { break }
            do {
                let found = try backup(name)
                guard !found.isEmpty else { continue }
                day = name.day
                if found.madeAt > newest?.madeAt ?? .distantPast { newest = found }
            } catch is DecodingError {
                skipped.append(name.file)
            } catch is Backup.TooNew {
                skipped.append(name.file)
            }
        }
        return (newest, skipped)
    }
}

// Bringing a backup back only adds what is missing. Nothing that is there now gets lost.

extension NASSetup {
    /// Returns under which id each server of the backup is known here.
    mutating func merge(_ old: NASSetup) -> [String: String] {
        var ids: [String: String] = [:]
        for server in old.servers {
            if let index = servers.firstIndex(where: { $0.isAt(server.host) }) {
                ids[server.id] = servers[index].id
                if servers[index].isRemoved, !server.isRemoved {
                    servers[index].isRemoved = false
                    servers[index].user = server.user
                }
            } else {
                // A new installation calls its first server the same, whichever that is.
                let id = self.server(server.id) == nil ? server.id : UUID().uuidString
                ids[server.id] = id
                servers.append(NASServer(id: id, host: server.host, user: server.user, isRemoved: server.isRemoved))
            }
        }
        for folder in old.folders {
            guard let id = ids[folder.serverID] else { continue }
            addFolder(name: folder.name, path: folder.path, serverID: id)
        }
        return ids
    }
}

extension VideoSource {
    func moved(_ servers: [String: String]) -> VideoSource {
        guard case .smb(let path, _) = self else { return self }
        return .nas(path: path, serverID: servers[serverID] ?? serverID)
    }
}

extension TagLibrary {
    /// Returns how many tags came back.
    @discardableResult
    mutating func merge(_ old: TagLibrary, servers: [String: String] = [:]) -> Int {
        var known = Set(videos.flatMap(\.tags).map(\.id))
        let before = known.count
        for video in old.videos {
            let source = video.source.moved(servers)
            let index = videos.firstIndex { $0.source == source }
            let there = index.map { videos[$0].tags } ?? []
            let missing = video.tags.filter { tag in
                !known.contains(tag.id) && !there.contains { abs($0.ms - tag.ms) < Self.sameMomentMs }
            }
            guard !missing.isEmpty else { continue }
            known.formUnion(missing.map(\.id))
            if let index {
                videos[index].tags = (there + missing).sorted { $0.ms < $1.ms }
                if videos[index].lengthMs <= 0 { videos[index].lengthMs = video.lengthMs }
                videos[index].updatedAt = max(videos[index].updatedAt, video.updatedAt)
            } else {
                var back = video
                back.source = source
                back.tags = missing
                videos.append(back)
            }
        }
        return known.count - before
    }
}

extension WatchHistory {
    /// Of a video that is in both, what was watched last counts.
    mutating func merge(_ old: WatchHistory, servers: [String: String] = [:]) {
        for var video in old.videos {
            video.source = video.source.moved(servers)
            if let index = videos.firstIndex(where: { $0.source == video.source }) {
                if video.openedAt > videos[index].openedAt { videos[index] = video }
            } else {
                videos.append(video)
            }
        }
        videos.sort { $0.openedAt > $1.openedAt }
        videos = Array(videos.prefix(AppConfig.maxHistory))
    }
}

extension FolderChoices {
    mutating func merge(_ old: FolderChoices, servers: [String: String] = [:]) {
        for (key, choice) in old.byFolder {
            // See `FolderEntry.folderKey`.
            let slash = key.firstIndex(of: "/") ?? key.startIndex
            let id = slash == key.startIndex ? NASServer.firstID : String(key[..<slash])
            let now = NASServer.folderKey(path: String(key[slash...]), serverID: servers[id] ?? id)
            if byFolder[now] == nil { byFolder[now] = choice }
        }
    }

    /// The files of the user's own photos.
    var photos: [String] {
        byFolder.values.compactMap { if case .photo(let file) = $0 { file } else { nil } }.sorted()
    }
}
