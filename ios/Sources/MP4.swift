import Foundation

/// The list of pictures in an MP4 or QuickTime file.
enum MP4 {
    private typealias Box = (kind: String, body: ArraySlice<UInt8>)

    static func index(size: UInt64, _ read: Reading) throws -> FrameIndex {
        var place: UInt64 = 0
        // The list is at the beginning, or behind all pictures at the end; between them are a few boxes at most.
        for _ in 0..<AppConfig.scrubPartsLimit where place < size {
            var head = ByteReader(try read(place, 16)[...])
            var length = try head.wide(4)
            let kind = try head.text(4)
            var headLength: UInt64 = 8
            if length == 1 {
                length = try head.wide(8)
                headLength = 16
            } else if length == 0 {
                length = size - place
            }
            guard length >= headLength, length <= size - place else { break }
            if kind == "moov" {
                guard length <= UInt64(AppConfig.scrubIndexLimit) else { throw FrameIndex.Failure(reason: "너무 큰 목록") }
                return try movie(try read(place + headLength, Int(length - headLength)))
            }
            place += length
        }
        throw FrameIndex.Failure(reason: "MP4 목록이 없음")
    }

    private static func boxes(_ bytes: ArraySlice<UInt8>) throws -> [Box] {
        var found: [Box] = []
        var rest = ByteReader(bytes)
        while rest.left >= 8 {
            var length = try rest.number(4)
            let kind = try rest.text(4)
            var headLength = 8
            if length == 1 {
                length = Int(clamping: try rest.wide(8))
                headLength = 16
            } else if length == 0 {
                length = rest.left + headLength
            }
            found.append((kind, try rest.slice(length - headLength)))
        }
        return found
    }

    /// The first box behind each name, one inside the other.
    private static func box(_ path: String..., in bytes: ArraySlice<UInt8>) throws -> ArraySlice<UInt8>? {
        var inside = bytes
        for kind in path {
            guard let next = try boxes(inside).first(where: { $0.kind == kind }) else { return nil }
            inside = next.body
        }
        return inside
    }

    private static func movie(_ bytes: [UInt8]) throws -> FrameIndex {
        let parts = try boxes(bytes[...])
        guard !parts.contains(where: { $0.kind == "mvex" }) else { throw FrameIndex.Failure(reason: "조각난 MP4") }
        guard let head = parts.first(where: { $0.kind == "mvhd" })?.body else {
            throw FrameIndex.Failure(reason: "MP4 머리말이 없음")
        }
        let movieScale = try timescale(head)
        for track in parts where track.kind == "trak" {
            guard let handler = try box("mdia", "hdlr", in: track.body),
                  handler.dropFirst(8).prefix(4).elementsEqual("vide".utf8),
                  let tables = try box("mdia", "minf", "stbl", in: track.body),
                  let mediaHead = try box("mdia", "mdhd", in: track.body),
                  let setup = try Self.setup(tables) else { continue }
            let mediaScale = try timescale(mediaHead)
            let shift = try shiftMs(track.body, movieScale, mediaScale)
            var index = FrameIndex(setup: setup, keyFrames: try keyFrames(tables, scale: mediaScale, shiftMs: shift))
            index.quarterTurns = try Self.quarterTurns(track.body)
            return index
        }
        throw FrameIndex.Failure(reason: "풀 수 있는 영상이 없음")
    }

    /// Of "mvhd" and "mdhd": ticks per second.
    private static func timescale(_ head: ArraySlice<UInt8>) throws -> Int64 {
        var head = ByteReader(head)
        let version = try head.number(1)
        try head.skip(version == 1 ? 19 : 11)
        let scale = Int64(try head.number(4))
        guard scale > 0 else { throw FrameIndex.Failure(reason: "시간 단위가 없음") }
        return scale
    }

    private static func setup(_ tables: ArraySlice<UInt8>) throws -> FrameIndex.Setup? {
        guard let descriptions = try box("stsd", in: tables), let entry = try boxes(descriptions.dropFirst(8)).first else {
            return nil
        }
        // Size, resolution and the like come before the boxes of a video entry.
        let details = entry.body.dropFirst(78)
        switch entry.kind {
        case "avc1", "avc3": return try box("avcC", in: details).map { try FrameIndex.Setup(avc: $0) }
        case "hvc1", "hev1": return try box("hvcC", in: details).map { try FrameIndex.Setup(hevc: $0) }
        default: return nil
        }
    }

    /// A track can begin later than the film, or in the middle of its own pictures.
    private static func shiftMs(_ track: ArraySlice<UInt8>, _ movieScale: Int64, _ mediaScale: Int64) throws -> Double {
        guard let edits = try box("edts", "elst", in: track) else { return 0 }
        var list = ByteReader(edits)
        let isWide = try list.number(1) == 1
        try list.skip(3)
        var shift = 0.0
        for _ in 0..<(try list.number(4)) {
            let duration = try list.wide(isWide ? 8 : 4)
            let begin = isWide ? Int64(bitPattern: try list.wide(8)) : try list.signed32()
            try list.skip(4)
            // -1 stands for a pause.
            guard begin < 0 else { return shift - Double(begin) * 1000 / Double(mediaScale) }
            shift += Double(duration) * 1000 / Double(movieScale)
        }
        return shift
    }

