import AVFoundation
import MobileVLCKit
import UIKit

struct PlayerStats {
    var codec = "-"
    var size = "-"
    var fps = "-"
    var inputMbps = 0.0
    var decoded = 0
    var displayed = 0
    var lost = 0
    var memoryMB = 0.0
    var thermal = "-"
}

struct MediaTrack: Identifiable, Hashable {
    /// VLC's own number; -1 turns the track off.
    let id: Int32
    let name: String
}

enum PictureShape: String, CaseIterable, Identifiable {
    case original = "원본"
    case wide = "16:9"
    case classic = "4:3"
    case cinema = "21:9"
    var id: String { rawValue }
    /// Width divided by height; nil leaves it to the file.
    var aspect: CGFloat? {
        switch self {
        case .original: return nil
        case .wide: return 16.0 / 9
        case .classic: return 4.0 / 3
        case .cinema: return 21.0 / 9
        }
    }
}

final class PlayerModel: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    @Published private(set) var stateText = "준비"
    @Published private(set) var isPlaying = false
    @Published private(set) var positionMs: Int32 = 0
    @Published private(set) var lengthMs: Int32 = 0
    @Published private(set) var stats = PlayerStats()
    /// Nothing to see yet: opening, stalled, or on the way to the place to start from.
    @Published private(set) var isWaiting = true
    @Published private(set) var hasEnded = false
    @Published private(set) var hasFailed = false
    @Published private(set) var rate = 1.0
    @Published private(set) var shape = PictureShape.original
    /// Shape of the file's picture, 0 while unknown.
    @Published private var fileAspect: CGFloat = 0
    @Published private(set) var audioTracks: [MediaTrack] = []
    @Published private(set) var subtitleTracks: [MediaTrack] = []
    @Published private(set) var audioTrackID: Int32 = -1
    @Published private(set) var subtitleTrackID: Int32 = -1

    let surface = UIView()
    private let player = VLCMediaPlayer()
    private var timer: Timer?
    private var lastRead: (bytes: Int32, at: Date)?
    private var item: PlayItem?
    /// Only for files without a stated length.
    private var probe: LengthProbe?
    private var timeMap: TimeMap?
    private var pendingSeek: PendingSeek?
    private var startMs: Int32?
    private var statedLengthMs: Int32 = 0
    private var rateIsApplied = false
    private var lengthIsUnknowable = false
    private var probeIsDone = false
    private var soughtAt = Date.distantPast
    /// Taking a snapshot waits for the next picture, which must not hold up the app.
    private let snapshots = DispatchQueue(label: "local.nasplayer.snapshots")

    private struct PendingSeek {
        let targetMs: Int32
        var position: Double
        var sentAt = Date()
        var tries = 1
    }

    // Order of VLCMediaPlayerState.
    private static let stateNames = ["정지", "여는 중", "버퍼링", "끝", "오류", "재생", "일시정지", "트랙 추가"]

    static func name(of state: VLCMediaPlayerState) -> String {
        let raw = state.rawValue
        return stateNames.indices.contains(raw) ? stateNames[raw] : "상태 \(raw)"
    }

    var pictureAspect: CGFloat { shape.aspect ?? fileAspect }
    /// False while the position is not yet the user's: the video has to reach the place to start from first.
    var isAtUserPosition: Bool { startMs == nil && positionMs > 0 }
    /// Turns times into positions for the preview, the same way seeking does.
    var seekMap: TimeMap? { statedLengthMs > 0 ? TimeMap(lengthMs: statedLengthMs) : timeMap }

    /// The video runs and nothing else is being read for it: time for the preview to get ready.
    var isSettled: Bool {
        isAtUserPosition && !isWaiting && !hasEnded && !hasFailed && lengthMs > 0 && (statedLengthMs > 0 || probeIsDone)
    }

    func start(_ item: PlayItem, fromMs startMs: Int32?, rate: Double) {
        do {
            // Without the playback category the silent switch mutes videos.
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            AppLog.shared.add("오디오 세션 오류: \(error.localizedDescription)")
        }
        self.item = item
        self.rate = rate
        surface.backgroundColor = .black
        // VLC puts its own tap recognizer on this view.
        surface.isUserInteractionEnabled = false
        player.drawable = surface
        player.delegate = self
        AppLog.shared.add("재생 시작: \(item.title)")
        open(item, fromMs: startMs)
        UIApplication.shared.isIdleTimerDisabled = true
        timer = Timer.scheduledTimer(withTimeInterval: AppConfig.statsInterval, repeats: true) { [weak self] _ in
            self?.updateStats()
        }
    }

    private func open(_ item: PlayItem, fromMs startMs: Int32?) {
        self.startMs = startMs
        // Shown right away, although the video gets there a moment later.
        if let startMs { positionMs = startMs }
        rateIsApplied = false
        pendingSeek = nil
        let media = VLCMedia(url: item.url)
        media.addOptions(item.options)
        media.addOptions(["network-caching": AppConfig.networkCachingMilliseconds])
        player.media = media
        player.play()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        probe?.cancel()
        AppLog.shared.add("재생 끝: \(summary)")
        // VLC raises an exception when the picture goes away under a snapshot.
        snapshots.sync {}
        player.stop()
        player.drawable = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func togglePlay() {
        if hasEnded || hasFailed {
            // A lost connection also looks like the end: then go on from where it broke off.
            let sawAll = lengthMs > 0 && Double(positionMs) >= Double(lengthMs) * AppConfig.finishedShare
            reopen(atMs: sawAll ? 0 : positionMs)
        } else if player.isPlaying { player.pause() } else { player.play() }
    }

    /// VLC does not seek in a stream that is over.
    private func reopen(atMs ms: Int32) {
        guard let item else { return }
        hasEnded = false
        hasFailed = false
        isWaiting = true
        positionMs = ms
        open(item, fromMs: ms > 0 ? ms : nil)
    }

    func setRate(_ value: Double) {
        rate = value
        player.rate = Float(value)
    }

    func setShape(_ value: PictureShape) {
        shape = value
        guard value != .original else {
            player.videoAspectRatio = nil
            return
        }
        // VLC copies the text.
        value.rawValue.withCString { player.videoAspectRatio = UnsafeMutablePointer(mutating: $0) }
    }

    func selectAudio(_ id: Int32) {
        player.currentAudioTrackIndex = id
        audioTrackID = id
    }

    func selectSubtitle(_ id: Int32) {
        player.currentVideoSubTitleIndex = id
        subtitleTrackID = id
    }

    func seek(toMs target: Int32) {
        let clamped = max(0, lengthMs > 0 ? min(target, lengthMs) : target)
        if hasEnded || hasFailed { return reopen(atMs: clamped) }
        positionMs = clamped
        soughtAt = Date()
        // Without a length VLC cannot jump yet; `refresh` does it as soon as there is one.
        guard lengthMs > 0 || lengthIsUnknowable else {
            startMs = clamped
            return
        }
        startMs = nil
        if statedLengthMs <= 0, let map = timeMap {
            pendingSeek = PendingSeek(targetMs: clamped, position: map.position(forMs: clamped))
            player.position = Float(pendingSeek?.position ?? 0)
        } else {
            player.time = VLCTime(int: clamped)
        }
    }

    /// The first time VLC reports after a jump is where it really landed.
    private func checkLanding() {
        guard var seek = pendingSeek, Date().timeIntervalSince(seek.sentAt) > AppConfig.seekSettleTime else { return }
        let landed = player.time.intValue
        timeMap?.add(position: seek.position, ms: landed)
        if abs(landed - seek.targetMs) > AppConfig.seekToleranceMs, seek.tries < AppConfig.seekTries, let map = timeMap {
            seek.position = map.position(forMs: seek.targetMs)
            seek.sentAt = Date()
            seek.tries += 1
            pendingSeek = seek
            player.position = Float(seek.position)
        } else {
            AppLog.shared.add("이동: 목표 \(seek.targetMs / 1000)초, 도착 \(landed / 1000)초, \(seek.tries)번")
            pendingSeek = nil
        }
    }

    /// Writes the picture on the screen to a PNG file. False when there is none, or when it could still
    /// be from before a jump.
    @MainActor func saveSnapshot(to file: URL) async -> Bool {
        guard isAtUserPosition, !isWaiting, !hasEnded, !hasFailed, pendingSeek == nil, player.hasVideoOut,
              Date().timeIntervalSince(soughtAt) > AppConfig.tagPictureSettleTime else { return false }
        let playing = player
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            snapshots.async {
                // A height of 0 keeps the shape. VLC raises an exception without a picture.
                if playing.hasVideoOut {
                    playing.saveVideoSnapshot(at: file.path, withWidth: Int32(AppConfig.tagPictureWidth), andHeight: 0)
                }
                done.resume()
            }
        }
        return FileManager.default.fileExists(atPath: file.path)
    }

    private func findLengthIfMissing() {
        guard statedLengthMs <= 0, player.time.intValue > 0, let item else { return }
        if timeMap == nil, item.knownLengthMs > 0 { timeMap = TimeMap(lengthMs: item.knownLengthMs) }
        guard probe == nil, player.time.intValue >= AppConfig.lengthProbeAfterMs else { return }
        probe = LengthProbe(item) { [weak self] map in
            self?.probeIsDone = true
            if let map { self?.timeMap = map }
            // Then there is no way to get to the start place either; do not wait for it.
            if self?.timeMap == nil {
                self?.lengthIsUnknowable = true
                self?.startMs = nil
            }
            AppLog.shared.add(map.map { "길이를 파일 끝에서 찾음: \($0.lengthMs / 1000)초" } ?? "길이를 찾지 못했습니다.")
        }
    }

    func skip(seconds: Int32) { seek(toMs: positionMs + seconds * 1000) }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        DispatchQueue.main.async { self.refresh(logState: true) }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        DispatchQueue.main.async {
            self.checkLanding()
            self.refresh(logState: false)
        }
    }

    private func refresh(logState: Bool) {
        let name = Self.name(of: player.state)
        if logState, name != stateText { AppLog.shared.add("상태: \(name)") }
        stateText = name
        isPlaying = player.isPlaying
        hasEnded = player.state == .ended
        hasFailed = player.state == .error
        // VLC says "buffering" during normal playback too.
        let isLoading = !player.isPlaying && (player.state == .opening || player.state == .buffering)
        isWaiting = !hasEnded && !hasFailed && (isLoading || startMs != nil)
        // A player that is over reports time 0, which would erase how far the user got.
        guard !hasEnded, !hasFailed, player.state != .stopped else { return }
        if pendingSeek == nil, startMs == nil { positionMs = player.time.intValue }
        if !rateIsApplied, player.time.intValue > 0 {
            rateIsApplied = true
            if rate != 1 { player.rate = Float(rate) }
        }
        statedLengthMs = player.media?.length.intValue ?? 0
        findLengthIfMissing()
        lengthMs = statedLengthMs > 0 ? statedLengthMs : timeMap?.lengthMs ?? 0
        if let start = startMs, lengthMs > 0, player.time.intValue > 0 { seek(toMs: start) }
    }

    private func updateStats() {
        guard let media = player.media else { return }
        var next = PlayerStats()
        for case let track as [String: Any] in media.tracksInformation
        where track[VLCMediaTracksInformationType] as? String == VLCMediaTracksInformationTypeVideo {
            if let code = track[VLCMediaTracksInformationCodec] as? NSNumber {
                next.codec = VLCMedia.codecName(
                    forFourCC: code.uint32Value, trackType: VLCMediaTracksInformationTypeVideo)
            }
            let width = (track[VLCMediaTracksInformationVideoWidth] as? NSNumber)?.intValue ?? 0
            let height = (track[VLCMediaTracksInformationVideoHeight] as? NSNumber)?.intValue ?? 0
            next.size = "\(width)×\(height)"
            fileAspect = Self.aspect(of: track, width: width, height: height)
            let rate = (track[VLCMediaTracksInformationFrameRate] as? NSNumber)?.doubleValue ?? 0
            let base = (track[VLCMediaTracksInformationFrameRateDenominator] as? NSNumber)?.doubleValue ?? 0
            if base > 0 { next.fps = String(format: "%.2f", rate / base) }
        }
        let counters = media.statistics
        let now = Date()
        if let last = lastRead, counters.readBytes >= last.bytes {
            let seconds = now.timeIntervalSince(last.at)
            if seconds > 0 { next.inputMbps = Double(counters.readBytes - last.bytes) * 8 / seconds / 1_000_000 }
        }
        lastRead = (counters.readBytes, now)
        next.decoded = Int(counters.decodedVideo)
        next.displayed = Int(counters.displayedPictures)
        next.lost = Int(counters.lostPictures)
        next.memoryMB = Self.memoryFootprintMB()
        next.thermal = Self.thermalName(ProcessInfo.processInfo.thermalState)
        stats = next
        updateTracks()
    }

    private static func aspect(of track: [String: Any], width: Int, height: Int) -> CGFloat {
        guard width > 0, height > 0 else { return 0 }
        // Broadcast recordings can have pixels that are not square.
        let pixel = (track[VLCMediaTracksInformationSourceAspectRatio] as? NSNumber)?.doubleValue ?? 0
        let pixelBase = (track[VLCMediaTracksInformationSourceAspectRatioDenominator] as? NSNumber)?.doubleValue ?? 0
        let square = pixel > 0 && pixelBase > 0 ? pixel / pixelBase : 1
        let aspect = Double(width) * square / Double(height)
        // From libvlc_video_orient_left_top on, the picture is stored lying on its side.
        let orientation = (track[VLCMediaTracksInformationVideoOrientation] as? NSNumber)?.intValue ?? 0
        return CGFloat(orientation >= 4 ? 1 / aspect : aspect)
    }

    private func updateTracks() {
        audioTracks = Self.tracks(player.audioTrackIndexes, player.audioTrackNames)
        subtitleTracks = Self.tracks(player.videoSubTitlesIndexes, player.videoSubTitlesNames)
        audioTrackID = player.currentAudioTrackIndex
        subtitleTrackID = player.currentVideoSubTitleIndex
    }

    private static func tracks(_ ids: [Any], _ names: [Any]) -> [MediaTrack] {
        zip(ids, names).compactMap { id, name in
            guard let id = (id as? NSNumber)?.int32Value else { return nil }
            return MediaTrack(id: id, name: id == -1 ? "끔" : name as? String ?? "트랙 \(id)")
        }
    }

    private var summary: String {
        "\(stats.codec) \(stats.size) \(stats.fps)fps, 표시 \(stats.displayed), 버림 \(stats.lost), "
            + String(format: "메모리 %.0fMB", stats.memoryMB) + ", 발열 \(stats.thermal)"
    }

    private static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "정상"
        case .fair: return "약간"
        case .serious: return "높음"
        case .critical: return "위험"
        @unknown default: return "알 수 없음"
        }
    }

    /// The number iOS compares with the app's memory limit.
    private static func memoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
