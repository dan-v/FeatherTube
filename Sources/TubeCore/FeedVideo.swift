import Foundation

public struct Channel: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let avatarURL: URL?
    /// A real channel ID, as opposed to a handle or whatever a listing or saved file happens to hold.
    public static func isValidID(_ id: String) -> Bool {
        id.range(of: "^UC[A-Za-z0-9_-]{22}$", options: .regularExpression) != nil
    }
    public var url: URL { URL(string: "https://www.youtube.com/channel/\(id)")! }
    public var videosURL: URL { URL(string: "https://www.youtube.com/channel/\(id)/videos")! }
    public init(id: String, title: String, avatarURL: URL? = nil) {
        self.id = id; self.title = title; self.avatarURL = avatarURL
    }
}

/// A video as a list gave it. To say something more of one, copy it and change that: made again field by field, it loses what's forgotten.
public struct FeedVideo: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var channelID: String
    public var channelTitle: String
    public var duration: Double?
    public internal(set) var timestamp: Double?
    /// How exact `timestamp` is when the listing only gave an age: "2 hours ago" is anywhere in the hour (3,600) up to it.
    public internal(set) var timestampResolution: Double?
    /// The channel's avatar when the listing includes it (search, Home, related), for channels
    /// the account doesn't follow; absent in older saved files.
    public var avatarURL: URL?
    /// The listing's own card-sized thumbnail (about half the bytes of the full hq720 image).
    public let thumbnailURL: URL?
    /// The listing badged it "Members only" (playable only with a channel membership). Absent in older saved files.
    public let membersOnly: Bool?
    /// Streaming now, by the listing's LIVE badge: it has no length, and its age is when it was listed. Absent in older saved files.
    public var live: Bool?
    /// The listing's own short view count ("1.2M views", "10K watching" while live), shown as given. Absent in older saved files.
    public let views: String?
    public var url: URL { URL(string: "https://www.youtube.com/watch?v=\(id)")! }
    /// Whether an entry from a saved file or backup can be used: a real video ID, and a length and date that
    /// won't trap later arithmetic. (A year-long length is still fine; JSON can spell 1e300.)
    public var isPlausible: Bool {
        guard VideoLink.validID(id) else { return false }
        func fits(_ value: Double?) -> Bool { value.map { $0.isFinite && abs($0) < 1e11 } ?? true }
        return fits(duration) && fits(timestamp)
    }
    public init(id: String, title: String, channelID: String, channelTitle: String,
                duration: Double?, timestamp: Double?, avatarURL: URL? = nil, thumbnailURL: URL? = nil,
                timestampResolution: Double? = nil, membersOnly: Bool? = nil, live: Bool? = nil, views: String? = nil) {
        self.id = id; self.title = title; self.channelID = channelID
        self.channelTitle = channelTitle; self.duration = duration; self.timestamp = timestamp
        self.avatarURL = avatarURL; self.thumbnailURL = thumbnailURL
        self.timestampResolution = timestampResolution
        self.membersOnly = membersOnly
        self.live = live
        self.views = views.map(Self.labeledViews)
    }

    /// On its channel's own page, whose rows leave the channel out.
    public func listed(by channel: Channel) -> FeedVideo {
        var video = self
        video.channelID = channel.id; video.channelTitle = channel.title; video.avatarURL = channel.avatarURL
        return video
    }

    /// The same entry no longer live: a stream listed live earlier that the latest listing didn't have, so it has ended.
    var endedLive: FeedVideo {
        var ended = self
        if live == true { ended.live = nil }
        return ended
    }

    /// This listing with the date an earlier one gave, when that one was at least as exact and this one doesn't contradict it.
    /// "1 day ago" is a day before whenever it was read, so taken as new each time it moves a video on, out of the day it came out.
    func dated(from earlier: FeedVideo?) -> FeedVideo {
        guard let earlier, earlier.live != true, live != true, let known = earlier.timestamp, let exactness = earlier.timestampResolution,
              let latest = timestamp, let window = timestampResolution, exactness <= window,
              // A tenth of slack: listings are cached for a while, ages and all.
              known > latest - window * 1.1, known <= latest + window * 0.1 else { return self }
        var dated = self
        dated.timestamp = known; dated.timestampResolution = exactness
        return dated
    }

    /// Search's rows give a bare "652K" (seen November 2026), which next to the date reads as nothing; every other list says "views".
    public static func labeledViews(_ text: String) -> String {
        text.range(of: #"^[\d.,]+\s?[KMB]?$"#, options: .regularExpression) != nil ? text + " views" : text
    }
}
