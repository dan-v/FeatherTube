import Foundation

public enum ChannelOrder {
    /// Each channel's newest upload in the feed (seconds since 1970); undated uploads don't count.
    public static func newestUploads(_ feed: [FeedVideo]) -> [String: Double] {
        var newest: [String: Double] = [:]
        for video in feed { if let time = video.timestamp, time > newest[video.channelID] ?? -.infinity { newest[video.channelID] = time } }
        return newest
    }

    /// The `limit` channels with the newest uploads in the feed, newest first; a channel with none in it isn't one of them.
    public static func recent(_ channels: [Channel], newest: [String: Double], limit: Int) -> [Channel] {
        Array(byRecentUpload(channels.filter { newest[$0.id] != nil }, newest: newest).prefix(max(0, limit)))
    }

    /// Most recent upload first; channels with none in the feed after them, alphabetical (the order they come in).
    public static func byRecentUpload(_ channels: [Channel], newest: [String: Double]) -> [Channel] {
        channels.enumerated().sorted { a, b in
            let (ta, tb) = (newest[a.element.id] ?? -.infinity, newest[b.element.id] ?? -.infinity)
            return ta != tb ? ta > tb : a.offset < b.offset
        }.map(\.element)
    }
}
