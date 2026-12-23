import CryptoKit
import MobileVLCKit
import UIKit

/// Pictures and lengths of videos for the lists, kept on disk by where the video comes from.
/// Videos on the NAS are opened one at a time, and only while nothing plays.
@MainActor
final class ThumbnailStore: ObservableObject {
    @Published private var lengths: [String: Int32] = [:]
    var isPaused = false { didSet { giveTurn() } }

    private let folder = URL.cachesDirectory.appendingPathComponent(AppConfig.thumbnailFolderName)
    private var lengthsURL: URL { folder.appendingPathComponent(AppConfig.thumbnailLengthsFileName) }
    private let memory = NSCache<NSString, UIImage>()
    /// Not tried again until the app restarts.
    private var failed: Set<String> = []
    private var waiting: [(id: UUID, turn: CheckedContinuation<Void, Never>)] = []
    private var isBusy = false
    /// VLC's thumbnailer does not keep itself alive while it works.
    private var grabber: FrameGrabber?
    private var probe: LengthProbe?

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
        if let picture = await stored(key) { return picture }
        guard !failed.contains(key) else { return nil }
        if case .stash = item.source { return await download(item, key) }
        await waitForTurn()
        // Another row may have asked for the same video in the meantime.
        if Task.isCancelled || failed.contains(key) {
            endTurn()
            return nil
        }
        if let picture = await stored(key) {
            endTurn()
            return picture
        }
        return await grab(item, key)
    }

    func removeAll() {
        memory.removeAllObjects()
        failed = []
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

    private func waitForTurn() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
                waiting.append((id, turn))
                giveTurn()
            }
        } onCancel: {
            Task { @MainActor in self.leaveQueue(id) }
        }
    }

    private func giveTurn() {
        guard !isBusy, !isPaused, !waiting.isEmpty else { return }
        isBusy = true
        waiting.removeFirst().turn.resume()
    }

    private func endTurn() {
        isBusy = false
        giveTurn()
    }

    /// A row that scrolled away goes first: it only has to notice that it was cancelled.
    private func leaveQueue(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.insert(waiting.remove(at: index), at: 0)
        giveTurn()
    }

    // MARK: Sources

    /// Ends the turn it was called in.
    private func grab(_ item: PlayItem, _ key: String) async -> UIImage? {
        let result: FrameGrabber.Result = await withCheckedContinuation { done in
            grabber = FrameGrabber(item) { done.resume(returning: $0) }
        }
        grabber = nil
        if let picture = result.picture {
            store(picture, key)
        } else {
            failed.insert(key)
            AppLog.shared.add("썸네일을 만들지 못했습니다: \(item.title)")
        }
        setLength(result.lengthMs, key)
        if result.lengthMs > 0 || lengths[key] != nil || result.picture == nil || isPaused {
            endTurn()
        } else {
            // The row gets its picture now; the length follows.
            probe = LengthProbe(item) { map in
                self.probe = nil
                self.setLength(map?.lengthMs ?? 0, key)
                self.endTurn()
            }
        }
        return result.picture
    }

    private func download(_ item: PlayItem, _ key: String) async -> UIImage? {
        guard let url = item.pictureURL else { return nil }
        do {
            let request = URLRequest(url: url, timeoutInterval: AppConfig.stashTimeout)
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let full = UIImage(data: data), full.size.width > 0 else {
                failed.insert(key)
                AppLog.shared.add("Stash 그림을 받지 못했습니다 (HTTP \(status)): \(item.title)")
                return nil
            }
            let width = AppConfig.thumbnailSize.width
            let size = CGSize(width: width, height: width * full.size.height / full.size.width)
            let picture = await full.byPreparingThumbnail(ofSize: size) ?? full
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
