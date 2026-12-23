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

final class PlayerModel: NSObject, ObservableObject, VLCMediaPlayerDelegate {
    @Published private(set) var stateText = "준비"
    @Published private(set) var isPlaying = false
    @Published private(set) var positionMs: Int32 = 0
    @Published private(set) var lengthMs: Int32 = 0
    @Published private(set) var stats = PlayerStats()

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

    private struct PendingSeek {
        let targetMs: Int32
        var position: Double
        var sentAt = Date()
        var tries = 1
    }

    // Order of VLCMediaPlayerState.
    private static let stateNames = ["정지", "여는 중", "버퍼링", "끝", "오류", "재생", "일시정지", "트랙 추가"]

    func start(_ item: PlayItem) {
        do {
            // Without the playback category the silent switch mutes videos.
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            AppLog.shared.add("오디오 세션 오류: \(error.localizedDescription)")
        }
        self.item = item
        startMs = item.startMs
        surface.backgroundColor = .black
        let media = VLCMedia(url: item.url)
        media.addOptions(item.options)
        media.addOptions(["network-caching": AppConfig.networkCachingMilliseconds])
        player.drawable = surface
        player.delegate = self
        player.media = media
        AppLog.shared.add("재생 시작: \(item.title)")
        player.play()
        UIApplication.shared.isIdleTimerDisabled = true
        timer = Timer.scheduledTimer(withTimeInterval: AppConfig.statsInterval, repeats: true) { [weak self] _ in
            self?.updateStats()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        probe?.cancel()
        AppLog.shared.add("재생 끝: \(summary)")
        player.stop()
        player.drawable = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func togglePlay() {
        if player.isPlaying { player.pause() } else { player.play() }
    }

    func seek(toMs target: Int32) {
        let clamped = max(0, lengthMs > 0 ? min(target, lengthMs) : target)
        positionMs = clamped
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

    private func findLengthIfMissing() {
        guard statedLengthMs <= 0, positionMs > 0, let item else { return }
        if timeMap == nil, item.knownLengthMs > 0 { timeMap = TimeMap(lengthMs: item.knownLengthMs) }
        guard probe == nil, positionMs >= AppConfig.lengthProbeAfterMs else { return }
        probe = LengthProbe(item) { [weak self] map in
            if let map { self?.timeMap = map }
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
        let raw = player.state.rawValue
        let name = Self.stateNames.indices.contains(raw) ? Self.stateNames[raw] : "상태 \(raw)"
        if logState, name != stateText { AppLog.shared.add("상태: \(name)") }
        stateText = name
        isPlaying = player.isPlaying
        if pendingSeek == nil { positionMs = player.time.intValue }
        statedLengthMs = player.media?.length.intValue ?? 0
        findLengthIfMissing()
        lengthMs = statedLengthMs > 0 ? statedLengthMs : timeMap?.lengthMs ?? 0
        if let start = startMs, lengthMs > 0, positionMs > 0 {
            startMs = nil
            seek(toMs: start)
        }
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
