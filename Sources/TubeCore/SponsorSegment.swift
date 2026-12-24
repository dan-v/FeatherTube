import Foundation

public struct SponsorSegment: Decodable, Sendable {
    public let segment: [Double]
    public let category: String
    public let actionType: String?
    public let videoDuration: Double?
    /// A chapter's title; empty for everything else.
    public let description: String?

    private enum CodingKeys: String, CodingKey { case segment, category, actionType, videoDuration, description }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        segment = try container.decode([Double].self, forKey: .segment)
        category = try container.decode(String.self, forKey: .category)
        actionType = try container.decodeIfPresent(String.self, forKey: .actionType)
        videoDuration = try container.decodeIfPresent(Double.self, forKey: .videoDuration)
        // Only a title depends on it: a segment that skips shouldn't be lost to an odd one.
        description = try? container.decodeIfPresent(String.self, forKey: .description)
    }
}

/// A range to skip and what it holds. Overlapping segments of different categories merge into one.
public struct SkipRange: Equatable, Sendable {
    public let range: Range<Double>
    public let categories: [String]
    public init(range: Range<Double>, categories: [String]) { self.range = range; self.categories = categories }

    /// "sponsor", "intro and sponsor"; three or more kinds in one range is just a "segment".
    public var label: String {
        let names = categories.map { Self.names[$0] ?? "segment" }
        return names.count == 1 ? names[0] : names.count == 2 ? "\(names[0]) and \(names[1])" : "segment"
    }

    private static let names = ["sponsor": "sponsor", "selfpromo": "self-promotion", "interaction": "subscribe reminder",
                                "intro": "intro", "outro": "end card", "preview": "preview"]
}

public enum SponsorRanges {
    /// Where stepping back from `position` by `seconds` lands when some stretches are skipped: they don't count, as they didn't in
    /// playing. Landing inside one would only be thrown forward out of it again.
    public static func steppingBack(_ seconds: Double, from position: Double, over skipped: [Range<Double>]) -> Double {
        var left = seconds, at = position
        for range in skipped.sorted(by: { $0.lowerBound > $1.lowerBound }) where range.lowerBound < at {
            // In the middle of one (it was let play, or the skip is on its way), what's before the position still counts as watched.
            guard range.upperBound <= at + 0.1 else { continue }
            let played = max(0, at - range.upperBound)
            // Exactly at its end is where the skip left you: a step back from there goes past it too.
            if left <= played, left > 0, played > 0.1 { return max(0, at - left) }
            left -= played; at = range.lowerBound
        }
        return max(0, at - left)
    }

    /// The SponsorBlock categories this app can skip; Settings and backups accept nothing else.
    public static let allCategories = ["sponsor", "selfpromo", "interaction", "intro", "outro", "preview"]

    /// Asked for in the same lookup, but they mark places: never skipped, whatever a setting or the response says.
    private static let markCategories = ["chapter", "poi_highlight"]

    /// The one lookup's query: every category, filtered here, so changing Settings costs no request.
    public static var lookupQuery: String {
        (allCategories + markCategories).map { "category=\($0)" }.joined(separator: "&")
            + "&actionType=skip&actionType=poi&actionType=chapter"
    }

    /// One video's segments from the response for a hash prefix, which lists every video sharing the prefix.
    public static func segments(in data: Data, videoID: String) throws -> [SponsorSegment] {
        try JSONDecoder().decode([HashResult].self, from: data).first { $0.videoID == videoID }?.segments ?? []
    }

