import UIKit

/// The picture under the finger, much sooner than a second player can show it: reads the piece of the
/// recording around that time straight from the NAS and decodes its next key frame.
final class ScrubReader: ObservableObject {
    struct Picture {
        let image: UIImage
        let targetMs: Int32
        /// Where the picture really is, as time and as share of the file.
        let ms: Int32
        /// Only for MPEG-TS; in the other files VLC finds the place by its time.
        var position: Double?
    }

    /// Stays until the next drag.
    @Published private(set) var picture: Picture?
    /// False for files this cannot read; then there is `PreviewPlayer`.
    @Published private(set) var isUsable = false

    private var worker: ScrubWorker?
    /// nil without a drag.
    private var dragMap: TimeMap?
    /// Changes with every drag, so that pictures arriving late are left out.
    private var drag = 0
    private var report = Report()

    private struct Report {
        var delays: [TimeInterval] = []
        var beganAt = Date()
        var firstAfter: TimeInterval?
        var bytesBefore = 0
        var bytes = 0

        var text: String {
            guard let firstAfter else { return "끌기: 그림 없음" }
            let sorted = delays.sorted()
            let numbers = String(
                format: "첫 그림 %.2f초, 보통 %.2f초, 가장 늦음 %.2f초, 읽음 %.1fMB",
                firstAfter, sorted[sorted.count / 2], sorted[sorted.count - 1], Double(bytes - bytesBefore) / 1_000_000)
            return "끌기: 그림 \(delays.count)장, " + numbers
        }
    }

    func use(_ item: PlayItem) {
        let ending = item.url.pathExtension.lowercased()
        let format = FrameIndex.Format(fileExtension: ending)
        guard format != nil || AppConfig.transportStreamExtensions.contains(ending),
              let file = ShareFile(item) else { return }
        worker = ScrubWorker(file, format, shown: { [weak self] picture, wish, bytes in
            DispatchQueue.main.async { self?.arrived(picture, wish, bytes) }
        }, gaveUp: { [weak self] in
            DispatchQueue.main.async { self?.isUsable = false }
        })
        isUsable = true
    }

    /// Opens the file and reads what is around the place being watched.
    func warmUp(map: TimeMap?, ms: Int32) {
        guard let map else { return }
        worker?.want(.init(targetMs: ms, map: map, drag: nil))
    }

    func begin(map: TimeMap?) {
        drag += 1
        picture = nil
        let bytes = report.bytes
        report = Report()
        report.bytes = bytes
        report.bytesBefore = bytes
        dragMap = map
    }

    func show(ms: Int32) {
        guard let map = dragMap else { return }
        worker?.want(.init(targetMs: ms, map: map, drag: drag))
    }

    func end() {
        guard dragMap != nil else { return }
        dragMap = nil
        drag += 1
        worker?.finish()
        AppLog.shared.add(report.text)
    }

    /// Gives the connection back. The next wish opens a new one.
    func hangUp() { worker?.hangUp() }

    func forget() { worker?.forget() }

    func stop() {
        hangUp()
        worker = nil
        isUsable = false
    }

    private func arrived(_ next: Picture, _ wish: ScrubWorker.Wish, _ bytes: Int) {
        report.bytes = bytes
        guard wish.drag == drag else { return }
        let now = Date()
        report.delays.append(now.timeIntervalSince(wish.askedAt))
        if report.firstAfter == nil { report.firstAfter = now.timeIntervalSince(report.beganAt) }
        picture = next
    }
}

/// Does the waiting for `ScrubReader` on a queue of its own.
final class ScrubWorker {
    struct Wish {
        let targetMs: Int32
        let map: TimeMap
        /// nil while only getting ready.
        let drag: Int?
        let askedAt = Date()
    }

    private struct Failure: Error {
        let reason: String
        /// Trying again would end the same way.
        var isFinal = false
    }

    private struct Scene {
        let image: UIImage
        let ms: Int32
    }

    private let queue = DispatchQueue(label: "local.nasplayer.scrub", qos: .userInitiated)
    private let wishes = NewestWish<Wish>()
    private let shown: (ScrubReader.Picture, Wish, Int) -> Void
    private let gaveUp: () -> Void

    // Only used on the queue.
    private let file: ShareFile
    private let decoder = FrameDecoder()
    /// nil for MPEG-TS, which has no list of its key frames.
    private let format: FrameIndex.Format?
    private var index: FrameIndex?
    private var program: TransportStream.Program?
    private var clock: StreamClock?
    /// Becomes more exact with every picture found.
    private var map: TimeMap?
    private var clockIsUseless = false
    private var chunks = Shelf<UInt64, [UInt8]>(limit: AppConfig.scrubChunksMemory)
    /// By where they begin in the file, or by their number in the list.
    private var scenes = Shelf<UInt64, Scene>(limit: AppConfig.scrubPicturesMemory)
    private var failures = 0
    private var lastTargetMs: Int32?
    private var hasGivenUp = false