    /// Phones store upright videos lying on their side.
    private static func quarterTurns(_ track: ArraySlice<UInt8>) throws -> Int {
        guard let head = try box("tkhd", in: track) else { return 0 }
        var matrix = ByteReader(head)
        let version = try matrix.number(1)
        try matrix.skip(version == 1 ? 51 : 39)
        let a = try matrix.signed32(), b = try matrix.signed32()
        if abs(a) >= abs(b) { return a < 0 ? 2 : 0 }
        return b > 0 ? 1 : 3
    }

    // MARK: Tables

    /// A list of entries with the same number of 32-bit numbers each.
    private struct Table {
        private let bytes: ArraySlice<UInt8>
        private let columns: Int
        let count: Int

        /// `skipped` bytes are between the version and the number of entries.
        init(_ body: ArraySlice<UInt8>, columns: Int, skipped: Int = 0) throws {
            var head = ByteReader(body)
            try head.skip(4 + skipped)
            count = try head.number(4)
            self.columns = columns
            bytes = body.dropFirst(8 + skipped)
            guard count <= bytes.count / (4 * columns) else { throw FrameIndex.Failure(reason: "잘린 목록") }
        }

        subscript(row: Int, column: Int) -> Int {
            let place = bytes.startIndex + (row * columns + column) * 4
            return Int(bytes[place]) << 24 | Int(bytes[place + 1]) << 16 | Int(bytes[place + 2]) << 8 | Int(bytes[place + 3])
        }
    }

    /// Goes along a table that says "so many pictures with this value".
    private struct Runs {
        private let table: Table?
        private var row = -1
        private var left = 0
        private var value = 0

        init(_ table: Table?) { self.table = table }

        mutating func next() -> Int {
            guard let table else { return 0 }
            while left == 0, row + 1 < table.count {
                row += 1
                left = table[row, 0]
                value = table[row, 1]
            }
            if left > 0 { left -= 1 }
            return value
        }
    }

    private static func keyFrames(
        _ tables: ArraySlice<UInt8>, scale: Int64, shiftMs: Double
    ) throws -> [FrameIndex.KeyFrame] {
        guard let sizesBox = try box("stsz", in: tables), let timesBox = try box("stts", in: tables),
              let layoutBox = try box("stsc", in: tables) else { throw FrameIndex.Failure(reason: "MP4 표가 없음") }
        var sizeHead = ByteReader(sizesBox)
        try sizeHead.skip(4)
        // Compressed pictures never all have the same size.
        guard try sizeHead.number(4) == 0 else { throw FrameIndex.Failure(reason: "크기 목록이 없음") }
        let sizes = try Table(sizesBox, columns: 1, skipped: 4)
        // Without this table every picture is a key frame.
        let keys = try box("stss", in: tables).map { try Table($0, columns: 1) }
        let layout = try Table(layoutBox, columns: 3)
        let wideOffsets = try box("co64", in: tables).map { try Table($0, columns: 2) }
        let offsets = try box("stco", in: tables).map { try Table($0, columns: 1) }
        let chunkCount = wideOffsets?.count ?? offsets?.count ?? 0
        var steps = Runs(try Table(timesBox, columns: 2))
        // From the order of decoding to that of showing.
        var delays = Runs(try box("ctts", in: tables).map { try Table($0, columns: 2) })

        var found: [FrameIndex.KeyFrame] = []
        var nextKey = 0, chunk = 0, layoutRow = 0, leftInChunk = 0
        var offset: UInt64 = 0
        var time: Int64 = 0
        for sample in 0..<sizes.count {
            if let keys, nextKey == keys.count { break }
            if leftInChunk == 0 {
                guard chunk < chunkCount, layout.count > 0 else { throw FrameIndex.Failure(reason: "잘린 목록") }
                while layoutRow + 1 < layout.count, layout[layoutRow + 1, 0] <= chunk + 1 { layoutRow += 1 }
                leftInChunk = layout[layoutRow, 1]
                guard leftInChunk > 0 else { throw FrameIndex.Failure(reason: "깨진 목록") }
                if let wideOffsets {
                    offset = UInt64(wideOffsets[chunk, 0]) << 32 | UInt64(wideOffsets[chunk, 1])
                } else if let offsets {
                    offset = UInt64(offsets[chunk, 0])
                }
                chunk += 1
            }
            let size = sizes[sample, 0]
            let delay = Int64(Int32(truncatingIfNeeded: delays.next()))
            if keys.map({ $0[nextKey, 0] == sample + 1 }) ?? true {
                nextKey += 1
                let ms = Double(time + delay) * 1000 / Double(scale) + shiftMs
                found.append(.init(ms: FrameIndex.roundedUp(ms), place: .bytes(at: offset, count: size)))
            }
            offset &+= UInt64(size)
            leftInChunk -= 1
            time += Int64(steps.next())
        }
        return found
    }
}

extension FrameIndex {
    /// A jump to a time just before a key frame would begin with the one before it.
    static func roundedUp(_ ms: Double) -> Int32 { Int32(min(Double(Int32.max), max(0, (ms - 0.001).rounded(.up)))) }
}