    private struct HashResult: Decodable {
        let videoID: String
        let segments: [SponsorSegment]
        private enum CodingKeys: String, CodingKey { case videoID, segments }
        /// One malformed segment costs only itself, not the video's other segments.
        private struct Lenient: Decodable {
            let segment: SponsorSegment?
            init(from decoder: Decoder) { segment = try? SponsorSegment(from: decoder) }
        }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            videoID = try container.decode(String.self, forKey: .videoID)
            segments = try container.decode([Lenient].self, forKey: .segments).compactMap(\.segment)
        }
    }

    public static func skipRanges(_ segments: [SponsorSegment], duration: Double?, categories: Set<String> = ["sponsor"]) -> [SkipRange] {
        let valid = segments.compactMap { item -> SkipRange? in
            guard categories.contains(item.category), !markCategories.contains(item.category), item.actionType == nil || item.actionType == "skip",
                  item.segment.count == 2 else { return nil }
            let start = item.segment[0], end = item.segment[1]
            guard start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
            var last = end
            if let duration, duration > 0 {
                guard end <= duration + 1 else { return nil }
                if let submitted = item.videoDuration, submitted > 0, abs(submitted - duration) > 2 { return nil }
                last = min(end, duration)   // a segment can overrun by up to a second; nothing plays past the end
                guard last > start else { return nil }
            }
            return SkipRange(range: start..<last, categories: [item.category])
        }.sorted { $0.range.lowerBound < $1.range.lowerBound }
        return valid.reduce(into: []) { result, next in
            if let last = result.last, next.range.lowerBound <= last.range.upperBound {
                let kinds = last.categories + next.categories.filter { !last.categories.contains($0) }
                result[result.count - 1] = SkipRange(range: last.range.lowerBound..<max(last.range.upperBound, next.range.upperBound), categories: kinds)
            } else { result.append(next) }
        }
    }
}

/// What SponsorBlock says about a video besides what to skip. Nothing here ever becomes a skip range.
public struct CommunityMarks: Equatable, Sendable {
    public let chapters: VideoChapters
    /// "Where it actually starts", only ever jumped to on request.
    public let highlight: Double?
    public static let none = CommunityMarks([], duration: nil)
    /// More than any real video has (103 is the most seen), and flattening is quadratic in it.
    private static let mostChapters = 300
    /// Shorter than this is a submitter's slip between two chapters, not something to show.
    private static let sliver = 1.0

    public init(_ segments: [SponsorSegment], duration: Double?) {
        guard let duration, duration.isFinite, duration > 0 else { chapters = VideoChapters([], duration: nil); highlight = nil; return }
        let fits = { (item: SponsorSegment) in
            guard item.segment.count == 2 else { return false }
            if let submitted = item.videoDuration, submitted > 0, abs(submitted - duration) > 2 { return false }
            return item.segment[0].isFinite && item.segment[1].isFinite && item.segment[0] >= 0
        }
        chapters = Self.flatten(segments.filter { $0.category == "chapter" && $0.actionType == "chapter" && fits($0) }, duration: duration)
        // Landing in the last second would only end the video.
        highlight = segments.first {
            $0.category == "poi_highlight" && $0.actionType == "poi" && fits($0) && $0.segment[1] >= $0.segment[0] && $0.segment[0] <= duration - Self.sliver
        }?.segment[0]
    }

    /// Community chapters can nest and leave gaps; the display wants a flat list. The innermost chapter holds
    /// each stretch, and a gap shows no title.
    private static func flatten(_ segments: [SponsorSegment], duration: Double) -> VideoChapters {
        struct Piece { let start, end: Double; let title: String }
        let pieces = segments.compactMap { item -> Piece? in
            let title = (item.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, item.segment[1] > item.segment[0], item.segment[1] <= duration + 1, item.segment[0] < duration else { return nil }
            return Piece(start: item.segment[0], end: min(item.segment[1], duration), title: title)
        }.sorted { $0.start < $1.start }.prefix(mostChapters)
        let edges = Set(pieces.flatMap { [$0.start, $0.end] }).sorted()
        var flat: [(start: Double, end: Double?, title: String)] = []
        var holder: Int?
        for (start, end) in zip(edges, edges.dropFirst()) {
            let inner = pieces.indices.filter { pieces[$0].start <= start && pieces[$0].end >= end }
                .min { pieces[$0].end - pieces[$0].start < pieces[$1].end - pieces[$1].start }
            if end - start < sliver {
                if !flat.isEmpty { flat[flat.count - 1].end = end }   // into the one before it, gap or overlap
            } else if let inner {
                if inner == holder, !flat.isEmpty { flat[flat.count - 1].end = end }
                else { flat.append((start: start, end: end, title: pieces[inner].title)); holder = inner }
            } else { holder = nil }
        }
        // An end only matters where nothing follows at once.
        for index in flat.indices {
            let next = index + 1 < flat.count ? flat[index + 1].start : duration
            if let end = flat[index].end, next - end < sliver { flat[index].end = nil }
        }
        return VideoChapters(spans: flat, duration: duration)
    }

    /// YouTube's own always win.
    public func chapters(preferring own: VideoChapters?) -> VideoChapters {
        if let own, !own.isEmpty { return own }
        return chapters
    }
}
