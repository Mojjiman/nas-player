import CryptoKit
import MobileVLCKit
import UIKit

/// Pictures and lengths of videos for the lists, kept on disk by where the video comes from.
/// Most recordings have a picture beside them, which is copied; from the others a frame is taken.
/// The NAS is asked only while nothing plays.
@MainActor
final class ThumbnailStore: ObservableObject {
    @Published private var lengths: [String: Int32] = [:]
    /// Grows when pictures should be looked for again; rows on the screen then ask once more.
    @Published private(set) var round = 0
    var isPaused = false { didSet { giveTurn() } }
    /// Measuring opens a whole video for a number; that can wait while another one plays.
    var leavesLengths = false { didSet { giveTurn() } }

    private let folder = URL.cachesDirectory.appendingPathComponent(AppConfig.thumbnailFolderName)
    private var folderPicksURL: URL { folder.appendingPathComponent(AppConfig.folderPicksFileName) }
    private var lengthsURL: URL { folder.appendingPathComponent(AppConfig.thumbnailLengthsFileName) }
    private let memory = NSCache<NSString, UIImage>()
    /// Not tried again until the app restarts.
    private var failed: Set<String> = []
    private var unmeasurable: Set<String> = []
    /// Have a picture, but a better one may lie beside the video by now.
    private var stale: Set<String> = []
    /// Automatic pictures of folders, by path. Only a cache: the user's own choices are in `FolderChoiceStore`.
    private var folderPicks: [String: FolderPick] = [:]
    private var staleFolders: Set<String> = []
    /// Folders that were just open: no need to list them again.
    private var listed: [String: [FolderEntry]] = [:]
    private var waiting: [Waiter] = []
    /// Rows still without their picture, whether or not they are in the queue at this moment.
    private var missingPictures = 0
    private var quickTasks = 0
    private var isOpeningVideo = false
    /// VLC's thumbnailer does not keep itself alive while it works.
    private var grabber: FrameGrabber?
    private var copiers: [URL: FileCopier] = [:]
    private var probe: LengthProbe?

    /// Quick work is copying a picture or listing a folder.
    private enum Work { case quick, frame, length }

    private struct Waiter {
        let id: UUID
        let work: Work
        let order: Int
        let turn: CheckedContinuation<Bool, Never>
    }

    init() {
        memory.countLimit = AppConfig.thumbnailsInMemory
        if let saved: [String: Int32] = read(lengthsURL) { lengths = saved }
        if let saved: [String: FolderPick] = read(folderPicksURL) { folderPicks = saved }
        removeOutdated()
    }

    private func removeOutdated() {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        do {
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where file.pathExtension == "jpg" && !file.lastPathComponent.hasSuffix(AppConfig.thumbnailFileEnding) {
                try FileManager.default.removeItem(at: file)
            }
        } catch {
            AppLog.shared.add("예전 썸네일을 지우지 못했습니다: \(error.localizedDescription)")
        }
    }

