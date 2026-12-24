import CoreMedia
import CoreGraphics
import Foundation
import VideoToolbox

/// Thumbnail JPEGs decoded on the media engine and scaled by the hardware pixel transfer,
/// instead of software Huffman decoding plus a vImage downsample: about a third of the CPU per
/// image in a standalone benchmark (0.53 vs 1.57 ms). Baseline JPEG at least as big as asked
/// for only; anything else, or any decoder error, returns nil so the caller uses ImageIO.
enum HardwareJPEG {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sessions: [Int64: VTDecompressionSession] = [:]
    /// Source sizes, least recently used first (card thumbnails, hq720, avatars, storyboard sheets…).
    nonisolated(unsafe) private static var recency: [Int64] = []
    nonisolated(unsafe) private static var transfer: VTPixelTransferSession?
    static let available = VTIsHardwareDecodeSupported(kCMVideoCodecType_JPEG)

    static func thumbnail(_ data: Data, maxPixels: Int) -> CGImage? {
        guard available, let (width, height) = baselineSize(data), max(width, height) >= maxPixels else { return nil }
        let scale = Double(maxPixels) / Double(max(width, height))
        let outWidth = max(1, Int((Double(width) * scale).rounded())), outHeight = max(1, Int((Double(height) * scale).rounded()))
        lock.lock(); defer { lock.unlock() }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_JPEG, width: Int32(width), height: Int32(height),
                                             extensions: nil, formatDescriptionOut: &format) == noErr, let format,
              let session = session(for: format, key: Int64(width) << 32 | Int64(height)) else { return nil }
        guard let sample = sampleBuffer(data, format: format) else { return nil }
        nonisolated(unsafe) var decoded: CVPixelBuffer?   // no flags: the handler has run by the time the call returns
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
            if status == noErr { decoded = image }
        }
        guard status == noErr, let decoded else { return nil }
        if transfer == nil { VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer) }
        var scaled: CVPixelBuffer?
        guard let transfer, CVPixelBufferCreate(nil, outWidth, outHeight, kCVPixelFormatType_32BGRA,
                                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &scaled) == kCVReturnSuccess, let scaled,
              VTPixelTransferSessionTransferImage(transfer, from: decoded, to: scaled) == noErr else { return nil }
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(scaled, options: nil, imageOut: &image)
        return image
    }

    /// Each session holds a pool of decoded frames at its source size; they're made again at the next decode.
    static func releaseSessions() {
        lock.lock(); defer { lock.unlock() }
        sessions.values.forEach(VTDecompressionSessionInvalidate)
        sessions.removeAll(); recency.removeAll()
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
        transfer = nil
    }

    private static func session(for format: CMVideoFormatDescription, key: Int64) -> VTDecompressionSession? {
        recency.removeAll { $0 == key }; recency.append(key)
        if let session = sessions[key] { return session }
        // Room for a new source size: only the least recently used session goes.
        if sessions.count >= 8, let oldest = recency.first(where: { sessions[$0] != nil }) {
            sessions.removeValue(forKey: oldest).map(VTDecompressionSessionInvalidate)
            recency.removeAll { $0 == oldest }
        }
        var session: VTDecompressionSession?
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format,
                                           decoderSpecification: [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary,
                                           imageBufferAttributes: attributes, outputCallback: nil, decompressionSessionOut: &session) == noErr, let session else { return nil }
        sessions[key] = session
        return session
    }

    private static func sampleBuffer(_ data: Data, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = data.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) }
        guard copied == noErr else { return nil }
        var sample: CMSampleBuffer?
        var size = data.count
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                                        sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    /// Dimensions from a baseline (SOF0/SOF1) frame header; progressive and other frames return nil.
    static func baselineSize(_ data: Data) -> (Int, Int)? {
        data.withUnsafeBytes { raw -> (Int, Int)? in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
            var index = 2
            while index + 9 < bytes.count {
                guard bytes[index] == 0xFF else { return nil }
                let marker = bytes[index + 1]
                if marker == 0xFF { index += 1; continue }
                let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
                switch marker {
                case 0xC0, 0xC1:
                    let height = Int(bytes[index + 5]) << 8 | Int(bytes[index + 6]), width = Int(bytes[index + 7]) << 8 | Int(bytes[index + 8])
                    return width > 0 && height > 0 ? (width, height) : nil
                case 0xC2...0xCF where marker != 0xC4 && marker != 0xC8 && marker != 0xCC: return nil   // progressive, lossless, arithmetic
                case 0xD9, 0xDA: return nil
                default: index += 2 + length
                }
            }
            return nil
        }
    }
}
