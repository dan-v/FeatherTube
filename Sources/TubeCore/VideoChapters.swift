/// Creator-supplied chapter markers, validated once when a stream resolves.
public struct VideoChapter: Hashable, Sendable {
    public let start: Double
    public let title: String
    /// Where it stops, when that isn't where the next one starts. YouTube's run on, so theirs have none.
    public let end: Double?
    public init(start: Double, title: String, end: Double? = nil) { self.start = start; self.title = title; self.end = end }
}

public struct VideoChapters: Equatable, Sendable {
    public let chapters: [VideoChapter]

    /// Drops malformed, out-of-range and duplicate starts. A single chapter adds nothing to navigation.
    public init(_ raw: [(start: Double, title: String)], duration: Double?) {
        self.init(spans: raw.map { (start: $0.start, end: nil, title: $0.title) }, duration: duration)
    }

    public init(spans raw: [(start: Double, end: Double?, title: String)], duration: Double?) {
        var seen = Set<Double>()
        let limit = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? .greatestFiniteMagnitude
        let valid = raw.compactMap { entry -> VideoChapter? in
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard entry.start.isFinite, entry.start >= 0, entry.start < limit, !title.isEmpty,
                  seen.insert(entry.start).inserted else { return nil }
            return VideoChapter(start: entry.start, title: title, end: entry.end)
        }.sorted { $0.start < $1.start }
        chapters = valid.count > 1 ? valid : []
    }

    public var isEmpty: Bool { chapters.isEmpty }

    /// Where the track breaks: each start, and each end that leaves a gap.
    public var boundaries: [Double] {
        chapters.flatMap { [$0.start] + ($0.end.map { [$0] } ?? []) }.filter { $0 > 0 }
    }

    /// The chapter containing `position`, found by binary search; nil before the first marker or in a gap after one.
    public func index(at position: Double) -> Int? {
        guard position.isFinite, let first = chapters.first, position >= first.start else { return nil }
        var low = 0, high = chapters.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if chapters[mid].start <= position { low = mid } else { high = mid - 1 }
        }
        if let end = chapters[low].end, position >= end { return nil }
        return low
    }
}

extension VideoChapters {
    /// Where chapter navigation goes from `position`, as on YouTube: forward is the next chapter's start; back is the
    /// current chapter's start, or the previous one's within `grace` seconds of a start. Nil when there's nowhere to go.
    public func navigationTarget(from position: Double, forward: Bool, grace: Double = 3) -> Double? {
        guard !chapters.isEmpty, position.isFinite else { return nil }
        if forward { return chapters.first { $0.start > position + 0.25 }?.start }
        guard let current = chapters.lastIndex(where: { $0.start <= position }) else { return nil }
        if position - chapters[current].start > grace { return chapters[current].start }
        return current > 0 ? chapters[current - 1].start : chapters[current].start
    }
}