    private func read<Value: Decodable>(_ url: URL) -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
        } catch {
            AppLog.shared.add("\(url.lastPathComponent)을 읽지 못했습니다: \(error.localizedDescription)")
            return nil
        }
    }

    func lengthMs(for source: VideoSource) -> Int32 { lengths[Self.key(source)] ?? 0 }

    func knownLengthMs(of item: PlayItem) -> Int32 {
        item.knownLengthMs > 0 ? item.knownLengthMs : lengthMs(for: item.source)
    }

    /// nil when there is no picture, or when the row that asked has gone.
    func picture(for item: PlayItem, order: Int = 0) async -> UIImage? {
        let key = Self.key(item.source)
        if !stale.contains(key), let picture = await stored(key) { return picture }
        guard !failed.contains(key) else { return nil }
        if case .stash = item.source { return await download(item, key) }
        missingPictures += 1
        defer {
            missingPictures -= 1
            giveTurn()
        }
        if let picture = await inTurn(.quick, order, key, { await self.copy(item, key) }) { return picture }
        guard !Task.isCancelled else { return nil }
        stale.remove(key)
        return await inTurn(.frame, order, key) { await self.grab(item, key) }
    }

    /// One scene instead of a card of three, for places that stand for a single moment.
    func scene(for item: PlayItem, order: Int = 0) async -> UIImage? {
        await picture(for: item, order: order).map(Self.mainScene)
    }

    /// The same, but never asks the server.
    func storedScene(for source: VideoSource) async -> UIImage? {
        await stored(Self.key(source)).map(Self.mainScene)
    }

    private static func mainScene(_ picture: UIImage) -> UIImage {
        guard let pixels = picture.cgImage,
              CGSize(width: pixels.width, height: pixels.height) == AppConfig.cardSize,
              let scene = pixels.cropping(to: AppConfig.cardScenes[0].tile) else { return picture }
        return UIImage(cgImage: scene)
    }

    /// The picture at a time, for a tag. Not kept here. nil without a known length.
    func frame(of item: PlayItem, atMs ms: Int32, order: Int) async -> UIImage? {
        let lengthMs = knownLengthMs(of: item)
        guard lengthMs > 0, await waitForTurn(.frame, order) else { return nil }
        defer { endTurn(.frame) }
        guard !Task.isCancelled else { return nil }
        let position = Float(TimeMap(lengthMs: lengthMs).position(forMs: ms))
        let height = AppConfig.tagPictureWidth * 9 / 16
        let result: FrameGrabber.Result = await withCheckedContinuation { done in
            grabber = FrameGrabber(
                item, position: position, size: CGSize(width: AppConfig.tagPictureWidth, height: height)
            ) { done.resume(returning: $0) }
        }
        grabber = nil
        // Near the beginning of a file that states its length, VLC goes to a place of its own choice.
        if position <= FrameGrabber.leastPosition, result.lengthMs > 0 { return nil }
        if result.picture == nil { AppLog.shared.add("태그 그림을 만들지 못했습니다: \(item.title)") }
        return result.picture
    }

    /// Only for rows on the screen, and only after their pictures.
    func measureLength(of item: PlayItem, order: Int) async {
        let key = Self.key(item.source)
        guard case .smb = item.source, item.knownLengthMs <= 0, lengths[key] == nil,
              !unmeasurable.contains(key), !Task.isCancelled, await waitForTurn(.length, order) else { return }
        defer { endTurn(.length) }
        guard !Task.isCancelled, lengths[key] == nil else { return }
        let map: TimeMap? = await withCheckedContinuation { done in
            probe = LengthProbe(item) { done.resume(returning: $0) }
        }
        probe = nil
        if let map { setLength(map.lengthMs, key) } else { unmeasurable.insert(key) }
    }

    /// Pictures beside a video can appear later or be replaced by hand.
    func refresh(_ entries: [FolderEntry]) {
        let folders = entries.filter(\.isFolder)
        for folder in folders { listed[folder.folderKey] = nil }
        staleFolders.formUnion(folders.map(\.folderKey))
        let videos = entries.filter { !$0.isFolder }.map { VideoSource.nas(path: $0.url.path, serverID: $0.serverID) }
        let picked = folders.compactMap { folder in
            folderPicks[folder.folderKey]?.videoPath.map { VideoSource.nas(path: $0, serverID: folder.serverID) }
        }
        let keys = (videos + picked).map { Self.key($0) }
        stale.formUnion(keys)
        failed.subtract(keys)
        round += 1
    }

    func removeAll() {
        memory.removeAllObjects()
        failed = []
        unmeasurable = []
        stale = []
        lengths = [:]
        folderPicks = [:]
        listed = [:]
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            AppLog.shared.add("썸네일을 지우지 못했습니다: \(error.localizedDescription)")
        }
    }

    private static func key(_ source: VideoSource) -> String {
        let text: String
        switch source {
        case .smb(let path, nil): text = "smb:" + path
        case .smb(let path, let server?): text = "smb:" + server + ":" + path
        case .stash(let id): text = "stash:" + id
        }
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func fileURL(_ key: String) -> URL { folder.appendingPathComponent(key + AppConfig.thumbnailFileEnding) }

    private func stored(_ key: String) async -> UIImage? {
        if let picture = memory.object(forKey: key as NSString) { return picture }
        let path = fileURL(key).path
        let picture = await Task.detached { UIImage(contentsOfFile: path)?.preparingForDisplay() }.value
        if let picture { memory.setObject(picture, forKey: key as NSString) }
        return picture
    }

    private func store(_ picture: UIImage, _ key: String) {
        memory.setObject(picture, forKey: key as NSString)
        guard let data = picture.jpegData(compressionQuality: AppConfig.thumbnailQuality) else {
            AppLog.shared.add("썸네일을 JPEG로 바꾸지 못했습니다.")
            return
        }
        write(data, to: fileURL(key))
    }

    private func setLength(_ ms: Int32, _ key: String) {
        guard ms > 0 else { return }
        lengths[key] = ms
        save(lengths, to: lengthsURL)
    }

    private func save<Value: Encodable>(_ value: Value, to url: URL) {
        do {
            write(try JSONEncoder().encode(value), to: url)
        } catch {
            AppLog.shared.add("\(url.lastPathComponent)을 만들지 못했습니다: \(error.localizedDescription)")
        }
    }

    private func write(_ data: Data, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            AppLog.shared.add("썸네일을 저장하지 못했습니다: \(error.localizedDescription)")
        }
    }

    // MARK: Folders

    /// The next time its card is shown, the folder's picture is chosen anew from these.
    func wasListed(_ folder: FolderEntry, entries: [FolderEntry]) {
        listed[folder.folderKey] = entries
        staleFolders.insert(folder.folderKey)
    }

    /// Shows the remembered picture at once and a better one later. nil means a folder without videos.
    func folderPicture(
        for folder: FolderEntry, settings: ServerSettings, order: Int, show: (UIImage?) -> Void
    ) async {
        let key = folder.folderKey
        let options = settings.smbOptions(serverID: folder.serverID)
        func item(_ pick: FolderPick) -> PlayItem? {
            pick.videoPath.flatMap {
                settings.playItem(source: .nas(path: $0, serverID: folder.serverID), title: pick.title, lengthMs: 0)
            }
        }
        if let known = folderPicks[key] {
            guard staleFolders.contains(key) else {
                if let video = item(known) { show(await picture(for: video, order: order)) }
                return
            }
            if let video = item(known), let picture = await stored(Self.key(video.source)) { show(picture) }
        }
        guard let pick = await self.pick(folder, options: options, order), !Task.isCancelled else { return }
        folderPicks[key] = pick
        listed[key] = nil
        staleFolders.remove(key)
        save(folderPicks, to: folderPicksURL)
        guard let video = item(pick) else { return show(nil) }
        if let picture = await self.picture(for: video, order: order) { show(picture) }
    }

    /// nil when the folder could not be read or its card has gone.
    private func pick(_ folder: FolderEntry, options: [String: Any], _ order: Int) async -> FolderPick? {
        var found = listed[folder.folderKey]
        if found == nil { found = await list(folder, options, order) }
        guard let entries = found else { return nil }
        var videos = entries.filter { !$0.isFolder }
        if videos.isEmpty {
            let inside = NewestFirst.sorted(entries.filter(\.isFolder), name: \.name)
            for next in inside.prefix(AppConfig.folderDepthTries) {
                guard let deeper = await list(next, options, order) else { return nil }
                videos = deeper.filter { !$0.isFolder }
                if !videos.isEmpty { break }
            }
        }
        videos = NewestFirst.sorted(videos, name: \.name)
        guard let newest = videos.first else { return FolderPick() }
        for video in videos.prefix(AppConfig.folderVideoTries) {
            let item = video.playItem(options: options)
            let key = Self.key(item.source)
            var hasPicture = await stored(key) != nil
            if !hasPicture { hasPicture = await inTurn(.quick, order, key, { await self.copy(item, key) }) != nil }
            if hasPicture { return FolderPick(videoPath: video.url.path, title: video.name) }
            if Task.isCancelled { return nil }
        }
        return FolderPick(videoPath: newest.url.path, title: newest.name)
    }

    private func list(_ folder: FolderEntry, _ options: [String: Any], _ order: Int) async -> [FolderEntry]? {
        guard await waitForTurn(.quick, order) else { return nil }
        defer { endTurn(.quick) }
        guard !Task.isCancelled else { return nil }
        let loader = FolderLoader()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            loader.load(folder.url, serverID: folder.serverID, options: options) { done.resume() }
        }
        return loader.state == .loaded ? loader.entries : nil
    }

    // MARK: Turns

    private func inTurn(_ work: Work, _ order: Int, _ key: String, _ make: () async -> UIImage?) async -> UIImage? {
        guard await waitForTurn(work, order) else { return nil }
        defer { endTurn(work) }
        guard !Task.isCancelled, !failed.contains(key) else { return nil }
        // Another row may have asked for the same video in the meantime.
        if !stale.contains(key), let picture = await stored(key) { return picture }
        return await make()
    }

    /// False when the row that asked went away first; then there is no turn to end.
    private func waitForTurn(_ work: Work, _ order: Int) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (turn: CheckedContinuation<Bool, Never>) in
                waiting.append(Waiter(id: id, work: work, order: order, turn: turn))
                giveTurn()
            }
        } onCancel: {
            Task { @MainActor in self.leaveQueue(id) }
        }
    }

    /// From the top of the list down; rows that scrolled away have left the queue. Among equals the
    /// newest request comes first, since `List` starts its rows from the bottom. Copying is quick and never
    /// waits for the slow work of opening a video, which starts only when no copy is left to do.
    private func giveTurn() {
        guard !isPaused else { return }
        while quickTasks < AppConfig.quickTasksAtOnce, let turn = takeNext(.quick) {
            quickTasks += 1
            turn.resume(returning: true)
        }
        guard quickTasks == 0, !isOpeningVideo else { return }
        if let turn = takeNext(.frame) ?? (missingPictures == 0 && !leavesLengths ? takeNext(.length) : nil) {
            isOpeningVideo = true
            turn.resume(returning: true)
        }
    }

    private func takeNext(_ work: Work) -> CheckedContinuation<Bool, Never>? {
        guard let first = waiting.filter({ $0.work == work }).map(\.order).min() else { return nil }
        return waiting.lastIndex { $0.work == work && $0.order == first }.map { waiting.remove(at: $0).turn }
    }

    private func endTurn(_ work: Work) {
        if work == .quick { quickTasks -= 1 } else { isOpeningVideo = false }
        giveTurn()
    }

    private func leaveQueue(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).turn.resume(returning: false)
    }

    // MARK: Sources

    /// nil when there is no usable picture beside the video.
    private func copy(_ item: PlayItem, _ key: String) async -> UIImage? {
        let startedAt = Date()
        var kind = "세로 그림"
        var made: UIImage?
        if let poster = await sidePicture(of: item, suffix: AppConfig.posterSuffix) {
            made = await Task.detached { Self.card(from: poster) }.value
        }
        if made == nil {
            kind = "가로 그림"
            made = await sidePicture(of: item, suffix: AppConfig.fanartSuffix)?
                .shrunk(toWidth: AppConfig.thumbnailSize.width)
        }
        guard let picture = made else { return nil }
        store(picture, key)
        stale.remove(key)
        AppLog.shared.add("썸네일(\(kind)) \(Self.seconds(since: startedAt)): \(item.title)")
        return picture
    }

    private func sidePicture(of item: PlayItem, suffix: String) async -> UIImage? {
        guard let url = PlayItem.pictureURL(beside: item.url, suffix: suffix) else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        let isDone: Bool = await withCheckedContinuation { done in
            copiers[file] = FileCopier(url, options: item.options, to: file) { done.resume(returning: $0) }
        }
        copiers[file] = nil
        if !isDone { AppLog.shared.add("영상 옆 그림을 제때 받지 못했습니다: \(item.title)") }
        // VLC ends the same way for a missing picture; it just leaves no file.
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        defer {
            do {
                try FileManager.default.removeItem(at: file)
            } catch {
                AppLog.shared.add("임시 그림을 지우지 못했습니다: \(error.localizedDescription)")
            }
        }
        guard isDone else { return nil }
        do {
            if let picture = UIImage(data: try Data(contentsOf: file)) { return picture }
            AppLog.shared.add("영상 옆 그림을 풀지 못했습니다: \(item.title)")
        } catch {
            AppLog.shared.add("영상 옆 그림을 읽지 못했습니다: \(error.localizedDescription)")
        }
        return nil
    }

    /// nil for a poster of another make, where the scenes could be anywhere.
    private nonisolated static func card(from poster: UIImage) -> UIImage? {
        guard let pixels = poster.cgImage,
              CGSize(width: pixels.width, height: pixels.height) == AppConfig.posterSize else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: AppConfig.cardSize, format: format).image { context in
            UIColor(white: AppConfig.cardGapWhite, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: AppConfig.cardSize))
            for (crop, tile) in AppConfig.cardScenes {
                guard let scene = pixels.cropping(to: crop) else { continue }
                // Filled and clipped: the shapes differ by about one percent.
                let scale = max(tile.width / crop.width, tile.height / crop.height)
                let size = CGSize(width: crop.width * scale, height: crop.height * scale)
                context.cgContext.saveGState()
                context.clip(to: tile)
                UIImage(cgImage: scene).draw(in: CGRect(
                    x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width, height: size.height))
                context.cgContext.restoreGState()
            }
        }
    }

    private func grab(_ item: PlayItem, _ key: String) async -> UIImage? {
        let startedAt = Date()
        let result: FrameGrabber.Result = await withCheckedContinuation { done in
            grabber = FrameGrabber(item) { done.resume(returning: $0) }
        }
        grabber = nil
        setLength(result.lengthMs, key)
        guard let picture = result.picture else {
            failed.insert(key)
            AppLog.shared.add("썸네일을 만들지 못했습니다: \(item.title)")
            return nil
        }
        store(picture, key)
        AppLog.shared.add("썸네일(영상 장면) \(Self.seconds(since: startedAt)): \(item.title)")
        return picture
    }

    private static func seconds(since start: Date) -> String {
        String(format: "%.1f초", Date().timeIntervalSince(start))
    }

    private func download(_ item: PlayItem, _ key: String) async -> UIImage? {
        guard let url = item.coverURL else { return nil }
        do {
            let request = URLRequest(url: url, timeoutInterval: AppConfig.stashTimeout)
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let full = UIImage(data: data), let picture = await full.shrunk(toWidth: AppConfig.thumbnailSize.width) else {
                failed.insert(key)
                AppLog.shared.add("Stash 그림을 받지 못했습니다 (HTTP \(status)): \(item.title)")
                return nil
            }
            store(picture, key)
            return picture
        } catch {
            // Scrolling away cancels the request, which is no failure.
            if !Task.isCancelled { AppLog.shared.add("Stash 그림 오류: \(error.localizedDescription)") }
            return nil
        }
    }
}

