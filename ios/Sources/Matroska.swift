import Foundation

/// The list of key frames in a Matroska file (MKV).
enum Matroska {
    private enum ID {
        static let head: UInt64 = 0x1A45_DFA3, segment: UInt64 = 0x1853_8067
        static let seekHead: UInt64 = 0x114D_9B74, seek: UInt64 = 0x4DBB
        static let seekID: UInt64 = 0x53AB, seekPosition: UInt64 = 0x53AC
        static let info: UInt64 = 0x1549_A966, timeScale: UInt64 = 0x2AD7B1
        static let tracks: UInt64 = 0x1654_AE6B, track: UInt64 = 0xAE
        static let trackNumber: UInt64 = 0xD7, trackType: UInt64 = 0x83, codec: UInt64 = 0x86, codecSetup: UInt64 = 0x63A2
        static let encodings: UInt64 = 0x6D80, encoding: UInt64 = 0x6240, encryption: UInt64 = 0x5035
        static let compression: UInt64 = 0x5034, algorithm: UInt64 = 0x4254, settings: UInt64 = 0x4255
        static let cues: UInt64 = 0x1C53_BB6B, cue: UInt64 = 0xBB, cueTime: UInt64 = 0xB3, cuePlaces: UInt64 = 0xB7
        static let cueTrack: UInt64 = 0xF7, cueCluster: UInt64 = 0xF1, cueOffset: UInt64 = 0xF0
        static let cluster: UInt64 = 0x1F43_B675, clusterTime: UInt64 = 0xE7
        static let simpleBlock: UInt64 = 0xA3, blockGroup: UInt64 = 0xA0, block: UInt64 = 0xA1
    }

    private struct Head {
        let id: UInt64
        /// Where the content begins.
        let body: UInt64
        /// nil when the file does not say.
        let size: UInt64?
    }

    static func index(size: UInt64, _ read: Reading) throws -> FrameIndex {
        let first = try head(at: 0, read)
        guard first.id == ID.head, let headSize = first.size, headSize < size else {
            throw FrameIndex.Failure(reason: "MKV가 아님")
        }
        let segment = try head(at: first.body + headSize, read)
        guard segment.id == ID.segment else { throw FrameIndex.Failure(reason: "MKV 내용이 없음") }
        let places = try parts(of: segment, size: size, read)

        func part(_ id: UInt64) throws -> ArraySlice<UInt8>? {
            guard let place = places[id], place < size else { return nil }
            let head = try Self.head(at: place, read)
            guard head.id == id, let length = head.size else { return nil }
            guard length <= UInt64(AppConfig.scrubIndexLimit) else { throw FrameIndex.Failure(reason: "너무 큰 목록") }
            return try read(head.body, Int(length))[...]
        }

        guard let tracks = try part(ID.tracks) else { throw FrameIndex.Failure(reason: "MKV 트랙이 없음") }
        guard let cues = try part(ID.cues) else { throw FrameIndex.Failure(reason: "MKV에 키프레임 목록이 없음") }
        let scale = try part(ID.info).flatMap { try number(ID.timeScale, in: $0) } ?? 1_000_000
        for track in try children(tracks) where track.id == ID.track {
            guard let video = try Self.video(track.body) else { continue }
            var index = FrameIndex(
                setup: video.setup,
                keyFrames: try keyFrames(
                    cues, track: video.number, segment: segment.body, nanoseconds: Double(scale), read))
            index.track = video.number
            index.leftOut = video.leftOut
            return index
        }
        throw FrameIndex.Failure(reason: "풀 수 있는 영상이 없음")
    }

    /// Where the lists are. The first part names the others, which can be at the very end of the file.
    private static func parts(of segment: Head, size: UInt64, _ read: Reading) throws -> [UInt64: UInt64] {
        var places: [UInt64: UInt64] = [:]
        var place = segment.body
        for _ in 0..<AppConfig.scrubPartsLimit where place < size {
            let head = try Self.head(at: place, read)
            if head.id == ID.cluster { break }
            places[head.id] = place
            guard let length = head.size, length <= size else { break }
            if head.id == ID.seekHead, length <= UInt64(AppConfig.scrubIndexLimit) {
                for entry in try children(try read(head.body, Int(length))[...]) where entry.id == ID.seek {
                    guard let id = try number(ID.seekID, in: entry.body), places[id] == nil,
                          let offset = try number(ID.seekPosition, in: entry.body), offset < size else { continue }
                    places[id] = segment.body + offset
                }
            }
            if [ID.info, ID.tracks, ID.cues].allSatisfy({ places[$0] != nil }) { break }
            place = head.body + length
        }
        return places
    }

