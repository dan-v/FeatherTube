import Foundation
import Testing
import TubeCore

@Suite struct FeedMergeRulesTests {
    @Test func feedMerge() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func video(_ id: String, channel: String = "UCa", daysAgo: Double?) -> FeedVideo {
            FeedVideo(id: id, title: "Video \(id)", channelID: channel, channelTitle: "C", duration: 60,
                      timestamp: daysAgo.map { now.timeIntervalSince1970 - $0 * 86_400 })
        }
        let existing = [video("aaaaaaaaaaa", daysAgo: 1), video("bbbbbbbbbbb", daysAgo: 3), video("ccccccccccc", daysAgo: 20),
                        video("ddddddddddd", channel: "UCgone", daysAgo: 2), video("eeeeeeeeeee", daysAgo: nil)]
        let fresh = [video("fffffffffff", daysAgo: 0), FeedVideo(id: "aaaaaaaaaaa", title: "Renamed", channelID: "UCa", channelTitle: "C", duration: 60,
                                                                  timestamp: now.timeIntervalSince1970 - 86_400)]
        let merged = FeedMerge.merge(fresh, into: existing, followed: ["UCa"], now: now)
        #expect(merged.map(\.id) == ["fffffffffff", "aaaaaaaaaaa", "bbbbbbbbbbb"], "Older recent videos stay; stale, unfollowed and undated ones go")
        #expect(merged[1].title == "Renamed", "Fresh data replaces cached entries")
        // Paging Latest: 75 of 100 is enough after a short while; after time away, on until it reaches back, at most 300.
        let page = (0..<80).map { video(String(format: "p%010d", $0), daysAgo: Double($0) / 40) }   // the oldest about two days ago
        #expect(FeedMerge.readsOn(Array(page.prefix(50)), limit: 100, reachingBack: nil) && !FeedMerge.readsOn(page, limit: 100, reachingBack: nil))
        #expect(!FeedMerge.readsOn(page, limit: 100, reachingBack: now.timeIntervalSince1970 - 86_400), "a day ago is covered")
        #expect(FeedMerge.readsOn(page, limit: 100, reachingBack: now.timeIntervalSince1970 - 5 * 86_400), "five days ago isn't")
        let full = (0..<300).map { video(String(format: "q%010d", $0), daysAgo: Double($0) / 400) }
        #expect(!FeedMerge.readsOn(full, limit: 100, reachingBack: now.timeIntervalSince1970 - 30 * 86_400), "never past what Latest keeps")
        let stream = FeedVideo(id: "livestream1", title: "On", channelID: "UCa", channelTitle: "C", duration: nil, timestamp: now.timeIntervalSince1970 - 86_400, live: true)
        #expect(FeedMerge.merge([stream], into: [], followed: ["UCa"], now: now)[0].live == true, "Listed live, it's live")
        #expect(FeedMerge.merge([], into: [stream], followed: ["UCa"], now: now)[0].live == nil, "No longer listed, it ended: no LIVE days later")
        #expect(FeedMerge.merge(fresh, into: existing, followed: ["UCa"], now: now, limit: 2).count == 2)
        let undated = FeedMerge.merge([video("ggggggggggg", daysAgo: nil), video("hhhhhhhhhhh", daysAgo: 1)], into: [], followed: [], now: now)
        #expect(undated.map(\.id) == ["hhhhhhhhhhh", "ggggggggggg"], "Fresh undated videos sort after dated ones")
    }
}
