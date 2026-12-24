import Foundation

/// Latest is a running inbox, not a snapshot: a refresh only returns the newest uploads, so replacing the
/// list dropped anything older than about a hundred videos, unwatched or not.
public enum FeedMerge {
    /// How many Latest entries are kept, in memory and on disk, and for how many days.
    public static let limit = 300, keepDays = 14.0

    /// Whether a paged listing reads another page: until `limit` is mostly there, and, with `reachingBack` (Latest after time away),
    /// on until its oldest dated video is older than that or `FeedMerge.limit` is reached.
    public static func readsOn(_ videos: [FeedVideo], limit: Int, reachingBack: Double?) -> Bool {
        if videos.count < limit * 3 / 4 { return true }
        guard let reachingBack, videos.count < Self.limit else { return false }
        return videos.compactMap(\.timestamp).min().map { $0 > reachingBack } ?? true
    }

    /// Fresh entries win; earlier ones stay while they're recent and from a followed channel. Newest first. One that was live and
    /// isn't in the fresh listing has ended (a stream on now is listed first), so it no longer says LIVE.
    public static func merge(_ fresh: [FeedVideo], into existing: [FeedVideo], followed: Set<String>,
                             now: Date, keepDays: Double = FeedMerge.keepDays, limit: Int = FeedMerge.limit) -> [FeedVideo] {
        var seen = Set<String>()
        let known = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = fresh.filter { seen.insert($0.id).inserted }.map { $0.dated(from: known[$0.id]) }
        let cutoff = now.timeIntervalSince1970 - keepDays * 86_400
        let carried = existing.filter { video in
            guard !seen.contains(video.id), followed.contains(video.channelID), let timestamp = video.timestamp else { return false }
            return timestamp >= cutoff
        }.map(\.endedLive)
        // Undated entries last, as before; stable for equal timestamps (fresh order first).
        let indexed = (kept + carried).enumerated().map { ($0.offset, $0.element) }
        return Array(indexed.sorted { a, b in
            let (ta, tb) = (a.1.timestamp ?? -.infinity, b.1.timestamp ?? -.infinity)
            return ta != tb ? ta > tb : a.0 < b.0
        }.map(\.1).prefix(limit))
    }
}
