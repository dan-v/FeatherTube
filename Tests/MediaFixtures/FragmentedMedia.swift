import AVFoundation

/// One file as YouTube serves them: initialization, a `sidx` index, then fragments. Made on this Mac: nothing downloaded, nothing
/// in the repository.
public struct FragmentedMedia: Sendable {
    public let data: Data
    /// Where the media begins: the initialization and the index are ahead of it.
    public let indexEnd: Int
    public let duration: Double
    public var bitRate: Double { Double(data.count) * 8 / duration }

    public enum Failure: Error { case noBuffer, nothingWritten }

    /// A moving picture with some noise in it, so the encoder has to spend about the bits it's given.
    public static func video(width: Int, height: Int, seconds: Int, bitRate: Int, frameRate: Int = 30, segment: Double = 5) async throws -> FragmentedMedia {
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate, AVVideoExpectedSourceFrameRateKey: frameRate,
                                              AVVideoMaxKeyFrameIntervalDurationKey: segment, AVVideoAllowFrameReorderingKey: false],
        ]
        let recording = Recording(segment: segment)
        let receiver = recording.writer.inputPixelBufferReceiver(for: AVAssetWriterInput(mediaType: .video, outputSettings: settings), pixelBufferAttributes: nil)
        try recording.begin()
        for frame in 0..<seconds * frameRate {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
            guard let picture = made else { throw Failure.noBuffer }
            draw(picture, frame: frame)
            try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: picture), with: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(frameRate)))
        }
        receiver.finish()
        return try await recording.end()
    }

    /// A quiet tone.
    public static func audio(seconds: Double, bitRate: Int = 128_000, segment: Double = 5) async throws -> FragmentedMedia {
        let recording = Recording(segment: segment)
        let receiver = recording.writer.inputReceiver(for: AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: bitRate,
        ]))
        try recording.begin()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        for position in stride(from: 0, to: Int(seconds * 44_100), by: 4_410) {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_410)!
            buffer.frameLength = 4_410
            for channel in 0..<2 {
                for index in 0..<4_410 { buffer.floatChannelData![channel][index] = 0.05 * sin(Float((position + index) % 44_100) * 0.0627) }
            }
            guard let made = sampleBuffer(buffer, at: position) else { throw Failure.noBuffer }
            nonisolated(unsafe) let sample = made   // nobody else has it
            try await receiver.append(CMReadySampleBuffer(unsafeBuffer: sample))
        }
        receiver.finish()
        return try await recording.end()
    }

    private static func draw(_ buffer: CVPixelBuffer, frame: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        var noise = UInt64(frame + 1) &* 0x9E37_79B9_7F4A_7C15
        for plane in 0..<2 {
            let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane), rows = CVPixelBufferGetHeightOfPlane(buffer, plane)
            let bytes = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!
            for y in 0..<rows {
                memset(bytes + y * row, plane == 1 ? 128 : Int32((y + frame * 3) & 0x7F), row)
                guard plane == 0, y < rows / 8 else { continue }   // a drifting ramp under a band of noise
                let line = (bytes + y * row).assumingMemoryBound(to: UInt64.self)
                for word in 0..<row / 32 { noise ^= noise << 13; noise ^= noise >> 7; noise ^= noise << 17; line[word] = noise & 0x3F3F_3F3F_3F3F_3F3F }
            }
        }
    }

    private static func sampleBuffer(_ buffer: AVAudioPCMBuffer, at position: Int) -> CMSampleBuffer? {
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44_100), presentationTimeStamp: CMTime(value: CMTimeValue(position), timescale: 44_100), decodeTimeStamp: .invalid)
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: buffer.format.formatDescription,
                             sampleCount: CMItemCount(buffer.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        guard let sample, CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
                                                                         bufferList: buffer.audioBufferList) == noErr else { return nil }
        return sample
    }

    private struct Recording {
        let writer = AVAssetWriter(contentType: .mpeg4Movie), pieces = Pieces()
        init(segment: Double) {
            writer.outputFileTypeProfile = .mpeg4AppleHLS
            writer.preferredOutputSegmentInterval = CMTime(seconds: segment, preferredTimescale: 600)
            writer.initialSegmentStartTime = .zero
            writer.delegate = pieces
        }
        func begin() throws { try writer.start(); writer.startSession(atSourceTime: .zero) }
        func end() async throws -> FragmentedMedia {
            await writer.finishWriting()
            guard writer.status == .completed, !pieces.segments.isEmpty else { throw writer.error ?? Failure.nothingWritten }
            return assemble(pieces.initialization, pieces.segments)
        }
    }

    private static func assemble(_ initialization: Data, _ segments: [(data: Data, duration: Double)]) -> FragmentedMedia {
        var data = initialization + index(of: segments.map { ($0.data.count, $0.duration) })
        let end = data.count
        for segment in segments { data += segment.data }
        return FragmentedMedia(data: data, indexEnd: end, duration: segments.reduce(0) { $0 + $1.duration })
    }

    /// A `sidx` box for segments of these sizes and lengths in seconds, each starting on a keyframe.
    private static func index(of segments: [(bytes: Int, duration: Double)]) -> Data {
        var index = integer(0, 4) + integer(1, 4) + integer(90_000, 4) + integer(0, 8) + integer(0, 2) + integer(segments.count, 2)
        for segment in segments { index += integer(segment.bytes, 4) + integer(Int((segment.duration * 90_000).rounded()), 4) + integer(0x9000_0000, 4) }
        return box("sidx", index)
    }
    private static func box(_ name: String, _ body: Data) -> Data { integer(body.count + 8, 4) + Data(name.utf8) + body }
    private static func integer(_ value: Int, _ count: Int) -> Data { Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }

    /// The start of a file with this many two-second segments, and nothing to play: enough to read its index.
    public static func header(segments: Int) -> Data {
        box("ftyp", Data(count: 16)) + box("moov", box("mvex", Data(count: 8))) + index(of: Array(repeating: (100, 2), count: segments)) + Data(count: 20_000)
    }

    /// Filled on the writer's own queue, read once it has finished.
    private final class Pieces: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
        var initialization = Data(), segments: [(data: Data, duration: Double)] = []
        func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData data: Data, segmentType: AVAssetSegmentType, segmentReport: AVAssetSegmentReport?) {
            if segmentType == .initialization { initialization = data }
            else { segments.append((data, segmentReport?.trackReports.first?.duration.seconds ?? 0)) }
        }
    }
}
