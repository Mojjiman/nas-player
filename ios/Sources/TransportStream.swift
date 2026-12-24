import Foundation

enum VideoCodec { case h264, hevc }

/// The little of MPEG-TS that is needed to find single pictures in the middle of a recording.
enum TransportStream {
    struct Program: Equatable {
        let videoPID: Int
        /// Which packets carry the clock of the stream.
        let clockPID: Int
        let codec: VideoCodec
    }

    struct KeyFrame {
        /// Of its first packet, in the bytes searched.
        let start: Int
        /// In ticks of 1/90000 s, 33 bits long.
        let pts: Int64
        /// With start codes.
        let data: [UInt8]
    }

    enum Search {
        case found(KeyFrame)
        /// Nothing complete yet: go on from this byte once there are more.
        case needsMore(from: Int)
    }

    private static let syncByte: UInt8 = 0x47
    private static let packetSize = 188
    /// Cameras put four more bytes before each packet.
    private static let strides = [188, 192]
    /// Enough of a picture to see of what kind it is.
    private static let packetsForKind = 24

    private struct Packet {
        let pid: Int
        let isUnitStart: Bool
        let payload: Range<Int>
    }

    /// Where packets begin from `from` on, and how far apart they are.
    static func layout(_ bytes: [UInt8], from: Int = 0) -> (start: Int, stride: Int)? {
        for start in from..<max(from, min(bytes.count, from + (strides.max() ?? 0))) where bytes[start] == syncByte {
            for stride in strides {
                let places = (1...4).map { start + $0 * stride }
                if places.allSatisfy({ $0 < bytes.count && bytes[$0] == syncByte }) { return (start, stride) }
            }
        }
        return nil
    }

    /// Calls `body` with the place of each whole packet, until it returns false.
    private static func forEachPlace(_ bytes: [UInt8], from: Int, _ body: (Int) -> Bool) {
        guard var (place, stride) = layout(bytes, from: from) else { return }
        while place + packetSize <= bytes.count {
            guard bytes[place] == syncByte else {
                // Damaged: look for the next packets.
                guard let next = layout(bytes, from: place + 1) else { return }
                (place, stride) = next
                continue
            }
            guard body(place) else { return }
            place += stride
        }
    }

    private static func forEachPacket(_ bytes: [UInt8], from: Int, _ body: (Int, Packet) -> Bool) {
        forEachPlace(bytes, from: from) { place in
            guard let packet = readPacket(bytes, at: place) else { return true }
            return body(place, packet)
        }
    }

    /// nil for packets without a readable payload.
    private static func readPacket(_ bytes: [UInt8], at place: Int) -> Packet? {
        let flags = bytes[place + 3]
        let isScrambled = flags & 0xC0 != 0, hasExtra = flags & 0x20 != 0, hasPayload = flags & 0x10 != 0
        guard hasPayload, !isScrambled, bytes[place + 1] & 0x80 == 0 else { return nil }
        let begin = place + 4 + (hasExtra ? 1 + Int(bytes[place + 4]) : 0)
        let end = place + packetSize
        guard begin < end else { return nil }
        return Packet(
            pid: Int(bytes[place + 1] & 0x1F) << 8 | Int(bytes[place + 2]),
            isUnitStart: bytes[place + 1] & 0x40 != 0, payload: begin..<end)
    }

    // MARK: Program

    /// The first video that can be decoded here.
    static func program(in bytes: [UInt8]) -> Program? {
        var tablePIDs: Set<Int> = [0]
        var sections: [Int: [UInt8]] = [:]
        var found: Program?
        forEachPacket(bytes, from: 0) { _, packet in
            guard tablePIDs.contains(packet.pid) else { return true }
            var part = bytes[packet.payload]
            if packet.isUnitStart {
                // A pointer says where the new section begins.
                part = part.dropFirst(1 + Int(part.first ?? 0))
                sections[packet.pid] = Array(part)
            } else {
                sections[packet.pid]?.append(contentsOf: part)
            }
            guard let section = sections[packet.pid], section.count >= 3 else { return true }
            let length = 3 + (Int(section[1] & 0x0F) << 8 | Int(section[2]))
            guard section.count >= length, length >= 12 else { return true }
            sections[packet.pid] = nil
            // Without the checksum at the end.
            let body = Array(section[..<(length - 4)])
            if packet.pid == 0, body[0] == 0 {
                tablePIDs.formUnion(programTables(in: body))
            } else if body[0] == 2 {
                found = video(in: body)
            }
            return found == nil
        }
        return found
    }

