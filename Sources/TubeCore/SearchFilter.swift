import Foundation

/// YouTube's search filter parameter: a small protobuf, always limited to videos.
public struct SearchFilter: Hashable, Sendable {
    public enum Uploaded: UInt8, CaseIterable, Sendable { case any = 0, today = 2, week = 3, month = 4, year = 5 }
    public enum Length: UInt8, CaseIterable, Sendable { case any = 0, short = 1, long = 2, medium = 3 }
    public var uploaded = Uploaded.any
    public var length = Length.any
    public init(uploaded: Uploaded = .any, length: Length = .any) { self.uploaded = uploaded; self.length = length }
    public var params: String {
        var inner: [UInt8] = []
        if uploaded != .any { inner += [0x08, uploaded.rawValue] }
        inner += [0x10, 0x01]
        if length != .any { inner += [0x18, length.rawValue] }
        return Data([0x12, UInt8(inner.count)] + inner).base64EncodedString()
    }

    /// YouTube mixes well-known older videos into filtered results (seen: 16 years old under "This week"), unlabelled.
    /// Listings give ages in rough words, so the limits allow for rounding, and anything without an age or length stays.
    public func admits(_ video: FeedVideo, now: Date) -> Bool {
        let days: Double? = switch uploaded { case .any: nil; case .today: 2; case .week: 8; case .month: 32; case .year: 370 }
        if let days, let timestamp = video.timestamp, now.timeIntervalSince1970 - timestamp > days * 86_400 { return false }
        // A stream in progress has no length to filter by; a length filter is asking for recordings.
        guard let duration = video.duration else { return length == .any || video.live != true }
        return switch length {
        case .any: true
        case .short: duration <= 241
        case .medium: duration >= 239 && duration <= 1_201
        case .long: duration >= 1_199
        }
    }
}
