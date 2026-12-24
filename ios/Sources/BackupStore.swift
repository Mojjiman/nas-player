import Combine
import CryptoKit
import UIKit

/// Saves tags and settings by itself to the NAS and to a folder the user picked, and brings them back.
@MainActor
final class BackupStore: ObservableObject {
    enum Target: String, Codable, CaseIterable { case nas, folder }

    struct Done: Codable, Equatable {
        let date: Date
        let place: String
        let tagCount: Int
        /// Of the content, to see whether anything has changed since.
        let mark: String
    }

    /// A backup that can be brought back.
    struct Found: Identifiable {
        let name: BackupName
        let place: BackupPlace
        var id: String { place.key + "/" + name.file }
    }

    /// What is saved.
    struct Stores {
        let settings: ServerSettings
        let playback: PlaybackSettings
        let tags: TagStore
        let watched: HistoryStore
        let choices: FolderChoiceStore
    }

    private enum Key {
        static let install = "backupInstall"
        static let usesNAS = "backupUsesNAS"
        static let folder = "backupFolder"
        static let folderName = "backupFolderName"
        static let done = "backupDone"
        static let seen = "backupSeenPlaces"
    }

    @Published private(set) var done: [String: Done]
    @Published private(set) var problems: [Target: String] = [:]
    @Published private(set) var isRunning = false
    @Published private(set) var folderName: String?
    @Published var usesNAS: Bool {
        didSet {
            defaults.set(usesNAS, forKey: Key.usesNAS)
            problems[.nas] = nil
            if usesNAS { backUpSoon() }
        }
    }
    /// Backups of an earlier installation, found in a place that is new to this one.
    @Published var offer: Backup?
    private var offeredFrom: String?
    /// How bringing back went.
    @Published var note: String?

    /// The network belongs to the video while one plays.
    var isPaused = false { didSet { if oldValue, !isPaused { backUpSoon() } } }

    private var stores: Stores?
    private var running: Task<Void, Never>?
    private var changes: Set<AnyCancellable> = []
    private let asks = PassthroughSubject<Void, Never>()
    private let queue = DispatchQueue(label: "local.nasplayer.backup", qos: .utility)
    private let defaults = UserDefaults.standard
    /// Names the files of this installation.
    private var install: String
    /// Places already searched for backups of an earlier installation.
    private var seen: Set<String> { didSet { defaults.set(seen.sorted(), forKey: Key.seen) } }

    init() {
        install = defaults.string(forKey: Key.install) ?? ""
        seen = Set(defaults.stringArray(forKey: Key.seen) ?? [])
        usesNAS = defaults.object(forKey: Key.usesNAS) as? Bool ?? true
        done = [:]
        if let data = defaults.data(forKey: Key.done) {
            do {
                done = try JSONDecoder().decode([String: Done].self, from: data)
            } catch {
                AppLog.shared.add("지난 백업 정보를 읽지 못했습니다: \(error.localizedDescription)")
            }
        }
        if install.isEmpty { beginAnew() }
        folderName = defaults.string(forKey: Key.folderName)
    }

    /// From here on the files have a new name, and the ones from before are offered to the user.
    private func beginAnew() {
        install = String(UUID().uuidString.prefix(8)).lowercased()
        defaults.set(install, forKey: Key.install)
        seen = []
    }