    private static func programTables(in section: [UInt8]) -> [Int] {
        stride(from: 8, through: section.count - 4, by: 4).compactMap { place in
            let number = Int(section[place]) << 8 | Int(section[place + 1])
            return number == 0 ? nil : Int(section[place + 2] & 0x1F) << 8 | Int(section[place + 3])
        }
    }

    private static func video(in section: [UInt8]) -> Program? {
        guard section.count >= 12 else { return nil }
        let clockPID = Int(section[8] & 0x1F) << 8 | Int(section[9])
        var place = 12 + (Int(section[10] & 0x0F) << 8 | Int(section[11]))
        while place + 5 <= section.count {
            let pid = Int(section[place + 1] & 0x1F) << 8 | Int(section[place + 2])
            switch section[place] {
            case 0x1B: return Program(videoPID: pid, clockPID: clockPID, codec: .h264)
            case 0x24: return Program(videoPID: pid, clockPID: clockPID, codec: .hevc)
            default: place += 5 + (Int(section[place + 3] & 0x0F) << 8 | Int(section[place + 4]))
            }
        }
        return nil
    }

    // MARK: Pictures

    /// The first picture from `from` on that can be decoded by itself. At the end of the file nothing
    /// follows that would show where the last picture ends.
    static func keyFrame(in bytes: [UInt8], from: Int, of program: Program, isAtEnd: Bool = false) -> Search {
        var unitStart: Int?
        var parts: [Range<Int>] = []
        var isKey: Bool?
        var found: KeyFrame?

        func finish() {
            guard let start = unitStart else { return }
            guard isKey ?? isKeyFrame(bytes, parts, program.codec) else { return }
            let unit = join(bytes, parts)
            guard let header = readHeader(of: unit), let pts = header.pts else { return }
            found = KeyFrame(start: start, pts: pts, data: Array(unit[header.length...]))
        }

        forEachPacket(bytes, from: from) { place, packet in
            guard packet.pid == program.videoPID else { return true }
            if packet.isUnitStart {
                finish()
                guard found == nil else { return false }
                unitStart = place
                parts = []
                isKey = nil
            }
            guard unitStart != nil, isKey != false else { return true }
            parts.append(packet.payload)
            if isKey == nil, parts.count == packetsForKind { isKey = isKeyFrame(bytes, parts, program.codec) }
            return true
        }
        if found == nil, isAtEnd { finish() }
        if let found { return .found(found) }
        // The last picture may only be cut off here; before the first one there is nothing worth keeping.
        return .needsMore(from: unitStart ?? from)
    }

    struct Picture {
        /// Of its first packet, in the bytes searched.
        let start: Int
        let pts: Int64
        let isKey: Bool
        var data: [UInt8]
    }

    /// Every whole picture from `from` on, and where the one begins that is cut off at the end of the bytes.
    static func pictures(
        in bytes: [UInt8], from: Int, of program: Program, isAtEnd: Bool = false
    ) -> (pictures: [Picture], rest: Int) {
        var found: [Picture] = []
        var unitStart: Int?
        var parts: [Range<Int>] = []

        func finish() {
            guard let start = unitStart else { return }
            let unit = join(bytes, parts)
            guard let header = readHeader(of: unit) else { return }
            let data = Array(unit[header.length...])
            if let pts = header.pts {
                found.append(Picture(
                    start: start, pts: pts, isKey: ElementaryStream.isKeyFrame(data, program.codec), data: data))
            } else if !found.isEmpty {
                // Without a time of its own it is the rest of the one before.
                found[found.count - 1].data += data
            }
        }

        forEachPacket(bytes, from: from) { place, packet in
            guard packet.pid == program.videoPID else { return true }
            if packet.isUnitStart {
                finish()
                unitStart = place
                parts = []
            }
            if unitStart != nil { parts.append(packet.payload) }
            return true
        }
        guard isAtEnd else { return (found, unitStart ?? from) }
        finish()
        return (found, bytes.count)
    }