    private static func video(
        _ track: ArraySlice<UInt8>
    ) throws -> (number: UInt64, setup: FrameIndex.Setup, leftOut: [UInt8])? {
        let parts = try children(track)
        func body(_ id: UInt64) -> ArraySlice<UInt8>? { parts.first { $0.id == id }?.body }
        guard try number(ID.trackType, in: track) == 1, let number = try Self.number(ID.trackNumber, in: track),
              let codec = body(ID.codec), let record = body(ID.codecSetup) else { return nil }
        let setup: FrameIndex.Setup
        switch String(decoding: codec.prefix { $0 != 0 }, as: UTF8.self) {
        case "V_MPEG4/ISO/AVC": setup = try FrameIndex.Setup(avc: record)
        case "V_MPEGH/ISO/HEVC": setup = try FrameIndex.Setup(hevc: record)
        default: return nil
        }
        var leftOut: [UInt8] = []
        for encoding in try body(ID.encodings).map(children) ?? [] where encoding.id == ID.encoding {
            let details = try children(encoding.body)
            guard !details.contains(where: { $0.id == ID.encryption }) else { return nil }
            guard let compression = details.first(where: { $0.id == ID.compression })?.body else { continue }
            // 3: the bytes all pictures begin with are left out. The others are real compression.
            guard try self.number(ID.algorithm, in: compression) == 3 else { return nil }
            leftOut = try children(compression).first { $0.id == ID.settings }.map { Array($0.body) } ?? []
        }
        return (number, setup, leftOut)
    }

    private static func keyFrames(
        _ cues: ArraySlice<UInt8>, track: UInt64, segment: UInt64, nanoseconds: Double, _ read: Reading
    ) throws -> [FrameIndex.KeyFrame] {
        var found: [(time: Int64, cluster: UInt64, offset: UInt64?)] = []
        for cue in try children(cues) where cue.id == ID.cue {
            guard let time = try number(ID.cueTime, in: cue.body) else { continue }
            for place in try children(cue.body) where place.id == ID.cuePlaces {
                guard try number(ID.cueTrack, in: place.body) == track,
                      let cluster = try number(ID.cueCluster, in: place.body) else { continue }
                found.append((Int64(clamping: time), segment &+ cluster, try number(ID.cueOffset, in: place.body)))
                break
            }
        }
        guard let first = found.map(\.cluster).min() else { return [] }
        // For VLC the film begins with the time of the first cluster.
        let beginning = try clusterTime(first, read)
        return found.map { cue in
            FrameIndex.KeyFrame(
                ms: FrameIndex.roundedUp((Double(cue.time) - Double(beginning)) * nanoseconds / 1_000_000),
                place: .block(cluster: cue.cluster, offset: cue.offset, time: cue.time))
        }
    }

    // MARK: Blocks

    /// Stated right at the beginning of a cluster, behind a checksum at most.
    private static func clusterTime(_ cluster: UInt64, _ read: Reading) throws -> Int64 {
        let start = try head(at: cluster, read)
        guard start.id == ID.cluster else { throw FrameIndex.Failure(reason: "MKV 묶음이 없음") }
        var place = start.body
        for _ in 0..<4 {
            let next = try head(at: place, read)
            guard let size = next.size, size <= 64 else { break }
            if next.id == ID.clusterTime { return Int64(clamping: try value(try read(next.body, Int(size))[...])) }
            place = next.body + size
        }
        return 0
    }

