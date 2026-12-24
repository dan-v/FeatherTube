import Foundation

/// A section of the video that repeats. Pure rules; the player applies them with one boundary observer.
public struct ABLoop: Equatable, Sendable {
    public private(set) var start: Double?
    public private(set) var end: Double?
    /// Shorter than this can't be heard as a loop, and a seek could land past it.
    static let shortest = 0.5

    public init() {}

    public var isOff: Bool { start == nil }
    /// The same loop on a timeline that starts elsewhere (a live stream's window, whose 0 is hours into the stream).
    public func shifted(by offset: Double) -> ABLoop {
        var copy = self
        copy.start = start.map { $0 + offset }; copy.end = end.map { $0 + offset }
        return copy
    }
    public var range: Range<Double>? {
        guard let start, let end else { return nil }
        return start..<end
    }

    /// One key: the first press sets the start, the second the end, the third turns it off.
    /// A second press at the same spot does nothing; one earlier than the start swaps them.
    public mutating func mark(at time: Double) {
        guard time.isFinite else { return }
        let time = max(0, time)
        guard let start else { self.start = time; return }
        guard end == nil else { self = ABLoop(); return }
        guard abs(time - start) >= Self.shortest else { return }
        self.start = min(start, time); end = max(start, time)
    }

    /// From the scrubber's menu. A start at or after the end drops the end.
    public mutating func setStart(_ time: Double) {
        guard time.isFinite else { return }
        start = max(0, time)
        if let end, end - start! < Self.shortest { self.end = nil }
    }

    /// An end with no start loops from the beginning. One too close to the start, or before it, is ignored.
    public mutating func setEnd(_ time: Double) {
        guard time.isFinite, time - (start ?? 0) >= Self.shortest else { return }
        if start == nil { start = 0 }
        end = time
    }

    /// A skip (a sponsor segment) that would carry playback out through the end goes round again instead.
    public func landing(skippingFrom position: Double, to target: Double) -> Double {
        guard let range, position < range.upperBound, target >= range.upperBound else { return target }
        return range.lowerBound
    }

    /// A section starting inside a segment is one you chose to hear: skipping could only land back in it.
    public func keepsPlaying(_ segment: Range<Double>) -> Bool {
        guard let range else { return false }
        return segment.contains(range.lowerBound)
    }

    /// Whether reaching the video's own end means the loop's end did too (an end set in the last moments).
    public func endsWithVideo(duration: Double) -> Bool {
        guard let range, duration.isFinite else { return false }
        return range.upperBound >= duration - Self.shortest
    }
}