/// One run of VLC's thumbnailer.
private final class FrameGrabber: NSObject, VLCMediaThumbnailerDelegate {
    struct Result {
        let picture: UIImage?
        /// 0 when the file does not state it.
        let lengthMs: Int32
    }

    static let leastPosition: Float = 0.05
    private let item: PlayItem
    private let position: Float
    private let size: CGSize
    private var media: VLCMedia?
    private var thumbnailer: VLCMediaThumbnailer?
    private var completion: ((Result) -> Void)?
    private var absence: AbsenceWatch?
    /// VLC's thumbnailer cannot be stopped; it gives up by itself, and then this decides to try again.
    private var wasLeft = false

    init(
        _ item: PlayItem, position: Float = AppConfig.thumbnailPosition, size: CGSize = AppConfig.thumbnailSize,
        completion: @escaping (Result) -> Void
    ) {
        self.item = item
        self.position = position
        self.size = size
        self.completion = completion
        super.init()
        absence = AbsenceWatch(left: { [weak self] in self?.wasLeft = true }, returned: {})
        begin()
    }

    private func begin() {
        wasLeft = false
        let media = VLCMedia(url: item.url)
        media.addOptions(item.options)
        media.addOptions(AppConfig.shortReadOptions)
        self.media = media
        let thumbnailer = VLCMediaThumbnailer(media: media, andDelegate: self)
        thumbnailer.thumbnailWidth = size.width
        thumbnailer.thumbnailHeight = size.height
        // 0 and 0.3 have a meaning of their own for VLC, see `AppConfig.thumbnailPosition`.
        let inside = min(max(position, 0.0001), Float(AppConfig.lengthProbePositions[0]))
        thumbnailer.snapshotPosition = inside == 0.3 ? 0.3001 : inside
        self.thumbnailer = thumbnailer
        thumbnailer.fetchThumbnail()
    }

    func mediaThumbnailerDidTimeOut(_ mediaThumbnailer: VLCMediaThumbnailer) {
        DispatchQueue.main.async { self.finish(nil) }
    }

    func mediaThumbnailer(_ mediaThumbnailer: VLCMediaThumbnailer, didFinishThumbnail thumbnail: CGImage) {
        let picture = UIImage(cgImage: thumbnail)
        DispatchQueue.main.async { self.finish(picture) }
    }

    private func finish(_ picture: UIImage?) {
        guard let completion else { return }
        if picture == nil, wasLeft { return begin() }
        self.completion = nil
        completion(Result(picture: picture, lengthMs: media?.length.intValue ?? 0))
    }
}