    init(
        _ file: ShareFile, _ format: FrameIndex.Format?, shown: @escaping (ScrubReader.Picture, Wish, Int) -> Void,
        gaveUp: @escaping () -> Void
    ) {
        self.file = file
        self.format = format
        self.shown = shown
        self.gaveUp = gaveUp
    }

    func want(_ wish: Wish) {
        if wishes.put(wish) { queue.async { self.work() } }
    }

    func finish() { wishes.clear() }

    func hangUp() {
        wishes.clear()
        queue.async {
            self.file.close()
            self.decoder.close()
            self.failures = 0
        }
    }

    func forget() {
        queue.async {
            self.chunks.removeAll()
            self.scenes.removeAll()
        }
    }

    private func work() {
        while let wish = wishes.take() {
            guard !hasGivenUp else { continue }
            do {
                shown(try picture(for: wish), wish, file.bytesRead)
                failures = 0
                if wish.drag != nil { try readAhead(of: wish.targetMs) }
                lastTargetMs = wish.targetMs
            } catch {
                failed(error, wish)
            }
        }
    }

    private func failed(_ error: Error, _ wish: Wish) {
        failures += 1
        let reason: String
        var isFinal = failures >= AppConfig.scrubFailures
        switch error {
        case let error as Failure:
            reason = error.reason
            isFinal = isFinal || error.isFinal
        case let error as FrameIndex.Failure:
            reason = error.reason
            isFinal = isFinal || error.isFinal
        case let error as ShareFile.Failure: reason = "NAS \(error.step) \(error.code)"
        case let error as FrameDecoder.Failure: reason = "\(error.step) \(error.code)"
        default: reason = error.localizedDescription
        }
        AppLog.shared.add("키프레임을 읽지 못했습니다(\(reason))\(isFinal ? ". 작은 미리보기를 씁니다." : "")")
        guard isFinal else { return wishes.putBack(wish) }
        hasGivenUp = true
        file.close()
        decoder.close()
        gaveUp()
    }

    /// Program, first time and, through the file, the size.
    private func prepare() throws {
        guard program == nil else { return }
        let head = try file.read(at: 0, count: 2 * AppConfig.scrubChunk)
        guard let found = TransportStream.program(in: head) else {
            throw Failure(reason: "모르는 영상 형식", isFinal: true)
        }
        guard let first = TransportStream.beginning(of: head, found) else {
            throw Failure(reason: "시간이 없음", isFinal: true)
        }
        clock = StreamClock(beginning: first)
        program = found
    }

    private func picture(for wish: Wish) throws -> ScrubReader.Picture {
        // The size is needed before anything can be found.
        try file.open()
        if let format { return try listedPicture(for: wish, format) }
        try prepare()
        guard let clock else { throw Failure(reason: "시간이 없음", isFinal: true) }
        var map = clockIsUseless ? wish.map : self.map ?? wish.map
        let size = Double(file.size)
        var tries = 1
        while true {
            let (start, frame) = try keyFrame(near: UInt64(map.position(forMs: wish.targetMs) * size))
            let ms = clock.ms(frame.pts)
            let offBy = ms - wish.targetMs
            if !clockIsUseless {
                let isNear = offBy > -AppConfig.scrubEarlyMs && offBy < AppConfig.scrubLateMs
                if !isNear, tries < AppConfig.scrubTries {
                    map.add(position: Double(start) / size, ms: ms)
                    tries += 1
                    continue
                }
                if abs(offBy) > AppConfig.scrubLostMs {
                    AppLog.shared.add("영상 속 시간이 이어지지 않아 위치로만 찾습니다.")
                    clockIsUseless = true
                } else {
                    map.add(position: Double(start) / size, ms: ms)
                    self.map = map
                }
            }
            let scene = try scene(start, frame, clockIsUseless ? wish.targetMs : ms)
            // VLC takes positions as Float, which is up to a few hundred bytes off in a large file. Landing a
            // little too late would mean waiting for the next key frame.
            let margin = size / 8_388_608 + 400
            return ScrubReader.Picture(
                image: scene.image, targetMs: wish.targetMs, ms: clockIsUseless ? wish.targetMs : scene.ms,
                position: max(0, Double(start) - margin) / size)
        }
    }

