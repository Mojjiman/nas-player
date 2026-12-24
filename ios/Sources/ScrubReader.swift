import CoreVideo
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

    /// One single picture, after stepping through them.
    struct Step {
        let image: UIImage
        let ms: Int32
        let ticks: Int64
        /// The last place before it from which VLC can play.
        let key: SeekPlace
    }

    /// Lies over the video, which stays paused where it was.
    @Published private(set) var step: Step?
    /// Only recordings in MPEG-TS can be read picture by picture.
    @Published private(set) var canStep = false
    private var stepsWanted = 0
    private var isStepping = false
    /// Changes when the stepping is over, so that pictures arriving late are left out.
    private var stepRound = 0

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
            DispatchQueue.main.async {
                self?.isUsable = false
                self?.canStep = false
            }
        })
        isUsable = true
        canStep = format == nil
    }

    /// Opens the file and reads what is around the place being watched.
    func warmUp(map: TimeMap?, ms: Int32) {
        guard let map else { return }
        worker?.want(.init(targetMs: ms, map: map, drag: nil))
    }

    func begin(map: TimeMap?) {
        endSteps()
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
        endSteps()
        hangUp()
        worker = nil
        isUsable = false
        canStep = false
    }

    // MARK: Single pictures

    /// Goes on by some pictures, or back. `shot` is asked once, for what VLC shows at that moment.
    func step(by count: Int, fromMs ms: Int32, map: TimeMap?, shot: @escaping () async -> UIImage?) {
        guard canStep, let map else { return }
        stepsWanted = min(AppConfig.stepBacklog, max(-AppConfig.stepBacklog, stepsWanted + count))
        guard !isStepping else { return }
        isStepping = true
        let round = stepRound
        Task { @MainActor in
            let picture = step == nil ? await shot() : nil
            if round == stepRound { takeSteps(ms, map, picture?.cgImage.flatMap { PictureMatch.grey($0) }) }
        }
    }

    private func takeSteps(_ ms: Int32, _ map: TimeMap, _ shot: [UInt8]?) {
        let count = stepsWanted
        stepsWanted = 0
        guard count != 0, let worker else {
            isStepping = false
            return
        }
        let round = stepRound
        let request = ScrubWorker.StepRequest(count: count, ms: step?.ms ?? ms, ticks: step?.ticks, shot: shot, map: map)
        worker.step(request) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, round == self.stepRound else { return }
                switch result {
                case .success(let next):
                    if let next { self.step = next }
                    self.takeSteps(ms, map, nil)
                case .failure:
                    // The worker has said why. The buttons go away.
                    self.stepsWanted = 0
                    self.isStepping = false
                    self.canStep = false
                }
            }
        }
    }

    /// The video itself shows again.
    func endSteps() {
        guard step != nil || isStepping else { return }
        stepRound += 1
        step = nil
        stepsWanted = 0
        isStepping = false
        worker?.endSteps()
    }

    /// The last place before a time from which VLC can play. nil when it cannot be found.
    func findKey(beforeMs ms: Int32, map: TimeMap?, found: @escaping (SeekPlace?) -> Void) {
        guard canStep, let map, let worker else { return found(nil) }
        worker.findKey(beforeMs: ms, map: map) { place in DispatchQueue.main.async { found(place) } }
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

    struct StepRequest {
        let count: Int
        let ms: Int32
        /// Exactly the picture shown now; nil at the first step.
        let ticks: Int64?
        let shot: [UInt8]?
        let map: TimeMap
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
    /// Around the picture shown while stepping.
    private var strip: FrameStrip?
    private var unpacked: [Int64: CVPixelBuffer] = [:]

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
            self.dropStrip()
        }
    }

    func forget() {
        queue.async {
            self.dropStrip()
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
        let (reason, isHopeless) = Self.explain(error)
        let isFinal = isHopeless || failures >= AppConfig.scrubFailures
        AppLog.shared.add("키프레임을 읽지 못했습니다(\(reason))\(isFinal ? ". 작은 미리보기를 씁니다." : "")")
        guard isFinal else { return wishes.putBack(wish) }
        hasGivenUp = true
        file.close()
        decoder.close()
        gaveUp()
    }

    private static func explain(_ error: Error) -> (reason: String, isFinal: Bool) {
        switch error {
        case let error as Failure: return (error.reason, error.isFinal)
        case let error as FrameIndex.Failure: return (error.reason, error.isFinal)
        case let error as ShareFile.Failure: return ("NAS \(error.step) \(error.code)", false)
        case let error as FrameDecoder.Failure: return ("\(error.step) \(error.code)", false)
        default: return (error.localizedDescription, false)
        }
    }

    // MARK: Single pictures

    func step(_ request: StepRequest, _ done: @escaping (Result<ScrubReader.Step?, Error>) -> Void) {
        queue.async { done(self.trying("한 장씩 넘기지") { try self.stepped(request) }) }
    }

    func findKey(beforeMs ms: Int32, map: TimeMap, _ done: @escaping (SeekPlace?) -> Void) {
        queue.async {
            let result = self.trying("구간의 시작을 찾지") {
                self.place(of: try self.readStrip(around: ms, map).key(before: Int64(ms) * 90))
            }
            if case .success(let place) = result { done(place) } else { done(nil) }
        }
    }

    func endSteps() { queue.async { self.dropStrip() } }

    private func dropStrip() {
        strip = nil
        unpacked = [:]
    }

    /// Once more with a new connection: after a long pause the old one may be dead.
    private func trying<Value>(_ what: String, _ work: () throws -> Value) -> Result<Value, Error> {
        do {
            do { return .success(try work()) } catch is ShareFile.Failure { return .success(try work()) }
        } catch {
            AppLog.shared.add("\(what) 못했습니다(\(Self.explain(error).reason))")
            return .failure(error)
        }
    }

    /// nil when no picture is left in that direction.
    private func stepped(_ request: StepRequest) throws -> ScrubReader.Step? {
        var strip = try self.strip ?? readStrip(around: request.ms, request.map)
        let here = try request.ticks ?? match(request, strip)
        guard var place = strip.nearest(to: here) else { throw Failure(reason: "그림이 없음") }
        place += request.count
        if !strip.places.contains(place) {
            strip = try readStrip(around: StreamClock.ms(ofTicks: here), request.map)
            guard let again = strip.nearest(to: here) else { throw Failure(reason: "그림이 없음") }
            // At the beginning and the end of the file there may be fewer.
            place = min(max(again + request.count, strip.places.lowerBound), strip.places.upperBound - 1)
        }
        self.strip = strip
        let direction = request.count > 0 ? 1 : -1
        for _ in 0..<AppConfig.stepSkips where strip.places.contains(place) {
            let ticks = strip.ticks(at: place)
            if unpacked[ticks] == nil { try unpack(place, direction, strip) }
            if let pixels = unpacked[ticks], let key = self.place(of: strip.key(before: ticks)) {
                return ScrubReader.Step(
                    image: UIImage(cgImage: try FrameRun.picture(pixels)), ms: StreamClock.ms(ofTicks: ticks),
                    ticks: ticks, key: key)
            }
            place += direction
        }
        return nil
    }

    /// Unpacks a picture together with the next ones in that direction.
    private func unpack(_ place: Int, _ direction: Int, _ strip: FrameStrip) throws {
        guard let program else { return }
        let size = unpacked.values.first.map { CVPixelBufferGetDataSize($0) } ?? 0
        let range = AppConfig.stepPictures
        let ahead = size > 0 ? min(range.upperBound, max(range.lowerBound, AppConfig.stepMemory / size)) : range.lowerBound
        let before = direction > 0 ? AppConfig.stepBehind : ahead, behind = direction > 0 ? ahead : AppConfig.stepBehind
        let wanted = max(strip.places.lowerBound, place - before)...min(strip.places.upperBound - 1, place + behind)
        // First, so that not twice as many are kept.
        unpacked = [:]
        unpacked = try FrameRun.decode(
            strip.needed(for: wanted), program.codec, wanted: Set(wanted.map { strip.ticks(at: $0) }))
    }

    /// The picture that VLC shows.
    private func match(_ request: StepRequest, _ strip: FrameStrip) throws -> Int64 {
        let ticks = Int64(request.ms) * 90
        guard let nearest = strip.nearest(to: ticks) else { throw Failure(reason: "그림이 없음") }
        let close = strip.places.filter { abs(strip.ticks(at: $0) - ticks) <= Int64(AppConfig.stepLeastMs) * 90 }
        guard let program, let shot = request.shot, let first = close.first, let last = close.last else {
            return strip.ticks(at: nearest)
        }
        let startedAt = Date()
        let small = try FrameRun.decode(
            strip.needed(for: first...last), program.codec, wanted: Set(close.map { strip.ticks(at: $0) }),
            size: PictureMatch.size)
        let found = PictureMatch.best(for: shot, at: ticks, among: small.compactMapValues { PictureMatch.grey($0) })
        AppLog.shared.add(String(
            format: "한 장씩 넘기기: 그림 %d장에서 찾음, VLC 시간과 %+.2f초, %.2f초 걸림", small.count,
            Double((found ?? ticks) - ticks) / 90_000, Date().timeIntervalSince(startedAt)))
        return found ?? strip.ticks(at: nearest)
    }

    private func place(of key: FrameStrip.Frame?) -> SeekPlace? {
        key.map { SeekPlace(ms: StreamClock.ms(ofTicks: $0.ticks), position: position(ofByte: $0.start)) }
    }

    /// Reads the pictures around a time, from a key frame well before it on.
    private func readStrip(around ms: Int32, _ wished: TimeMap) throws -> FrameStrip {
        guard format == nil else { throw Failure(reason: "TS가 아님", isFinal: true) }
        try file.open()
        try prepare()
        guard let clock, !clockIsUseless else { throw Failure(reason: "시간이 이어지지 않음", isFinal: true) }
        let size = Double(file.size)
        var map = self.map ?? wished
        var early = AppConfig.stepReachMs
        for _ in 0..<AppConfig.stepTries {
            let from = max(0, ms - early)
            let (start, key) = try keyFrame(near: UInt64(map.position(forMs: from) * size))
            let found = clock.ms(key.pts)
            map.add(position: Double(start) / size, ms: found)
            let isEarly = found <= ms - AppConfig.stepLeastMs
            if isEarly || from == 0, ms - found <= AppConfig.stepFarthestMs {
                self.map = map
                return try readStrip(from: start, toMs: ms + AppConfig.stepReachMs, clock)
            }
            // Key frames far apart: look further back.
            if !isEarly { early *= 2 }
        }
        throw Failure(reason: "그 자리의 키프레임이 없음")
    }

    private func readStrip(from start: UInt64, toMs: Int32, _ clock: StreamClock) throws -> FrameStrip {
        guard let program else { throw Failure(reason: "모르는 영상 형식", isFinal: true) }
        let chunk = UInt64(AppConfig.scrubChunk)
        let end = Int64(toMs) * 90 + AppConfig.stepSettleTicks
        var index = start / chunk
        let base = index * chunk
        var window = try self.chunk(index)
        var from = Int(start - base)
        var frames: [FrameStrip.Frame] = []
        while true {
            let isAtEnd = base + UInt64(window.count) >= file.size
            let part = TransportStream.pictures(in: window, from: from, of: program, isAtEnd: isAtEnd)
            frames += part.pictures.map {
                FrameStrip.Frame(
                    ticks: clock.ticks($0.pts), start: base + UInt64($0.start), isKey: $0.isKey, data: $0.data)
            }
            from = part.rest
            let isEnough = frames.contains { $0.ticks >= end } || window.count >= AppConfig.stepReadLimit
            if isAtEnd || isEnough { return FrameStrip(frames, isAtEnd: isAtEnd) }
            index += 1
            window += try self.chunk(index)
        }
    }

    /// VLC takes positions as Float, which is up to a few hundred bytes off in a large file. Landing a little
    /// too late would mean waiting for the next key frame.
    private func position(ofByte start: UInt64) -> Double {
        let size = Double(file.size)
        return max(0, Double(start) - size / 8_388_608 - 400) / size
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
            return ScrubReader.Picture(
                image: scene.image, targetMs: wish.targetMs, ms: clockIsUseless ? wish.targetMs : scene.ms,
                position: position(ofByte: start))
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
