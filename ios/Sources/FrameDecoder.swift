import CoreMedia
import VideoToolbox

/// Decodes single pictures. Only for one queue.
final class FrameDecoder {
    struct Failure: Error {
        let step: String
        let code: OSStatus
    }

    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var sets: [[UInt8]] = []

    deinit { close() }

    func close() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        sets = []
    }

    /// `data` has start codes. A picture without parameter sets of its own needs those of an earlier one.
    func picture(_ data: [UInt8], _ codec: VideoCodec) throws -> CGImage {
        if let next = ElementaryStream.parameterSets(data, codec), next != sets { try prepare(next, codec) }
        guard let session, let format else { throw Failure(step: "매개변수 없음", code: 0) }
        let sample = try Self.buffer(ElementaryStream.sample(data, codec), format)
        var status: OSStatus = noErr
        var image: CGImage?
        let sent = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sample, flags: [], infoFlagsOut: nil
        ) { result, _, pixels, _, _ in
            status = result
            guard result == noErr, let pixels else { return }
            status = VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        if let image { return image }
        // The system takes the decoder away while the app is not on the screen.
        close()
        throw Failure(step: "디코딩", code: sent == noErr ? status : sent)
    }

    private func prepare(_ next: [[UInt8]], _ codec: VideoCodec) throws {
        close()
        let format = try Self.format(next, codec)
        let size = CMVideoFormatDescriptionGetDimensions(format)
        guard size.width > 0, size.height > 0 else { throw Failure(step: "크기", code: 0) }
        let scale = min(1, Double(AppConfig.scrubPictureWidth) / Double(max(size.width, size.height)))
        func even(_ length: Int32) -> Int { max(2, Int(Double(length) * scale / 2) * 2) }
        let wanted: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: even(size.width),
            kCVPixelBufferHeightKey: even(size.height),
        ]
        var created: VTDecompressionSession?
        let made = VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: wanted as CFDictionary, outputCallback: nil, decompressionSessionOut: &created)
        guard let session = created else { throw Failure(step: "디코더", code: made) }
        self.session = session
        self.format = format
        sets = next
    }

    static func format(_ sets: [[UInt8]], _ codec: VideoCodec) throws -> CMVideoFormatDescription {
        var created: CMFormatDescription?
        // One piece of memory for all, so that the pointers stay valid together.
        let all = sets.flatMap { $0 }
        let sizes = sets.map(\.count)
        let made: OSStatus = all.withUnsafeBufferPointer { bytes in
            guard let begin = bytes.baseAddress else { return -1 }
            var pointers: [UnsafePointer<UInt8>] = []
            var place = 0
            for size in sizes {
                pointers.append(begin + place)
                place += size
            }
            switch codec {
            case .h264:
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &created)
            case .hevc:
                return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &created)
            }
        }
        guard let format = created else { throw Failure(step: "형식", code: made) }
        return format
    }

    static func buffer(_ sample: [UInt8], _ format: CMVideoFormatDescription) throws -> CMSampleBuffer {
        guard !sample.isEmpty else { throw Failure(step: "빈 그림", code: 0) }
        var memory: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: sample.count, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: sample.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &memory)
        guard status == noErr, let block = memory else { throw Failure(step: "메모리", code: status) }
        status = sample.withUnsafeBytes { bytes in
            guard let begin = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: begin, blockBuffer: block, offsetIntoDestination: 0, dataLength: sample.count)
        }
        guard status == noErr else { throw Failure(step: "복사", code: status) }
        var created: CMSampleBuffer?
        var size = sample.count
        status = CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
            sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &created)
        guard status == noErr, let buffer = created else { throw Failure(step: "묶기", code: status) }
        return buffer
    }
}

/// Decodes pictures that build on each other.
enum FrameRun {
    private final class Results {
        private let lock = NSLock()
        private var pictures: [Int64: CVPixelBuffer] = [:]

        func put(_ picture: CVPixelBuffer, _ ticks: Int64) {
            lock.lock()
            defer { lock.unlock() }
            pictures[ticks] = picture
        }

        var all: [Int64: CVPixelBuffer] {
            lock.lock()
            defer { lock.unlock() }
            return pictures
        }
    }

    /// Hands back the wanted ones, by their time; fewer when some cannot be decoded. The first frame is a key
    /// frame. Without a size the pictures keep their own.
    static func decode(
        _ frames: ArraySlice<FrameStrip.Frame>, _ codec: VideoCodec, wanted: Set<Int64>, size: CGSize? = nil
    ) throws -> [Int64: CVPixelBuffer] {
        guard let sets = frames.lazy.compactMap({ ElementaryStream.parameterSets($0.data, codec) }).first else {
            throw FrameDecoder.Failure(step: "매개변수 없음", code: 0)
        }
        let format = try FrameDecoder.format(sets, codec)
        var attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ]
        if let size {
            attributes[kCVPixelBufferWidthKey] = Int(size.width)
            attributes[kCVPixelBufferHeightKey] = Int(size.height)
        }
        var created: VTDecompressionSession?
        let made = VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: attributes as CFDictionary, outputCallback: nil, decompressionSessionOut: &created)
        // A new one for every run: pictures from elsewhere must not serve as a base.
        guard let session = created else { throw FrameDecoder.Failure(step: "디코더", code: made) }
        defer { VTDecompressionSessionInvalidate(session) }
        let results = Results()
        for frame in frames {
            let sample = ElementaryStream.sample(frame.data, codec)
            guard !sample.isEmpty else { continue }
            let isWanted = wanted.contains(frame.ticks)
            var flags: VTDecodeFrameFlags = [._EnableAsynchronousDecompression]
            if !isWanted { flags.insert(._DoNotOutputFrame) }
            let ticks = frame.ticks
            let sent = VTDecompressionSessionDecodeFrame(
                session, sampleBuffer: try FrameDecoder.buffer(sample, format), flags: flags, infoFlagsOut: nil
            ) { status, _, pixels, _, _ in
                if status == noErr, isWanted, let pixels { results.put(pixels, ticks) }
            }
            // The system takes the decoder away while the app is not on the screen.
            if sent == kVTInvalidSessionErr { throw FrameDecoder.Failure(step: "디코딩", code: sent) }
        }
        VTDecompressionSessionFinishDelayedFrames(session)
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return results.all
    }

    static func picture(_ pixels: CVPixelBuffer) throws -> CGImage {
        var image: CGImage?
        let status = VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        guard let image else { throw FrameDecoder.Failure(step: "그림", code: status) }
        return image
    }
}

extension PictureMatch {
    static var size: CGSize { CGSize(width: width, height: height) }

    static func grey(_ picture: CGImage) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height)
        let isDrawn = bytes.withUnsafeMutableBytes { memory in
            guard let context = CGContext(
                data: memory.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(picture, in: CGRect(origin: .zero, size: size))
            return true
        }
        return isDrawn ? bytes : nil
    }

    /// Of a picture that was decoded in this size.
    static func grey(_ pixels: CVPixelBuffer) -> [UInt8]? {
        guard CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let memory = CVPixelBufferGetBaseAddressOfPlane(pixels, 0),
              CVPixelBufferGetWidthOfPlane(pixels, 0) == width, CVPixelBufferGetHeightOfPlane(pixels, 0) == height
        else { return nil }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        return (0..<height).flatMap { UnsafeRawBufferPointer(start: memory + $0 * stride, count: width) }
    }
}