    /// Where VLC starts to count: the first clock in the stream, or the first picture if there is none.
    static func beginning(of bytes: [UInt8], _ program: Program) -> Int64? {
        var clock: Int64?
        forEachPlace(bytes, from: 0) { place in
            let pid = Int(bytes[place + 1] & 0x1F) << 8 | Int(bytes[place + 2])
            let hasClock = bytes[place + 3] & 0x20 != 0 && bytes[place + 4] >= 7 && bytes[place + 5] & 0x10 != 0
            if pid == program.clockPID, hasClock {
                clock = Int64(bytes[place + 6]) << 25 | Int64(bytes[place + 7]) << 17 | Int64(bytes[place + 8]) << 9
                    | Int64(bytes[place + 9]) << 1 | Int64(bytes[place + 10] >> 7)
            }
            return clock == nil
        }
        return clock ?? firstPTS(in: bytes, of: program)
    }

    /// The time of the first video picture.
    private static func firstPTS(in bytes: [UInt8], of program: Program) -> Int64? {
        var pts: Int64?
        forEachPacket(bytes, from: 0) { _, packet in
            if packet.pid == program.videoPID, packet.isUnitStart {
                pts = readHeader(of: Array(bytes[packet.payload]))?.pts
            }
            return pts == nil
        }
        return pts
    }

    /// The length of a recording, from the latest picture in its last part. That part begins at `offset`.
    static func end(
        of tail: [UInt8], at offset: UInt64, size: UInt64, _ program: Program, _ clock: StreamClock
    ) -> TimeMap? {
        var last: (place: Int, ms: Int32)?
        forEachPacket(tail, from: 0) { place, packet in
            if packet.pid == program.videoPID, packet.isUnitStart,
               let pts = readHeader(of: Array(tail[packet.payload]))?.pts {
                // Pictures are not in the order of their times.
                let ms = clock.ms(pts)
                if ms > last?.ms ?? 0 { last = (place, ms) }
            }
            return true
        }
        guard let last, offset + UInt64(last.place) > 0 else { return nil }
        return TimeMap(position: Double(offset + UInt64(last.place)) / Double(size), ms: last.ms)
    }

    private static func join(_ bytes: [UInt8], _ parts: [Range<Int>]) -> [UInt8] {
        var all: [UInt8] = []
        all.reserveCapacity(parts.count * packetSize)
        parts.forEach { all.append(contentsOf: bytes[$0]) }
        return all
    }

    private static func isKeyFrame(_ bytes: [UInt8], _ parts: [Range<Int>], _ codec: VideoCodec) -> Bool {
        let unit = join(bytes, Array(parts.prefix(packetsForKind)))
        guard let header = readHeader(of: unit) else { return false }
        return ElementaryStream.isKeyFrame(Array(unit[header.length...]), codec)
    }

    private static func readHeader(of unit: [UInt8]) -> (length: Int, pts: Int64?)? {
        guard unit.count >= 9, unit[0] == 0, unit[1] == 0, unit[2] == 1 else { return nil }
        let length = 9 + Int(unit[8])
        guard unit.count > length else { return nil }
        guard unit[7] & 0x80 != 0, unit[8] >= 5 else { return (length, nil) }
        let pts = Int64(unit[9] >> 1 & 7) << 30 | Int64(unit[10]) << 22 | Int64(unit[11] >> 1) << 15
            | Int64(unit[12]) << 7 | Int64(unit[13] >> 1)
        return (length, pts)
    }
}

/// Turns the times in a stream into playing time.
struct StreamClock {
    /// In ticks, see `TransportStream.beginning`.
    let beginning: Int64
    /// The counter has 33 bits and starts again after about 26.5 hours, often in the middle of a recording.
    private static let round: Int64 = 1 << 33

    func ms(_ pts: Int64) -> Int32 { Self.ms(ofTicks: ticks(pts)) }

    /// Below zero before the beginning.
    func ticks(_ pts: Int64) -> Int64 {
        let ticks = (pts - beginning + Self.round) % Self.round
        // A little before the beginning, not a day after it.
        return ticks > Self.round / 2 ? ticks - Self.round : ticks
    }

    static func ms(ofTicks ticks: Int64) -> Int32 { Int32(max(0, ticks) / 90) }
}

