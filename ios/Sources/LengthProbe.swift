import Foundation
import MobileVLCKit

/// Finds the length of a file that does not state it. In a recording on the NAS it reads the times at the
/// beginning and the end by itself. For anything else VLC opens the file a second time without sound or
/// picture, jumps close to the end and tells the time there.
final class LengthProbe: NSObject, VLCMediaPlayerDelegate {
    private let item: PlayItem
    private let completion: (TimeMap?) -> Void
    private var positions = AppConfig.lengthProbePositions
    private var player: VLCMediaPlayer?
    private var soughtAt: Date?
    private var timeout: Timer?
    private var absence: AbsenceWatch?
    private var isToRead: Bool
    /// Changes whenever what is under way no longer counts.
    private var attempt = 0
    private let queue = DispatchQueue(label: "local.nasplayer.length", qos: .userInitiated)

    /// Whether it takes only two short reads, which do not disturb a video that is just starting.
    static func isQuick(_ item: PlayItem) -> Bool {
        item.url.scheme == "smb" && AppConfig.transportStreamExtensions.contains(item.url.pathExtension.lowercased())
    }

    init(_ item: PlayItem, completion: @escaping (TimeMap?) -> Void) {
        self.item = item
        self.completion = completion
        isToRead = Self.isQuick(item)
        super.init()
        absence = AbsenceWatch(left: { [weak self] in self?.close() }, returned: { [weak self] in self?.tryNext() })
        tryNext()
    }

    func cancel() {
        absence = nil
        close()
    }

    private func close() {
        attempt += 1
        timeout?.invalidate()
        timeout = nil
        player?.retire()
        player = nil
        soughtAt = nil
    }

    private func tryNext() {
        close()
        if isToRead {
            isToRead = false
            return read()
        }
        guard !positions.isEmpty else {
            absence = nil
            return completion(nil)
        }
        let media = VLCMedia(url: item.url)
        media.addOptions(item.options)
        media.addOptions(AppConfig.shortReadOptions)
        media.addOption(":no-audio")
        media.addOption(":no-video")
        let next = VLCMediaPlayer()
        next.delegate = self
        next.media = media
        player = next
        timeout = Timer.scheduledTimer(withTimeInterval: AppConfig.lengthProbeTimeout, repeats: false) { [weak self] _ in
            self?.failed()
        }
        next.play()
    }

    private func read() {
        let item = item, attempt = attempt
        queue.async { [weak self] in
            let found = Result { try Self.readEnd(of: item) }
            DispatchQueue.main.async {
                guard let self, self.attempt == attempt else { return }
                switch found {
                case .success(let map?):
                    self.cancel()
                    self.completion(map)
                case .success(nil):
                    AppLog.shared.add("녹화 끝에서 시간을 찾지 못해 VLC로 길이를 찾습니다.")
                    self.tryNext()
                case .failure(let error):
                    AppLog.shared.add("녹화 끝을 읽지 못해 VLC로 길이를 찾습니다: \(error)")
                    self.tryNext()
                }
            }
        }
    }

    private static func readEnd(of item: PlayItem) throws -> TimeMap? {
        guard let file = ShareFile(item) else { return nil }
        defer { file.close() }
        let head = try file.read(at: 0, count: 2 * AppConfig.scrubChunk)
        guard let program = TransportStream.program(in: head),
              let beginning = TransportStream.beginning(of: head, program) else { return nil }
        let clock = StreamClock(beginning: beginning)
        for reach in [2 * AppConfig.scrubChunk, AppConfig.scrubReach] {
            let offset = file.size - min(file.size, UInt64(reach))
            let tail = try file.read(at: offset, count: reach)
            if let map = TransportStream.end(of: tail, at: offset, size: file.size, program, clock) { return map }
        }
        return nil
    }

    private func failed() {
        guard player != nil else { return }
        positions.removeFirst()
        tryNext()
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { self.timeChanged() }
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async {
            // A short file can end before a time arrives.
            if self.player?.state == .ended || self.player?.state == .error { self.failed() }
        }
    }

    private func timeChanged() {
        guard let player, let position = positions.first else { return }
        let statedMs = player.media?.length.intValue ?? 0
        if statedMs > 0 {
            cancel()
            return completion(TimeMap(lengthMs: statedMs))
        }
        guard let soughtAt else {
            self.soughtAt = Date()
            player.position = Float(position)
            return
        }
        guard Date().timeIntervalSince(soughtAt) > AppConfig.seekSettleTime else { return }
        let ms = player.time.intValue
        guard ms > 0 else { return }
        cancel()
        completion(TimeMap(position: position, ms: ms))
    }
}
