import Foundation

/// Reads `count` bytes at a place in a file. Shorter only at the end of the file.
typealias Reading = (_ offset: UInt64, _ count: Int) throws -> [UInt8]

/// Where the key frames of an MP4 or Matroska file are. Such files carry a list of them.
struct FrameIndex {
    enum Format {
        case mp4, matroska

        init?(fileExtension: String) {
            switch fileExtension.lowercased() {
            case "mp4", "m4v", "mov": self = .mp4
            case "mkv", "webm": self = .matroska
            default: return nil
            }
        }
    }

    struct Failure: Error {
        let reason: String
        /// Trying again would end the same way.
        var isFinal = true
    }

    enum Place: Equatable {
        case bytes(at: UInt64, count: Int)
        /// Matroska names the cluster, and mostly how far behind its beginning the picture is.
        case block(cluster: UInt64, offset: UInt64?, time: Int64)
    }

    struct KeyFrame: Equatable {
        let ms: Int32
        let place: Place
    }

    /// What the decoder must know, from the head of the file.
    struct Setup {
        let codec: VideoCodec
        let parameterSets: [[UInt8]]
        /// How many bytes state the length of each unit of a picture.
        let lengthSize: Int
    }

    let setup: Setup
    /// Sorted by time.
    let keyFrames: [KeyFrame]
    /// How often the picture has to be turned clockwise by 90 degrees.
    var quarterTurns = 0
    /// Only for Matroska, which can leave out bytes that all pictures begin with.
    var track: UInt64 = 0
    var leftOut: [UInt8] = []

    static func read(_ format: Format, size: UInt64, _ read: Reading) throws -> FrameIndex {
        var index = try format == .mp4 ? MP4.index(size: size, read) : Matroska.index(size: size, read)
        guard !index.keyFrames.isEmpty else { throw Failure(reason: "키프레임 목록이 비어 있음") }
        index = FrameIndex(
            setup: index.setup, keyFrames: index.keyFrames.sorted { $0.ms < $1.ms }, quarterTurns: index.quarterTurns,
            track: index.track, leftOut: index.leftOut)
        return index
    }

    func nearest(to ms: Int32) -> Int {
        var low = 0, high = keyFrames.count
        while low < high {
            let middle = (low + high) / 2
            if keyFrames[middle].ms < ms { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return 0 }
        guard low < keyFrames.count else { return keyFrames.count - 1 }
        return Int(ms) - Int(keyFrames[low - 1].ms) <= Int(keyFrames[low].ms) - Int(ms) ? low - 1 : low
    }

    /// One picture with start codes and everything needed to decode it.
    func data(of frame: KeyFrame, _ read: Reading) throws -> [UInt8] {
        let raw: [UInt8]
        switch frame.place {
        case .bytes(let offset, let count):
            guard count <= AppConfig.scrubFrameLimit else { throw Failure(reason: "너무 큰 그림", isFinal: false) }
            raw = try read(offset, count)
            guard raw.count == count else { throw Failure(reason: "잘린 그림", isFinal: false) }
        case .block(let cluster, let offset, let time):
            raw = try leftOut + Matroska.block(cluster: cluster, offset: offset, time: time, track: track, read)
        }
        var data: [UInt8] = []
        data.reserveCapacity(raw.count + 256)
        var place = 0
        while place + setup.lengthSize <= raw.count {
            let length = raw[place..<(place + setup.lengthSize)].reduce(0) { $0 << 8 | Int($1) }
            place += setup.lengthSize
            guard length <= raw.count - place else { throw Failure(reason: "깨진 그림", isFinal: false) }
            data += [0, 0, 0, 1]
            data += raw[place..<(place + length)]
            place += length
        }
        guard ElementaryStream.parameterSets(data, setup.codec) == nil else { return data }
        return setup.parameterSets.flatMap { [0, 0, 0, 1] + $0 } + data
    }
}

extension FrameIndex.Setup {
    /// The "avcC" record, the same in both kinds of files.
    init(avc bytes: ArraySlice<UInt8>) throws {
        var record = ByteReader(bytes)
        try record.skip(4)
        lengthSize = try record.number(1) & 3 + 1
        var sets: [[UInt8]] = []
        for mask in [0x1F, 0xFF] {
            for _ in 0..<(try record.number(1) & mask) { sets.append(try record.bytes(try record.number(2))) }
        }
        codec = .h264
        parameterSets = sets
    }

    /// The "hvcC" record.
    init(hevc bytes: ArraySlice<UInt8>) throws {
        var record = ByteReader(bytes)
        try record.skip(21)
        lengthSize = try record.number(1) & 3 + 1
        var sets: [[UInt8]] = []
        for _ in 0..<(try record.number(1)) {
            try record.skip(1)
            for _ in 0..<(try record.number(2)) { sets.append(try record.bytes(try record.number(2))) }
        }
        codec = .hevc
        parameterSets = sets
    }
}

/// Goes through bytes from front to back and never beyond their end.
struct ByteReader {
    private var rest: ArraySlice<UInt8>

    init(_ bytes: ArraySlice<UInt8>) { rest = bytes }

    var isAtEnd: Bool { rest.isEmpty }
    var left: Int { rest.count }

    mutating func slice(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= rest.count else { throw FrameIndex.Failure(reason: "잘린 목록") }
        defer { rest = rest.dropFirst(count) }
        return rest.prefix(count)
    }

    mutating func bytes(_ count: Int) throws -> [UInt8] { Array(try slice(count)) }

    mutating func skip(_ count: Int) throws { _ = try slice(count) }

    /// Big-endian, up to eight bytes.
    mutating func wide(_ count: Int) throws -> UInt64 { try slice(count).reduce(0) { $0 << 8 | UInt64($1) } }

    /// For up to four bytes.
    mutating func number(_ count: Int) throws -> Int { Int(truncatingIfNeeded: try wide(count)) }

    mutating func signed32() throws -> Int64 { Int64(Int32(truncatingIfNeeded: try wide(4))) }

    mutating func text(_ count: Int) throws -> String { String(decoding: try slice(count), as: UTF8.self) }
}
