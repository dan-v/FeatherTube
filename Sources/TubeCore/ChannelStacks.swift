import Foundation

/// A channel that posts a burst (a series, a batch of shorts-length uploads) shouldn't fill the day:
/// once it has `threshold` videos in one list, only its first (newest) stays, standing for the rest.
public enum ChannelStacks {
    /// - Parameter opened: the videos of the stacks opened so far. A burst with any of them in it stays open, whatever has come or gone since.
    /// - Returns: the videos shown, and behind which of them the others are.
    public static func collapse(_ videos: [FeedVideo], threshold: Int = 3, opened: Set<String> = []) -> (videos: [FeedVideo], hidden: [String: [String]]) {
        var counts: [String: Int] = [:], open = Set<String>()
        for video in videos where !video.channelID.isEmpty {
            counts[video.channelID, default: 0] += 1
            if opened.contains(video.id) { open.insert(video.channelID) }
        }
        var shown: [FeedVideo] = [], hidden: [String: [String]] = [:], lead: [String: String] = [:]
        for video in videos {
            let channel = video.channelID
            guard !channel.isEmpty, (counts[channel] ?? 0) >= threshold, !open.contains(channel) else { shown.append(video); continue }
            if let first = lead[channel] { hidden[first, default: []].append(video.id) }
            else { lead[channel] = video.id; shown.append(video) }
        }
        return (shown, hidden)
    }
}
