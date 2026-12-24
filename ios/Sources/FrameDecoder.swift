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

    private static func format(_ sets: [[UInt8]], _ codec: VideoCodec) throws -> CMVideoFormatDescription {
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

    private static func buffer(_ sample: [UInt8], _ format: CMVideoFormatDescription) throws -> CMSampleBuffer {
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