    func start(_ stores: Stores) {
        guard self.stores == nil else { return }
        self.stores = stores
        // The tags are gone from this iPhone; without this the next backup would replace the last good one.
        if stores.tags.error != nil { beginAnew() }
        Publishers.MergeMany(
            stores.tags.$library.map { _ in }.eraseToAnyPublisher(),
            stores.watched.$history.map { _ in }.eraseToAnyPublisher(),
            stores.settings.$nas.map { _ in }.eraseToAnyPublisher(),
            stores.choices.$choices.map { _ in }.eraseToAnyPublisher(),
            // Saving a backup changes UserDefaults too.
            NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .map { [defaults] _ in AppConfig.backupSettingKeys.map { SavedSetting(defaults.object(forKey: $0)) } }
                .removeDuplicates().map { _ in }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification).map { _ in }
                .eraseToAnyPublisher(),
            asks.eraseToAnyPublisher()
        )
        .debounce(for: .seconds(AppConfig.backupDelay), scheduler: DispatchQueue.main)
        .sink { [weak self] in Task { @MainActor in await self?.backUp() } }
        .store(in: &changes)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in Task { @MainActor in self?.backUpWhileLeaving() } }
            .store(in: &changes)
    }

    private func backUpSoon() { asks.send() }

    /// iOS lets the app finish what it has begun.
    private func backUpWhileLeaving() {
        let application = UIApplication.shared
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            application.endBackgroundTask(id)
            id = .invalid
        }
        id = application.beginBackgroundTask(withName: "backup") { end() }
        Task {
            await backUp(isLeaving: true)
            end()
        }
    }

    // MARK: Places

    /// nil without one, or when it cannot be opened.
    private func pickedFolder() async -> PickedBackupPlace? {
        guard let bookmark = defaults.data(forKey: Key.folder) else { return nil }
        do {
            let place = try await working { try PickedBackupPlace(bookmark: bookmark) }
            // Another one was picked meanwhile.
            guard defaults.data(forKey: Key.folder) == bookmark else { return nil }
            if place.bookmark != bookmark { defaults.set(place.bookmark, forKey: Key.folder) }
            setFolderName(place.name)
            return place
        } catch {
            problems[.folder] = Self.explain(error)
            return nil
        }
    }

    private func setFolderName(_ name: String?) {
        guard folderName != name else { return }
        folderName = name
        defaults.set(name, forKey: Key.folderName)
    }

    /// One for each shared folder in use. New backups go to the first.
    private var nasPlaces: [NASBackupPlace] {
        guard let settings = stores?.settings else { return [] }
        var places: [NASBackupPlace] = []
        for folder in settings.nas.folders {
            guard let share = folder.path.split(separator: "/").first.map(String.init),
                  let place = NASBackupPlace(share: share, serverID: folder.serverID, settings: settings),
                  !places.contains(where: { $0.key == place.key }) else { continue }
            places.append(place)
        }
        return places
    }

    private static func joined(_ nas: [NASBackupPlace], _ folder: PickedBackupPlace?) -> [BackupPlace] {
        var places: [BackupPlace] = nas
        if let folder { places.append(folder) }
        return places
    }

    var nasPlaceName: String? { nasPlaces.first?.name }
    var hasFolder: Bool { defaults.data(forKey: Key.folder) != nil }

    func use(folder url: URL) {
        do {
            let place = try PickedBackupPlace(picked: url)
            defaults.set(place.bookmark, forKey: Key.folder)
            setFolderName(place.name)
            problems[.folder] = nil
            Task { await backUp(isAsked: true) }
        } catch {
            problems[.folder] = Self.explain(error)
        }
    }

    /// What is in it stays.
    func forgetFolder() {
        defaults.removeObject(forKey: Key.folder)
        setFolderName(nil)
        done[Target.folder.rawValue] = nil
        problems[.folder] = nil
    }

    // MARK: Saving

    /// `isAsked`: also when nothing has changed. `isLeaving`: also with a video open, which stops reading then.
    /// One after the other: what changes during a backup is saved by the next.
    func backUp(isAsked: Bool = false, isLeaving: Bool = false) async {
        let before = running
        let task = Task {
            await before?.value
            await run(isAsked: isAsked, isLeaving: isLeaving)
        }
        running = task
        await task.value
    }

    private func run(isAsked: Bool, isLeaving: Bool) async {
        guard let stores, isAsked || isLeaving || !isPaused else { return }
        isRunning = true
        defer { isRunning = false }
        let nas = nasPlaces, folder = await pickedFolder()
        // iOS gives little time for leaving.
        for place in Self.joined(usesNAS ? nas : [], folder) where !isLeaving && !seen.contains(place.key) {
            await look(in: place)
        }
        let content = withoutPhotos(stores)
        let backup: Backup, mark: String
        do {
            let made = try await working {
                var backup = content
                backup.folderPhotos = try FolderChoiceStore.photoFiles(content.folderChoices)
                return (backup, try Self.mark(of: backup))
            }
            backup = made.0
            mark = made.1
        } catch {
            AppLog.shared.add("백업을 만들지 못했습니다: \(error.localizedDescription)")
            return
        }
        guard !backup.isEmpty else { return }
        if usesNAS, let place = nas.first { await save(backup, mark, .nas, place, isAsked) }
        if let folder { await save(backup, mark, .folder, folder, isAsked) }
    }

    private func save(_ backup: Backup, _ mark: String, _ target: Target, _ place: BackupPlace, _ isAsked: Bool) async {
        let last = done[target.rawValue]
        guard isAsked || last?.mark != mark || last?.place != place.key else { return }
        let name = BackupName(backup.madeAt, install: install)
        do {
            let size = try await working {
                let data = try backup.encoded()
                try place.save(data, as: name)
                return data.count
            } finally: { place.close() }
            remember(Done(date: backup.madeAt, place: place.key, tagCount: backup.tags.tagCount, mark: mark), target)
            problems[target] = nil
            AppLog.shared.add("백업함: \(place.name)/\(name.file), 태그 \(backup.tags.tagCount)개, \(size / 1024)KB")
        } catch {
            // The file may be cut off now, so the next one counts as changed whatever is in it.
            if let last { remember(Done(date: last.date, place: last.place, tagCount: last.tagCount, mark: ""), target) }
            let reason = Self.explain(error)
            if problems[target] != reason { AppLog.shared.add("백업하지 못했습니다(\(place.name)): \(reason)") }
            problems[target] = reason
        }
    }

    private func remember(_ last: Done, _ target: Target) {
        done[target.rawValue] = last
        do {
            defaults.set(try JSONEncoder().encode(done), forKey: Key.done)
        } catch {
            AppLog.shared.add("백업한 때를 저장하지 못했습니다: \(error.localizedDescription)")
        }
    }

    /// The same for the same content, whenever it was made.
    private nonisolated static func mark(of backup: Backup) throws -> String {
        var content = backup
        content.madeAt = Date(timeIntervalSince1970: 0)
        return SHA256.hash(data: try content.encoded()).map { String(format: "%02x", $0) }.joined()
    }

    /// Reading the photos takes too long for the main thread.
    private func withoutPhotos(_ stores: Stores) -> Backup {
        var settings: [String: SavedSetting] = [:]
        for key in AppConfig.backupSettingKeys { settings[key] = SavedSetting(defaults.object(forKey: key)) }
        return Backup(
            madeAt: Date(), tags: stores.tags.library, history: stores.watched.history, nas: stores.settings.nas,
            stashAddress: stores.settings.savedStashAddress, folderChoices: stores.choices.choices,
            folderPhotos: [:], settings: settings)
    }

    // MARK: Bringing back

    /// Whether an earlier installation has left something here.
    private func look(in place: BackupPlace) async {
        do {
            let install = install
            let found = try await working { try place.newest(notFrom: install) } finally: { place.close() }
            if !found.skipped.isEmpty {
                AppLog.shared.add("읽을 수 없는 백업을 건너뜀(\(place.name)): \(found.skipped.joined(separator: ", "))")
            }
            guard let newest = found.backup else {
                seen.insert(place.key)
                return
            }
            // One question at a time; the other place gets its turn with the next backup.
            if offer == nil {
                offeredFrom = place.key
                offer = newest
            }
        } catch {
            AppLog.shared.add("전의 백업을 찾지 못했습니다(\(place.name)): \(Self.explain(error))")
        }
    }

    /// Either way it is not asked again; the settings still list every backup.
    func answer(_ backup: Backup, isWanted: Bool) {
        if let offeredFrom { seen.insert(offeredFrom) }
        offeredFrom = nil
        if isWanted { restore(backup) }
    }

    /// Every backup there is, newest first.
    func all() async -> [Found] {
        var found: [Found] = []
        var isUnreachable = false
        for place in Self.joined(nasPlaces, await pickedFolder()) {
            do {
                found += BackupName.newestFirst(try await working { try place.names() } finally: { place.close() })
                    .map { Found(name: $0, place: place) }
            } catch {
                isUnreachable = true
                AppLog.shared.add("백업 목록을 읽지 못했습니다(\(place.name)): \(Self.explain(error))")
            }
        }
        if isUnreachable, found.isEmpty { note = "백업이 있는 곳에 닿지 않습니다. 집 네트워크인지 확인해 주세요." }
        return found.sorted { $0.name.day > $1.name.day }
    }

    func open(_ found: Found) async -> Backup? {
        do {
            return try await working { try found.place.backup(found.name) } finally: { found.place.close() }
        } catch {
            note = "백업을 읽지 못했습니다: \(Self.explain(error))"
            return nil
        }
    }

    /// Adds what is missing. What is there now stays as it is.
    func restore(_ backup: Backup) {
        guard let stores else { return }
        guard let servers = stores.settings.merge(backup.nas, stashAddress: backup.stashAddress) else {
            note = "되살리지 못했습니다: \(stores.settings.error ?? "")"
            return
        }
        let count = stores.tags.change { $0.merge(backup.tags, servers: servers) }
        stores.watched.change { $0.merge(backup.history, servers: servers) }
        stores.choices.merge(backup.folderChoices, photos: backup.folderPhotos, servers: servers)
        for key in AppConfig.backupSettingKeys where defaults.object(forKey: key) == nil {
            if let value = backup.settings[key]?.value { defaults.set(value, forKey: key) }
        }
        stores.playback.objectWillChange.send()
        AppLog.shared.add("백업에서 되살림: 태그 \(count)개")
        var text = count > 0 ? "태그 \(count)개와 없던 설정을 되살렸습니다." : "빠진 태그가 없습니다. 없던 설정만 되살렸습니다."
        let silent = stores.settings.nas.connected.filter {
            !$0.user.isEmpty && stores.settings.password(serverID: $0.id).isEmpty
        }
        if !silent.isEmpty {
            text += " 비밀번호는 백업에 없으니 설정 → NAS → 접속 정보 바꾸기에서 넣어 주세요: "
                + silent.map(\.host).joined(separator: ", ")
        }
        note = text
    }

    // MARK: Waiting

    private func working<Value>(
        _ work: @escaping () throws -> Value, finally end: @escaping () -> Void = {}
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { done in
            queue.async {
                let result = Result { try work() }
                end()
                done.resume(with: result)
            }
        }
    }

    private static func explain(_ error: Error) -> String {
        guard let error = error as? ShareConnection.Failure else { return error.localizedDescription }
        switch -error.code {
        case ETIMEDOUT, EHOSTUNREACH, ENOTCONN, ECONNREFUSED, ENETUNREACH, EIO: return "NAS에 닿지 않습니다"
        case EACCES, EROFS: return "이 계정으로는 쓸 수 없는 폴더입니다 (\(error.step))"
        case ENOSPC: return "NAS에 자리가 없습니다"
        default: return "NAS \(error.step) 실패 (\(error.code))"
        }
    }
}