    /// The bytes of one picture.
    static func block(cluster: UInt64, offset: UInt64?, time: Int64, track: UInt64, _ read: Reading) throws -> [UInt8] {
        let start = try head(at: cluster, read)
        guard start.id == ID.cluster else { throw FrameIndex.Failure(reason: "MKV 묶음이 없음", isFinal: false) }
        if let offset { return try content(of: try head(at: start.body &+ offset, read), track, read) }
        var clusterTime: Int64 = 0
        var place = start.body
        let end = start.body &+ min(start.size ?? .max, UInt64(AppConfig.scrubReach))
        while place < end {
            let next = try head(at: place, read)
            switch next.id {
            case ID.clusterTime:
                clusterTime = Int64(clamping: try value(try read(next.body, Int(clamping: min(next.size ?? 0, 8)))[...]))
            case ID.simpleBlock, ID.blockGroup:
                // The block comes first inside of its group.
                let inner = next.id == ID.blockGroup ? try head(at: next.body, read).body : next.body
                var bytes = ByteReader(try read(inner, 12)[...])
                let isWanted = try length(&bytes) == track
                let delay = Int64(Int16(truncatingIfNeeded: try bytes.number(2)))
                if isWanted, clusterTime &+ delay == time { return try content(of: next, track, read) }
            default: break
            }
            guard let size = next.size, size <= UInt64(AppConfig.scrubReach) else { break }
            place = next.body + size
        }
        throw FrameIndex.Failure(reason: "MKV 그림이 없음", isFinal: false)
    }

    private static func content(of head: Head, _ track: UInt64, _ read: Reading) throws -> [UInt8] {
        guard let size = head.size, size <= UInt64(AppConfig.scrubFrameLimit) else {
            throw FrameIndex.Failure(reason: "너무 큰 그림", isFinal: false)
        }
        var bytes = try read(head.body, Int(size))[...]
        if head.id == ID.blockGroup, let block = try children(bytes).first(where: { $0.id == ID.block }) { bytes = block.body }
        var block = ByteReader(bytes)
        guard try length(&block) == track else { throw FrameIndex.Failure(reason: "MKV 다른 트랙", isFinal: false) }
        try block.skip(2)
        // Several pictures in one block: never done with video.
        guard try block.number(1) & 0x06 == 0 else { throw FrameIndex.Failure(reason: "MKV 묶인 그림", isFinal: false) }
        return try block.bytes(block.left)
    }

    // MARK: Elements

    private static func head(at place: UInt64, _ read: Reading) throws -> Head {
        let bytes = try read(place, 12)
        var rest = ByteReader(bytes[...])
        let id = try number(&rest, keepsMark: true) ?? 0
        let size = try length(&rest)
        return Head(id: id, body: place + UInt64(bytes.count - rest.left), size: size)
    }

    private static func children(_ bytes: ArraySlice<UInt8>) throws -> [(id: UInt64, body: ArraySlice<UInt8>)] {
        var found: [(id: UInt64, body: ArraySlice<UInt8>)] = []
        var rest = ByteReader(bytes)
        while !rest.isAtEnd {
            let id = try number(&rest, keepsMark: true) ?? 0
            let size = try length(&rest).map { Int(clamping: $0) } ?? rest.left
            found.append((id, try rest.slice(size)))
        }
        return found
    }

    private static func number(_ id: UInt64, in bytes: ArraySlice<UInt8>) throws -> UInt64? {
        try children(bytes).first { $0.id == id }.map { try value($0.body) }
    }

    private static func value(_ bytes: ArraySlice<UInt8>) throws -> UInt64 {
        var reader = ByteReader(bytes)
        return try reader.wide(min(8, bytes.count))
    }

    /// nil when it is unknown.
    private static func length(_ rest: inout ByteReader) throws -> UInt64? { try number(&rest, keepsMark: false) }

    /// The zeros in front of the first 1 tell how many bytes follow.
    private static func number(_ rest: inout ByteReader, keepsMark: Bool) throws -> UInt64? {
        let first = try rest.number(1)
        let more = UInt8(first).leadingZeroBitCount
        guard more < 8 else { throw FrameIndex.Failure(reason: "깨진 MKV") }
        let tail = try rest.wide(more)
        if keepsMark { return UInt64(first) << (8 * UInt64(more)) | tail }
        let value = UInt64(first & (0x7F >> more)) << (8 * UInt64(more)) | tail
        return value == (1 << (7 * UInt64(more + 1))) - 1 ? nil : value
    }
}
