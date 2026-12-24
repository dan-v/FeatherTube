import Foundation
import Testing
import TubeCore

@Suite struct ChannelUploadTests {
    /// Later pages of a channel's videos lost how exact their dates are.
    @Test func aRowOnItsChannelsPageKeepsAllItSaid() {
        let channel = Channel(id: "UC" + String(repeating: "a", count: 22), title: "Its channel", avatarURL: URL(string: "https://yt3.ggpht.com/1"))
        func row(_ channelID: String, _ title: String, _ avatar: URL?) -> FeedVideo {
            FeedVideo(id: "aaaaaaaaaaa", title: "One", channelID: channelID, channelTitle: title, duration: 60, timestamp: 1_790_000_000, avatarURL: avatar,
                      thumbnailURL: URL(string: "https://i.ytimg.com/1.jpg"), timestampResolution: 3600, membersOnly: true, live: true, views: "1.2M views")
        }
        #expect(row("", "", nil).listed(by: channel) == row(channel.id, channel.title, channel.avatarURL))
    }

    @Test func channelUploads() {
        func video(_ id: String, _ channel: String, _ time: Double?) -> FeedVideo {
            FeedVideo(id: id, title: id, channelID: channel, channelTitle: channel, duration: 60, timestamp: time)
        }
        let old = [video("a1", "A", 100), video("b1", "B", 90)]
        let merged = [video("a2", "A", 120), video("c1", "C", 110)] + old

        let newest = ChannelOrder.newestUploads(merged + [video("d1", "D", nil)])
        #expect(newest == ["A": 120, "C": 110, "B": 90], "newest dated upload per channel")
        let channels = ["A", "B", "C", "D", "E"].map { Channel(id: $0, title: $0) }
        #expect(ChannelOrder.byRecentUpload(channels, newest: newest).map(\.id) == ["A", "C", "B", "D", "E"],
                     "most recent first, then the rest in the order given")
        #expect(ChannelOrder.recent(channels, newest: newest, limit: 2).map(\.id) == ["A", "C"], "the sidebar's few, newest first")
        #expect(ChannelOrder.recent(channels, newest: newest, limit: 6).map(\.id) == ["A", "C", "B"], "only channels with an upload in the feed")
        #expect(ChannelOrder.recent(channels, newest: [:], limit: 6).isEmpty && ChannelOrder.recent(channels, newest: newest, limit: 0).isEmpty)
        #expect(ChannelOrder.recent(channels, newest: ["A": 5, "B": 5], limit: 6).map(\.id) == ["A", "B"], "a tie keeps the given order")
    }
}
