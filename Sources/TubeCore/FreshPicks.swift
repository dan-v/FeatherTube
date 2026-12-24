import Foundation

/// "Fresh for you": suggestions picked on this Mac. Videos you watched here are the seeds; what YouTube suggests beside them is
/// ranked for newness, popularity and closeness, and leads the account's Home as one row.
public enum FreshPicks {
    /// A watched video whose suggestions are read.
    public struct Seed: Hashable, Sendable {
        public let videoID: String
        public let channelID: String
        public init(videoID: String, channelID: String) { self.videoID = videoID; self.channelID = channelID }
    }

    public struct Item: Hashable, Sendable, Identifiable {
        public let video: FeedVideo
        public let score: Double
        /// How many seeds listed it, and the one it counts against (its best placement).
        public let seedCount: Int
        public let seedID: String
        /// From a channel you follow, or the seed's own channel: familiar rather than new.
        public let familiar: Bool
        public var id: String { video.id }
    }

    public static let seedLimit = 12
    public static let itemLimit = 80
    /// A video shorter than this is left out: Shorts that slipped through, trailers, clips.
    static let minimumDuration: Double = 120

    // MARK: Seeds

    /// Watched enough to say something about you: finished, or two minutes (a quarter of a short video) of a long-form video.
    static func counts(_ record: WatchRecord) -> Bool {
        guard record.video.isPlausible, let duration = record.video.duration, duration >= minimumDuration, record.video.live != true else { return false }
        return record.completed || record.seconds >= min(120, duration / 4)
    }

    /// Up to `limit` distinct watched videos: half the latest you watched (one per channel), then the latest from each channel you
    /// watched most in the last 90 days that isn't in yet, then the latest of the rest. History is taken newest first.
    public static func seeds(history: [WatchRecord], limit: Int = seedLimit, now: Date = Date()) -> [Seed] {
        guard limit > 0 else { return [] }
        let eligible = history.sorted { $0.updatedAt > $1.updatedAt }.filter(counts)
        var chosen: [Seed] = [], ids = Set<String>(), channels = Set<String>()
        func take(_ record: WatchRecord) {
            guard chosen.count < limit, ids.insert(record.video.id).inserted else { return }
            channels.insert(record.video.channelID)
            chosen.append(Seed(videoID: record.video.id, channelID: record.video.channelID))
        }
        let recentCount = (limit + 1) / 2
        for record in eligible where chosen.count < recentCount && !channels.contains(record.video.channelID) { take(record) }
        let cutoff = now.addingTimeInterval(-90 * 86_400)
        let window = eligible.filter { $0.updatedAt >= cutoff }
        var tally: [String: Int] = [:], latest: [String: WatchRecord] = [:]
        for record in window.isEmpty ? eligible : window {
            tally[record.video.channelID, default: 0] += 1
            if latest[record.video.channelID] == nil { latest[record.video.channelID] = record }
        }
        let order = Dictionary((window.isEmpty ? eligible : window).enumerated().map { ($1.video.channelID, $0) }, uniquingKeysWith: { first, _ in first })
        let most = tally.keys.sorted { a, b in tally[a]! != tally[b]! ? tally[a]! > tally[b]! : order[a]! < order[b]! }
        for channel in most where !channels.contains(channel) { if let record = latest[channel] { take(record) } }
        for record in eligible { take(record) }
        return chosen
    }

    // MARK: Ranking

    /// "1.2M views" → 1,200,000; "12K", "1,234 views", "1 view"; "No views" → 0. Nil when it isn't a count.
    public static func views(_ text: String?) -> Double? {
        guard var text = text?.trimmingCharacters(in: .whitespaces).lowercased(), !text.isEmpty else { return nil }
        if text.hasPrefix("no view") { return 0 }
        for suffix in [" views", " view"] where text.hasSuffix(suffix) { text.removeLast(suffix.count) }
        let scale: Double
        switch text.last {
        case "k": scale = 1e3; text.removeLast()
        case "m": scale = 1e6; text.removeLast()
        case "b": scale = 1e9; text.removeLast()
        default: scale = 1
        }
        // "1,234" groups thousands; a decimal point only ever comes with a K, M or B.
        guard let number = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")), number.isFinite, number >= 0 else { return nil }
        return number * scale
    }

    /// How much newness counts: up to 1.3 today, 1 at a week, 0.45 at a month, then fading to 0.04 by about five months.
    static func recency(ageDays days: Double?) -> Double {
        guard let days else { return 0.1 }
        let d = max(0, days)
        if d <= 7 { return 1 + 0.3 * (1 - d / 7) }
        if d <= 30 { return 0.45 + 0.55 * (1 - (d - 7) / 23) }
        return max(0.04, 0.45 * exp(-(d - 30) / 60))
    }

    /// Popularity for its age: views a day, on a log scale where 100,000 a day is 1. Unknown views count as modest.
    static func popularity(views: Double?, ageDays days: Double?) -> Double {
        guard let views else { return 0.2 }
        let perDay = views / max(0.5, days ?? 365)
        return min(1.2, max(0, log10(1 + perDay) / 5))
    }