/// H.264 and HEVC as they are inside of a transport stream: units behind start codes.
enum ElementaryStream {
    static func units(_ data: [UInt8]) -> [Range<Int>] {
        var starts: [(code: Int, unit: Int)] = []
        var place = 0
        data.withUnsafeBufferPointer { bytes in
            while place + 3 < bytes.count {
                if bytes[place + 2] > 1 {
                    place += 3
                } else if bytes[place] == 0, bytes[place + 1] == 0, bytes[place + 2] == 1 {
                    starts.append((place, place + 3))
                    place += 3
                } else {
                    place += 1
                }
            }
        }
        return starts.indices.map { index in
            let begin = starts[index].unit
            var end = index + 1 < starts.count ? starts[index + 1].code : data.count
            // Zeros between two units belong to neither.
            while end > begin, data[end - 1] == 0 { end -= 1 }
            return begin..<end
        }.filter { !$0.isEmpty }
    }

    private static func unitKind(_ byte: UInt8, _ codec: VideoCodec) -> UInt8 {
        codec == .h264 ? byte & 0x1F : byte >> 1 & 0x3F
    }

    static func isKeyFrame(_ data: [UInt8], _ codec: VideoCodec) -> Bool {
        // Recorders also start groups with pictures that are not marked as a new beginning.
        var isEntrance = false
        for unit in units(data) {
            let kind = unitKind(data[unit.lowerBound], codec)
            switch (codec, kind) {
            case (.hevc, 16...21), (.h264, 5): return true
            case (.hevc, 0...31): return false
            case (.h264, 7): isEntrance = true
            case (.h264, 6): isEntrance = isEntrance || isRecoveryPoint(data[unit])
            case (.h264, 1...4): return isEntrance && isIntra(data[unit])
            default: break
            }
        }
        return false
    }

    private static func isRecoveryPoint(_ unit: ArraySlice<UInt8>) -> Bool {
        var rest = unit.dropFirst()
        func number() -> Int {
            var sum = 0
            while let byte = rest.popFirst() {
                sum += Int(byte)
                if byte != 0xFF { break }
            }
            return sum
        }
        while rest.count > 2 {
            if number() == 6 { return true }
            let size = number()
            rest = rest.dropFirst(size)
        }
        return false
    }

    /// Whether a slice of H.264 needs no other picture.
    private static func isIntra(_ unit: ArraySlice<UInt8>) -> Bool {
        var bits = ArraySlice(unit.dropFirst().prefix(12).flatMap { byte in (0..<8).map { byte >> (7 - $0) & 1 } })
        func number() -> Int? {
            let zeros = bits.prefix { $0 == 0 }.count
            guard bits.count > 2 * zeros else { return nil }
            bits = bits.dropFirst(zeros)
            let value = bits.prefix(zeros + 1).reduce(0) { $0 << 1 | Int($1) }
            bits = bits.dropFirst(zeros + 1)
            return value - 1
        }
        guard number() != nil, let type = number() else { return false }
        return type % 5 == 2 || type % 5 == 4
    }

    /// What a decoder must know before the first picture, in the order it wants them.
    static func parameterSets(_ data: [UInt8], _ codec: VideoCodec) -> [[UInt8]]? {
        let kinds: [UInt8] = codec == .h264 ? [7, 8] : [32, 33, 34]
        var sets: [UInt8: [[UInt8]]] = [:]
        for unit in units(data) {
            let kind = unitKind(data[unit.lowerBound], codec)
            let set = Array(data[unit])
            if kinds.contains(kind), sets[kind]?.contains(set) != true { sets[kind, default: []].append(set) }
        }
        guard kinds.allSatisfy({ sets[$0] != nil }) else { return nil }
        return kinds.flatMap { sets[$0] ?? [] }
    }

    /// One picture with lengths of four bytes instead of start codes, without what is not a part of it.
    static func sample(_ data: [UInt8], _ codec: VideoCodec) -> [UInt8] {
        let delimiter: UInt8 = codec == .h264 ? 9 : 35
        let leftOut: Set<UInt8> = codec == .h264 ? [7, 8, 9, 10, 11, 12, 13] : [32, 33, 34, 35, 36, 37, 38]
        var sample: [UInt8] = []
        sample.reserveCapacity(data.count)
        for unit in units(data) {
            let kind = unitKind(data[unit.lowerBound], codec)
            // The next picture begins.
            if kind == delimiter, !sample.isEmpty { break }
            guard !leftOut.contains(kind) else { continue }
            let length = UInt32(unit.count)
            sample.append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: length >> (24 - 8 * $0)) })
            sample.append(contentsOf: data[unit])
        }
        return sample
    }
}