    /// The nearest key frame in the list of an MP4 or MKV file.
    private func listedPicture(for wish: Wish, _ format: FrameIndex.Format) throws -> ScrubReader.Picture {
        // Read past the chunks: the list would push the pictures out of them.
        let index = try self.index ?? FrameIndex.read(format, size: file.size) { try file.read(at: $0, count: $1) }
        self.index = index
        let number = index.nearest(to: wish.targetMs)
        let frame = index.keyFrames[number]
        if let known = scenes.value(UInt64(number)) {
            return ScrubReader.Picture(image: known.image, targetMs: wish.targetMs, ms: known.ms)
        }
        let pixels = try decoder.picture(try index.data(of: frame, bytes), index.setup.codec)
        let turns: [UIImage.Orientation] = [.up, .right, .down, .left]
        let scene = Scene(image: UIImage(cgImage: pixels, scale: 1, orientation: turns[index.quarterTurns]), ms: frame.ms)
        scenes.put(scene, size: pixels.bytesPerRow * pixels.height, for: UInt64(number))
        return ScrubReader.Picture(image: scene.image, targetMs: wish.targetMs, ms: scene.ms)
    }

    /// Any part of the file, by way of the chunks kept.
    private func bytes(at offset: UInt64, count: Int) throws -> [UInt8] {
        guard offset < file.size else { return [] }
        let size = UInt64(AppConfig.scrubChunk)
        let end = offset + min(UInt64(count), file.size - offset)
        var found: [UInt8] = []
        found.reserveCapacity(Int(end - offset))
        var place = offset
        while place < end {
            let chunk = try self.chunk(place / size)
            let from = Int(place % size)
            let part = min(chunk.count - from, Int(end - place))
            guard part > 0 else { break }
            found += chunk[from..<(from + part)]
            place += UInt64(part)
        }
        return found
    }

    private func scene(_ start: UInt64, _ frame: TransportStream.KeyFrame, _ ms: Int32) throws -> Scene {
        if let known = scenes.value(start) { return known }
        guard let program else { throw Failure(reason: "모르는 영상 형식", isFinal: true) }
        let pixels = try decoder.picture(frame.data, program.codec)
        let scene = Scene(image: UIImage(cgImage: pixels), ms: ms)
        scenes.put(scene, size: pixels.bytesPerRow * pixels.height, for: start)
        return scene
    }

    /// The next one from there on, or near the end of the file the last ones before.
    private func keyFrame(near offset: UInt64) throws -> (start: UInt64, frame: TransportStream.KeyFrame) {
        if let found = try keyFrame(from: min(offset, file.size - 1)) { return found }
        let reach = UInt64(AppConfig.scrubReach)
        if offset > reach, let found = try keyFrame(from: min(offset, file.size) - reach) { return found }
        throw Failure(reason: "키프레임이 없음")
    }

    private func keyFrame(from offset: UInt64) throws -> (start: UInt64, frame: TransportStream.KeyFrame)? {
        guard let program else { return nil }
        let chunk = UInt64(AppConfig.scrubChunk)
        var index = offset / chunk
        let base = index * chunk
        var from = Int(offset - base)
        var window = try self.chunk(index)
        while true {
            let isAtEnd = base + UInt64(window.count) >= file.size
            switch TransportStream.keyFrame(in: window, from: from, of: program, isAtEnd: isAtEnd) {
            case .found(let frame): return (base + UInt64(frame.start), frame)
            case .needsMore(let next):
                guard !isAtEnd, window.count < AppConfig.scrubReach else { return nil }
                from = next
                index += 1
                window += try self.chunk(index)
            }
        }
    }

    private func chunk(_ index: UInt64) throws -> [UInt8] {
        if let known = chunks.value(index) { return known }
        let bytes = try file.read(at: index * UInt64(AppConfig.scrubChunk), count: AppConfig.scrubChunk)
        chunks.put(bytes, size: bytes.count, for: index)
        return bytes
    }

    /// The finger most likely goes on as before. Stops at once for a new wish.
    private func readAhead(of targetMs: Int32) throws {
        guard let last = lastTargetMs, last != targetMs else { return }
        if let index {
            let here = index.nearest(to: targetMs)
            for step in 1...AppConfig.scrubAhead {
                let next = targetMs > last ? here + step : here - step
                guard !wishes.hasNext, index.keyFrames.indices.contains(next) else { return }
                if !scenes.contains(UInt64(next)) { _ = try index.data(of: index.keyFrames[next], bytes) }
            }
            return
        }
        guard let map else { return }
        let chunk = UInt64(AppConfig.scrubChunk)
        let here = UInt64(map.position(forMs: targetMs) * Double(file.size)) / chunk
        for step in 1...UInt64(AppConfig.scrubAhead) {
            guard !wishes.hasNext else { return }
            let index = targetMs > last ? here + step : here &- step
            // Before the beginning it wraps around to a huge number.
            guard index <= file.size / chunk, index * chunk < file.size else { return }
            if !chunks.contains(index) { _ = try self.chunk(index) }
        }
    }
}