    /// Ranked suggestions from each seed's list. A video scores (0.35 + popularity) × recency, more when several seeds list it
    /// (+50 % each, at most 3×) or list it high (up to +25 %), less (×0.45) from a channel you follow or the seed's own.
    /// Suggestions without an account carry filler YouTube puts beside nearly anything (late-night clips, the week's big explainer): a channel
    /// listed beside a quarter or more of 6+ seeds (at least 3) is broad rather than close, so it gets no boost for that and ×0.6. Then picked
    /// best first with each pick of a seed discounting that seed's next by 15 %, so topics take turns; at most 2 per channel, a
    /// fair share per seed, a quarter familiar, a fifth older than 90 days. Left out: Shorts and anything under two minutes, live,
    /// members-only, watched or dismissed (`excluded`), the seeds and hidden channels.
    public static func rank(_ lists: [(seed: Seed, related: [FeedVideo])], followed: Set<String>, excluded: Set<String>,
                            hiddenChannels: Set<String> = [], now: Date = Date(),
                            limit: Int = itemLimit) -> [Item] {
        var seenSeeds = Set<String>()
        let lists = lists.filter { seenSeeds.insert($0.seed.videoID).inserted }
        guard !lists.isEmpty, limit > 0 else { return [] }
        let seedIDs = Set(lists.map(\.seed.videoID)), seedChannels = Set(lists.map(\.seed.channelID))
        struct Tally { var video: FeedVideo; var seeds: [String] = []; var best = Int.max; var bestSeed = "" }
        var tallies: [String: Tally] = [:], order: [String] = []
        for (seed, related) in lists {
            for (position, video) in related.enumerated() {
                guard video.isPlausible, !seedIDs.contains(video.id), !excluded.contains(video.id), video.live != true, video.membersOnly != true,
                      (video.duration ?? 0) >= minimumDuration, Channel.isValidID(video.channelID), !hiddenChannels.contains(video.channelID),
                      !video.title.isEmpty else { continue }
                if tallies[video.id] == nil { tallies[video.id] = Tally(video: video); order.append(video.id) }
                if !tallies[video.id]!.seeds.contains(seed.videoID) { tallies[video.id]!.seeds.append(seed.videoID) }
                if position < tallies[video.id]!.best { tallies[video.id]!.best = position; tallies[video.id]!.bestSeed = seed.videoID }
            }
        }
        var channelSeeds: [String: Set<String>] = [:]
        for tally in tallies.values { channelSeeds[tally.video.channelID, default: []].formUnion(tally.seeds) }
        let broadAt = lists.count >= 6 ? max(3, Int((Double(lists.count) / 4).rounded(.up))) : Int.max
        struct Scored { let item: Item; let old: Bool }
        let scored: [Scored] = order.map { id in
            let tally = tallies[id]!, video = tally.video
            let days = video.timestamp.map { (now.timeIntervalSince1970 - $0) / 86_400 }
            let familiar = followed.contains(video.channelID) || seedChannels.contains(video.channelID)
            var score = (0.35 + popularity(views: views(video.views), ageDays: days)) * recency(ageDays: days)
            if channelSeeds[video.channelID, default: []].count >= broadAt { score *= 0.6 }
            else { score *= min(3, 1 + 0.5 * Double(tally.seeds.count - 1)) }
            score *= 1 + 0.25 * max(0, 1 - Double(tally.best) / 20)
            if familiar { score *= 0.45 }
            return Scored(item: Item(video: video, score: (score * 10_000).rounded() / 10_000, seedCount: tally.seeds.count, seedID: tally.bestSeed, familiar: familiar),
                          old: days.map { $0 > 90 } ?? true)
        }.sorted { $0.item.score != $1.item.score ? $0.item.score > $1.item.score : $0.item.id < $1.item.id }

        let perSeed = max(4, Int((Double(limit) * 2 / Double(lists.count)).rounded(.up)))
        let familiarLimit = max(1, limit / 4), oldLimit = max(1, limit / 5)
        var picked: [Item] = [], remaining = scored
        var bySeed: [String: Int] = [:], byChannel: [String: Int] = [:], familiar = 0, old = 0
        while picked.count < limit, !remaining.isEmpty {
            var best: Int?, bestValue = -Double.infinity
            for (index, candidate) in remaining.enumerated() {
                let item = candidate.item
                guard byChannel[item.video.channelID, default: 0] < 2, bySeed[item.seedID, default: 0] < perSeed,
                      !item.familiar || familiar < familiarLimit, !candidate.old || old < oldLimit else { continue }
                let value = item.score * pow(0.85, Double(bySeed[item.seedID, default: 0]))
                if value > bestValue { bestValue = value; best = index }
                // Sorted by score, and a discount only lowers it: nothing further down can beat what's found once scores fall below it.
                if item.score < bestValue { break }
            }
            guard let best else { break }
            let candidate = remaining.remove(at: best), item = candidate.item
            picked.append(item)
            bySeed[item.seedID, default: 0] += 1; byChannel[item.video.channelID, default: 0] += 1
            if item.familiar { familiar += 1 }
            if candidate.old { old += 1 }
        }
        return picked
    }

    // MARK: The row

    /// The row over the account's Home: picks it doesn't already show. A video it
    /// lists is never repeated; channels it shows in its first 40 cards go to the back, so the row brings channels Home doesn't;
    /// one per channel. In the picks' order (best first).
    public static func row(_ picks: [FeedVideo], besides account: [FeedVideo], limit: Int) -> [FeedVideo] {
        guard limit > 0 else { return [] }
        let shownIDs = Set(account.map(\.id)), shownChannels = Set(account.prefix(40).map(\.channelID).filter { !$0.isEmpty })
        var picked: [FeedVideo] = [], channels = Set<String>(), spare: [FeedVideo] = []
        for video in picks where !shownIDs.contains(video.id) {
            let channel = video.channelID
            if !channel.isEmpty && channels.contains(channel) { continue }
            if shownChannels.contains(channel) { spare.append(video); continue }
            picked.append(video)
            if !channel.isEmpty { channels.insert(channel) }
            if picked.count == limit { return picked }
        }
        for video in spare where picked.count < limit && (video.channelID.isEmpty || channels.insert(video.channelID).inserted) { picked.append(video) }
        return picked
    }
}
