import Testing
import TubeCore

@Suite struct ChannelStackTests {
    @Test func channelStacks() {
        func video(_ id: String, _ channel: String) -> FeedVideo { FeedVideo(id: id, title: id, channelID: channel, channelTitle: channel, duration: 60, timestamp: nil) }
        let day = [video("a1", "A"), video("b1", "B"), video("a2", "A"), video("c1", "C"), video("a3", "A"), video("b2", "B"), video("a4", "A")]
        let collapsed = ChannelStacks.collapse(day)
        #expect(collapsed.videos.map(\.id) == ["a1", "b1", "c1", "b2"], "A's burst folds into its newest; two from B stay")
        #expect(collapsed.hidden == ["a1": ["a2", "a3", "a4"]])
        let open = ChannelStacks.collapse([video("a0", "A")] + day.dropFirst(), opened: ["a1", "a2", "a3", "a4"])
        #expect(open.videos.count == day.count && open.hidden.isEmpty, "An opened stack shows every video in place, though its first is another now")
        #expect(ChannelStacks.collapse([video("x", ""), video("y", ""), video("z", "")]).videos.count == 3, "Unknown channels never stack")
    }
}
