import Foundation

/// What a playlist's own page says about it: its title, who made it, and how many videos YouTube counts.
public struct PlaylistDetails: Equatable, Sendable {
    public let title: String
    public let owner: String?
    /// YouTube's wording, such as "16 videos".
    public let count: String?
    public init(title: String, owner: String?, count: String?) { self.title = title; self.owner = owner; self.count = count }

    /// From the first page of a playlist (browse VL…): the older `playlistHeaderRenderer`, the newer `pageHeaderRenderer`,
    /// and the page's metadata for the title when neither header has one. Nil when there's no title at all.
    public static func parse(_ response: [String: Any]) -> PlaylistDetails? {
        func runs(_ value: Any?) -> String? {
            guard let value else { return nil }
            if let simple = Lockups.path(value, "simpleText") as? String { return simple }
            let text = (Lockups.path(value, "runs") as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
            return text?.isEmpty == false ? text : nil
        }
        var title: String?, owner: String?, count: String?
        if let header = Lockups.path(response, "header", "playlistHeaderRenderer") {
            title = runs(Lockups.path(header, "title"))
            owner = runs(Lockups.path(header, "ownerText"))
            count = runs(Lockups.path(header, "numVideosText")) ?? (Lockups.path(header, "briefStats") as? [Any])?.lazy.compactMap { runs($0) }.first
        } else if let header = Lockups.path(response, "header", "pageHeaderRenderer") {
            title = Lockups.path(header, "pageTitle") as? String
            let model = Lockups.path(header, "content", "pageHeaderViewModel", "metadata", "contentMetadataViewModel", "metadataRows") as? [[String: Any]] ?? []
            let parts = model.flatMap { ($0["metadataParts"] as? [[String: Any]] ?? []) }
            let texts = parts.compactMap { Lockups.path($0, "text", "content") as? String }
            let avatarText = parts.compactMap { Lockups.path($0, "avatarStack", "avatarStackViewModel", "text", "content") as? String }.first
            count = texts.first(where: Self.countsVideos)
            owner = avatarText.map { $0.hasPrefix("by ") ? String($0.dropFirst(3)) : $0 }
                ?? texts.first { !Self.countsVideos($0) && !$0.contains("view") && !$0.hasPrefix("Updated") && !$0.hasPrefix("Last updated") && !["Playlist", "Public", "Private", "Unlisted", "Course"].contains($0) }
        }
        if title?.isEmpty != false { title = Lockups.path(response, "metadata", "playlistMetadataRenderer", "title") as? String }
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        let trimmedOwner = owner?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PlaylistDetails(title: title, owner: trimmedOwner?.isEmpty == false ? trimmedOwner : nil, count: count)
    }

    private static func countsVideos(_ text: String) -> Bool { PlaylistTotals.videoCount(text) != nil }
}

/// The sums and choices a playlist's numbered page makes, kept here so they can be checked without a window.
public enum PlaylistTotals {
    /// "16 videos", "1 video", "1,234 videos" → the number; "No videos" → 0. Anything else → nil.
    public static func videoCount(_ text: String?) -> Int? {
        guard let text = text?.trimmingCharacters(in: .whitespaces) else { return nil }
        if ["no videos", "no episodes", "no lessons"].contains(text.lowercased()) { return 0 }
        // Podcasts count episodes and courses lessons, where other playlists count videos.
        guard let match = text.range(of: #"^[\d,.\u{202F}\u{00A0} ]+\s?(videos?|episodes?|lessons?)$"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return Int(text[match].filter(\.isNumber))
    }

    /// The playlist's running time from the durations known so far: "4 h 12 min", "42 min", "3 h". `complete` is false while some
    /// videos have no known length (live, or not loaded yet), and the sum then reads "at least …". Nil when no length is known.
    public static func duration(_ durations: [Double?], complete: Bool) -> String? {
        let known = durations.compactMap { $0 }.filter { $0.isFinite && $0 > 0 && $0 < 1e7 }
        guard !known.isEmpty else { return nil }
        let unknown = !complete || known.count < durations.count
        let minutes = max(1, Int((known.reduce(0, +) / 60).rounded()))
        let hours = minutes / 60, rest = minutes % 60
        let text = hours == 0 ? "\(rest) min" : rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
        return unknown ? "at least " + text : text
    }

    /// How far you've got with one video of the playlist.
    public enum Progress: Equatable, Sendable {
        case unwatched
        /// Started, not finished, last played at this time.
        case partial(Date)
        case watched(Date)
    }

    /// Where "Continue from #N" should start (zero-based), or nil when there's nothing to continue: the video of the playlist
    /// you played last, if you left it unfinished; if you finished it, the next one after it you haven't finished. Nil when
    /// nothing has been played, or everything after the last one played is finished too.
    public static func continueIndex(_ progress: [Progress]) -> Int? {
        var latest: (index: Int, date: Date, partial: Bool)?
        for (index, state) in progress.enumerated() {
            switch state {
            case .unwatched: continue
            case .partial(let date): if latest == nil || date > latest!.date { latest = (index, date, true) }
            case .watched(let date): if latest == nil || date > latest!.date { latest = (index, date, false) }
            }
        }
        guard let latest else { return nil }
        if latest.partial { return latest.index }
        return progress.indices.dropFirst(latest.index + 1).first { if case .watched = progress[$0] { false } else { true } }
    }

    /// Playing the playlist from `index`: that video now, then the rest of the playlist in order, then what was already queued
    /// (each video once), up to `limit` queued.
    public static func playOrder(_ videos: [FeedVideo], from index: Int, queued: [FeedVideo], limit: Int) -> (first: FeedVideo, queue: [FeedVideo])? {
        guard videos.indices.contains(index) else { return nil }
        let first = videos[index]
        var seen: Set<String> = [first.id]
        let queue = (videos[(index + 1)...] + queued).filter { seen.insert($0.id).inserted }
        return (first, Array(queue.prefix(max(0, limit))))
    }

    /// A shuffled order from a seed: the same seed always gives the same order, so it can be checked.
    public static func shuffled<Element>(_ items: [Element], seed: UInt64) -> [Element] {
        var generator = SeededGenerator(seed: seed)
        return items.shuffled(using: &generator)
    }
}

/// SplitMix64: small, fast and fully determined by its seed.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
