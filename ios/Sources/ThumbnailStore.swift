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

    private let folder = URL.cachesDirectory.appendingPathComponent(AppConfig.thumbnailFolderName)
    private var lengthsURL: URL { folder.appendingPathComponent(AppConfig.thumbnailLengthsFileName) }
    private let memory = NSCache<NSString, UIImage>()
    /// Not tried again until the app restarts.
    private var failed: Set<String> = []
    private var unmeasurable: Set<String> = []
    /// Have a picture, but a better one may lie beside the video by now.
    private var stale: Set<String> = []
    private var waiting: [Waiter] = []
    /// Rows still without their picture, whether or not they are in the queue at this moment.
    private var missingPictures = 0
    private var isCopying = false
    private var isOpeningVideo = false
    /// VLC's thumbnailer does not keep itself alive while it works.
    private var grabber: FrameGrabber?
    private var copier: FileCopier?
    private var probe: LengthProbe?

    private enum Work { case copy, frame, length }

    private struct Waiter {
        let id: UUID
        let work: Work
        let turn: CheckedContinuation<Bool, Never>
    }

    init() {
        memory.countLimit = AppConfig.thumbnailsInMemory
        guard FileManager.default.fileExists(atPath: lengthsURL.path) else { return }
        do {
            lengths = try JSONDecoder().decode([String: Int32].self, from: Data(contentsOf: lengthsURL))
        } catch {
            AppLog.shared.add("영상 길이 목록을 읽지 못했습니다: \(error.localizedDescription)")
        }
    }

    func lengthMs(for source: VideoSource) -> Int32 { lengths[Self.key(source)] ?? 0 }

    /// nil when there is no picture, or when the row that asked has gone.
    func picture(for item: PlayItem) async -> UIImage? {
        let key = Self.key(item.source)
        if !stale.contains(key), let picture = await stored(key) { return picture }
        guard !failed.contains(key) else { return nil }
        if case .stash = item.source { return await download(item, key) }
        missingPictures += 1
        defer {
            missingPictures -= 1
            giveTurn()
        }
        if let picture = await inTurn(.copy, key, { await self.copy(item, key) }) { return picture }
        guard !Task.isCancelled else { return nil }
        stale.remove(key)
        return await inTurn(.frame, key) { await self.grab(item, key) }
    }

    /// Only for rows on the screen, and only after their pictures.
    func measureLength(of item: PlayItem) async {
        let key = Self.key(item.source)
        guard case .smb = item.source, item.knownLengthMs <= 0, lengths[key] == nil,
              !unmeasurable.contains(key), !Task.isCancelled, await waitForTurn(.length) else { return }
        defer { endTurn(.length) }
        guard !Task.isCancelled, lengths[key] == nil else { return }
        let map: TimeMap? = await withCheckedContinuation { done in
            probe = LengthProbe(item) { done.resume(returning: $0) }
        }
        probe = nil
        if let map { setLength(map.lengthMs, key) } else { unmeasurable.insert(key) }
    }

    /// Pictures beside a video can appear later or be replaced by hand.
    func refresh(_ sources: [VideoSource]) {
        let keys = sources.map(Self.key)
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
        case .smb(let path): text = "smb:" + path
        case .stash(let id): text = "stash:" + id
        }
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func fileURL(_ key: String) -> URL { folder.appendingPathComponent(key + ".jpg") }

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
        do {
            write(try JSONEncoder().encode(lengths), to: lengthsURL)
        } catch {
            AppLog.shared.add("영상 길이 목록을 만들지 못했습니다: \(error.localizedDescription)")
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

    // MARK: Turns

    private func inTurn(_ work: Work, _ key: String, _ make: () async -> UIImage?) async -> UIImage? {
        guard await waitForTurn(work) else { return nil }
        defer { endTurn(work) }
        guard !Task.isCancelled, !failed.contains(key) else { return nil }
        // Another row may have asked for the same video in the meantime.
        if !stale.contains(key), let picture = await stored(key) { return picture }
        return await make()
    }

    /// False when the row that asked went away first; then there is no turn to end.
    private func waitForTurn(_ work: Work) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (turn: CheckedContinuation<Bool, Never>) in
                waiting.append(Waiter(id: id, work: work, turn: turn))
                giveTurn()
            }
        } onCancel: {
            Task { @MainActor in self.leaveQueue(id) }
        }
    }

    /// The newest request first: that is what the user is looking at. Copying is quick and never
    /// waits for the slow work of opening a video, which starts only when no copy is left to do.
    private func giveTurn() {
        guard !isPaused else { return }
        if !isCopying, let turn = takeNewest(.copy) {
            isCopying = true
            turn.resume(returning: true)
        }
        guard !isCopying, !isOpeningVideo else { return }
        if let turn = takeNewest(.frame) ?? (missingPictures == 0 ? takeNewest(.length) : nil) {
            isOpeningVideo = true
            turn.resume(returning: true)
        }
    }

    private func takeNewest(_ work: Work) -> CheckedContinuation<Bool, Never>? {
        waiting.lastIndex { $0.work == work }.map { waiting.remove(at: $0).turn }
    }

    private func endTurn(_ work: Work) {
        if work == .copy { isCopying = false } else { isOpeningVideo = false }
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
        var full = await sidePicture(of: item, suffix: AppConfig.posterSuffix).flatMap(Self.posterScene)
        if full == nil {
            kind = "가로 그림"
            full = await sidePicture(of: item, suffix: AppConfig.fanartSuffix)
        }
        guard let full, let picture = await Self.shrunk(full) else { return nil }
        store(picture, key)
        stale.remove(key)
        AppLog.shared.add("썸네일(\(kind)) \(Self.seconds(since: startedAt)): \(item.title)")
        return picture
    }

    private func sidePicture(of item: PlayItem, suffix: String) async -> UIImage? {
        guard let url = PlayItem.pictureURL(beside: item.url, suffix: suffix) else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        let isDone: Bool = await withCheckedContinuation { done in
            copier = FileCopier(url, options: item.options, to: file) { done.resume(returning: $0) }
        }
        copier = nil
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
    private static func posterScene(_ poster: UIImage) -> UIImage? {
        guard let pixels = poster.cgImage,
              CGSize(width: pixels.width, height: pixels.height) == AppConfig.posterSize else { return nil }
        return pixels.cropping(to: AppConfig.posterScene).map { UIImage(cgImage: $0) }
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

    private static func shrunk(_ full: UIImage) async -> UIImage? {
        guard full.size.width > 0 else { return nil }
        let width = AppConfig.thumbnailSize.width
        return await full.byPreparingThumbnail(
            ofSize: CGSize(width: width, height: width * full.size.height / full.size.width))
    }

    private func download(_ item: PlayItem, _ key: String) async -> UIImage? {
        guard let url = item.coverURL else { return nil }
        do {
            let request = URLRequest(url: url, timeoutInterval: AppConfig.stashTimeout)
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let full = UIImage(data: data), let picture = await Self.shrunk(full) else {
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

    private let media: VLCMedia
    private var thumbnailer: VLCMediaThumbnailer?
    private var completion: ((Result) -> Void)?

    init(_ item: PlayItem, completion: @escaping (Result) -> Void) {
        media = VLCMedia(url: item.url)
        media.addOptions(item.options)
        self.completion = completion
        super.init()
        let thumbnailer = VLCMediaThumbnailer(media: media, andDelegate: self)
        thumbnailer.thumbnailWidth = AppConfig.thumbnailSize.width
        thumbnailer.thumbnailHeight = AppConfig.thumbnailSize.height
        thumbnailer.snapshotPosition = AppConfig.thumbnailPosition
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
        self.completion = nil
        completion(Result(picture: picture, lengthMs: media.length.intValue))
    }
}
