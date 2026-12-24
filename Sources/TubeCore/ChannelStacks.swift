import Foundation

/// A channel that posts a burst (a series, a batch of shorts-length uploads) shouldn't fill the day:
/// once it has `threshold` videos in one list, only its first (newest) stays, standing for the rest.
public enum ChannelStacks {
    public static func collapse(_ videos: [FeedVideo], threshold: Int = 3, expanded: Set<String> = []) -> (videos: [FeedVideo], hidden: [String: Int]) {
        var counts: [String: Int] = [:]
        for video in videos where !video.channelID.isEmpty { counts[video.channelID, default: 0] += 1 }
        var shown: [FeedVideo] = [], hidden: [String: Int] = [:], lead: [String: String] = [:]
        for video in videos {
            let channel = video.channelID
            guard !channel.isEmpty, (counts[channel] ?? 0) >= threshold, !expanded.contains(channel) else { shown.append(video); continue }
            if let first = lead[channel] { hidden[first, default: 0] += 1 }
            else { lead[channel] = video.id; shown.append(video) }
        }
        return (shown, hidden)
    }
}
