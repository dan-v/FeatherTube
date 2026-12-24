import Foundation

/// The small ISO BMFF index already present ahead of YouTube's fragmented MP4 media.
/// Byte ranges refer to the original file; media is neither downloaded nor rewritten here.
public struct FragmentIndex: Codable, Equatable, Sendable {
    public struct Segment: Codable, Equatable, Sendable {
        public let offset: UInt64
        public let length: UInt32
        public let duration: Double
        public let independent: Bool
    }

    public enum Failure: LocalizedError, Equatable {
        case incomplete(requiredBytes: Int)
        case unsupported
        case malformed
        /// A 403: the address has run out, or its file isn't for whoever asks.
        case refused
        public var errorDescription: String? {
            self == .refused ? "YouTube refused to send this video. Try again in a moment." : "YouTube sent this video in a form the app can’t read. Try again in a moment."
        }
    }

    public static let maximumPrefixBytes = 1_048_576
    public let initializationLength: Int
    public let earliestPresentationTime: Double
    public let segments: [Segment]
    public var duration: Double { segments.reduce(0) { $0 + $1.duration } }
    public var peakBitRate: Double { segments.reduce(0) { max($0, Double($1.length) * 8 / $1.duration) } }
    /// The slowest connection that never empties a forward buffer of this many seconds while playing the stream.
    /// Windows past five minutes are as good as the average on this content, which is the floor.
    public func sustainedBitRate(buffer: Double) -> Double {
        var rate = segments.reduce(0) { $0 + Double($1.length) * 8 } / duration
        for start in segments.indices {
            var bits = 0.0, seconds = buffer
            for segment in segments[start...] {
                bits += Double(segment.length) * 8; seconds += segment.duration
                rate = max(rate, bits / seconds)
                if seconds > 300 { break }
            }
        }
        return rate
    }

    public static func parse(_ data: Data) throws -> Self {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func require(_ end: Int) throws {
                guard end <= maximumPrefixBytes else { throw Failure.unsupported }
                guard end <= bytes.count else { throw Failure.incomplete(requiredBytes: end) }
            }
            func integer(_ offset: Int, _ count: Int) -> UInt64 {
                var value: UInt64 = 0
                for index in offset..<(offset + count) { value = (value << 8) | UInt64(bytes[index]) }
                return value
            }
            func box(_ offset: Int, limit: Int? = nil) throws -> (kind: UInt64, body: Int, end: Int) {
                try require(offset + 8)
                let kind = integer(offset + 4, 4)
                var size = integer(offset, 4), header = 8
                if size == 1 { try require(offset + 16); size = integer(offset + 8, 8); header = 16 }
                guard size >= header, size <= UInt64(maximumPrefixBytes),
                      UInt64(offset) + size <= UInt64(maximumPrefixBytes) else { throw Failure.unsupported }
                let end = offset + Int(size)
                if let limit, end > limit { throw Failure.malformed }
                return (kind, offset + header, end)
            }

            var cursor = 0, initializationEnd: Int?
            var fragmented = false, hasFileType = false
            while true {
                let header = try box(cursor)
                // A media payload before an index is not the indexed fMP4 path.
                if header.kind == 0x6D646174 || header.kind == 0x6D6F6F66 { throw Failure.unsupported }
                try require(header.end)
                if header.kind == 0x66747970 { // ftyp
                    guard !hasFileType, initializationEnd == nil, header.end - header.body >= 8 else { throw Failure.unsupported }
                    hasFileType = true
                }
                if header.kind == 0x6D6F6F76 { // moov
                    guard hasFileType, initializationEnd == nil else { throw Failure.unsupported }
                    var child = header.body
                    while child < header.end {
                        let nested = try box(child, limit: header.end)
                        if nested.kind == 0x6D766578 { fragmented = true } // mvex
                        child = nested.end
                    }
                    initializationEnd = header.end
                }
                if header.kind == 0x73696478 { // sidx
                    guard let initializationEnd, fragmented else { throw Failure.unsupported }
                    let body = header.body
                    guard header.end - body >= 24 else { throw Failure.malformed }
                    let version = integer(body, 1)
                    guard version == 0 || version == 1 else { throw Failure.unsupported }
                    let timeScale = integer(body + 8, 4)
                    guard timeScale > 0 else { throw Failure.malformed }
                    let timingBytes = version == 0 ? 4 : 8
                    let countPosition = body + 12 + timingBytes * 2 + 2
                    guard countPosition + 2 <= header.end else { throw Failure.malformed }
                    let earliest = integer(body + 12, timingBytes)
                    let firstOffset = integer(body + 12 + timingBytes, timingBytes)
                    let count = Int(integer(countPosition, 2))
                    guard count > 0, countPosition + 2 + count * 12 <= header.end else { throw Failure.malformed }
                    let (first, overflow) = UInt64(header.end).addingReportingOverflow(firstOffset)
                    guard !overflow else { throw Failure.malformed }
                    var position = first, segments: [Segment] = []
                    segments.reserveCapacity(count)
                    for index in 0..<count {
                        let entry = countPosition + 2 + index * 12
                        let reference = integer(entry, 4), ticks = integer(entry + 4, 4)
                        guard reference & 0x80000000 == 0 else { throw Failure.unsupported }
                        let length = UInt32(reference & 0x7FFFFFFF), sap = integer(entry + 8, 4)
                        guard length > 0, ticks > 0 else { throw Failure.malformed }
                        let (next, overflow) = position.addingReportingOverflow(UInt64(length))
                        guard !overflow else { throw Failure.malformed }
                        let sapType = (sap >> 28) & 7
                        let independent = sap & 0x80000000 != 0 && (sapType == 1 || sapType == 2) && sap & 0x0FFFFFFF == 0
                        segments.append(Segment(offset: position, length: length,
                                                duration: Double(ticks) / Double(timeScale), independent: independent))
                        position = next
                    }
                    return Self(initializationLength: initializationEnd,
                                earliestPresentationTime: Double(earliest) / Double(timeScale), segments: segments)
                }
                cursor = header.end
            }
        }
    }
}
