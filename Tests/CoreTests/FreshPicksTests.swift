import Foundation
import Testing
@testable import TubeCore

@Suite struct FreshPicksTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func channel(_ letter: Character) -> String { "UC" + String(repeating: letter, count: 22) }
    private func id(_ n: Int) -> String { String(format: "v%010d", n) }
    private func video(_ n: Int, _ channelID: String, days: Double? = 3, views: String? = "100K views", duration: Double? = 600,
                       live: Bool? = nil, members: Bool? = nil, title: String = "A video") -> FeedVideo {
        FeedVideo(id: id(n), title: title, channelID: channelID, channelTitle: channelID, duration: duration,
                  timestamp: days.map { Self.now.timeIntervalSince1970 - $0 * 86_400 }, membersOnly: members, live: live, views: views)
    }
    private func watched(_ n: Int, _ channelID: String, hoursAgo: Double, seconds: Double = 300, completed: Bool = false, duration: Double = 600) -> WatchRecord {
        WatchRecord(video: video(n, channelID, duration: duration), seconds: seconds, completed: completed,
                    updatedAt: Self.now.addingTimeInterval(-hoursAgo * 3_600))
    }
    private func seed(_ n: Int, _ channelID: String) -> FreshPicks.Seed { FreshPicks.Seed(videoID: id(n), channelID: channelID) }

    // MARK: Seeds

    private var history: [WatchRecord] {
        let (a, b, c, d, e) = (channel("a"), channel("b"), channel("c"), channel("d"), channel("e"))
        return [watched(1, a, hoursAgo: 1), watched(2, a, hoursAgo: 2), watched(3, b, hoursAgo: 3),
                watched(4, c, hoursAgo: 4, seconds: 20),                  // barely started
                watched(5, c, hoursAgo: 5, seconds: 50, duration: 90),    // under two minutes long
                watched(6, d, hoursAgo: 6, completed: true),
                watched(7, e, hoursAgo: 30), watched(8, e, hoursAgo: 31), watched(9, e, hoursAgo: 32), watched(10, e, hoursAgo: 33),
                watched(11, b, hoursAgo: 40)]
    }

    @Test func halfTheSeedsAreTheLatestThenTheChannelsWatchedMostThenTheRest() {
        let seeds = FreshPicks.seeds(history: history.shuffled(), limit: 6, now: Self.now)
        #expect(seeds.map(\.videoID) == [1, 3, 6, 7, 2, 8].map(id))
        #expect(FreshPicks.seeds(history: history, limit: 2, now: Self.now).map(\.videoID) == [1, 7].map(id))
    }

    @Test func everyVideoWatchedProperlyCountsOnce() {
        let all = FreshPicks.seeds(history: history, limit: 20, now: Self.now).map(\.videoID)
        #expect(Set(all) == Set([1, 2, 3, 6, 7, 8, 9, 10, 11].map(id)) && all.count == 9)
        #expect(FreshPicks.seeds(history: [], now: Self.now).isEmpty)
        #expect(FreshPicks.seeds(history: history, limit: 0, now: Self.now).isEmpty)
    }

    // MARK: Ranking

    /// Two seeds: x is suggested beside both, and everything that must be left out is beside the first.
    private var lists: [(seed: FreshPicks.Seed, related: [FeedVideo])] {
        let (a, b, f, w, x, y, z) = (channel("a"), channel("b"), channel("f"), channel("w"), channel("x"), channel("y"), channel("z"))
        let both = video(100, x, days: 10, views: "50K views")
        return [(seed(901, a), [video(101, y, days: 2, views: "500K views"), both, video(102, z, days: 400, views: "90M views"),
                                video(103, f, days: 1, views: "1M views"), video(104, a, days: 1, views: "1M views"),
                                video(105, y, days: 1, views: "20K views"), video(106, y, days: 1, views: "30K views"),
                                video(107, w, duration: 45), video(108, w, live: true), video(109, w, members: true),
                                video(110, w, title: "Spoilers inside"), video(111, w, days: 1, views: "200 views"), video(902, w), video(112, w)]),
                (seed(902, b), [both, video(120, z, days: 5, views: "10K views"), video(111, w, days: 1, views: "200 views")]),
                (seed(901, a), [video(130, z, days: 1)])]
    }
    private func ranked(hidden: Set<String> = []) -> [FreshPicks.Item] {
        FreshPicks.rank(lists, followed: [channel("f")], excluded: [id(112)], hiddenChannels: hidden, now: Self.now)
    }

    @Test(arguments: [(107, "too short"), (108, "live"), (109, "members only"), (112, "already watched"),
                      (902, "a seed itself"), (130, "beside a seed listed twice")])
    func leftOut(_ n: Int, _ why: String) {
        #expect(!ranked().contains { $0.id == id(n) }, "\(why)")
    }

    @Test func newAndPopularComesFirstAndAgeOutweighsViews() throws {
        let ids = ranked().map(\.id)
        #expect(ids.first == id(101))
        let thisWeek = try #require(ids.firstIndex(of: id(120))), lastYear = try #require(ids.firstIndex(of: id(102)))
        #expect(thisWeek < lastYear, "10,000 views this week over 90 million last year")
    }

    @Test func aVideoBesideTwoSeedsCountsAgainstTheOneThatListsItHigher() throws {
        let shared = try #require(ranked().first { $0.id == id(100) })
        #expect(shared.seedCount == 2 && shared.seedID == id(902))
    }

    @Test func followedChannelsAndTheSeedsOwnAreFamiliar() throws {
        let picks = ranked()
        let followed = try #require(picks.first { $0.id == id(103) }), own = try #require(picks.first { $0.id == id(104) })
        let new = try #require(picks.first { $0.id == id(101) })
        #expect(followed.familiar && own.familiar && !new.familiar)
        #expect(followed.score < new.score, "a familiar channel gives way, even with twice the views")
    }

    @Test func atMostTwoFromAChannelAndNoneFromAHiddenOne() {
        let y = channel("y")
        #expect(ranked().filter { $0.video.channelID == y }.count == 2)
        #expect(!ranked(hidden: [y]).contains { $0.video.channelID == y })
    }

    @Test func noSeedFamiliarChannelOrOldVideoTakesOver() {
        // Twenty suggestions beside each of four seeds, every one from its own channel. The first seed's are all from followed
        // channels and hugely popular; the second's are all old.
        let lists = (0..<4).map { s in
            (seed: seed(950 + s, channel(Character(UnicodeScalar(UInt8(97 + s))))), related: (0..<20).map { i in
                video(1_000 + s * 100 + i, "UC" + String(format: "%022d", 1_000 + s * 100 + i), days: s == 1 ? 200 : Double(i % 9),
                      views: s == 0 ? "5M views" : "100K views")
            })
        }
        let picks = FreshPicks.rank(lists, followed: Set(lists[0].related.map(\.channelID)), excluded: [], now: Self.now, limit: 20)
        #expect(picks.count == 20)
        #expect(picks.filter(\.familiar).count <= 5, "a quarter")
        #expect(picks.filter { $0.seedID == id(951) }.count <= 4, "a fifth older than ninety days")
        #expect(Dictionary(grouping: picks, by: \.seedID).values.allSatisfy { $0.count <= 10 }, "a fair share each")
        #expect(Set(picks.prefix(4).map(\.seedID)).count >= 2, "seeds take turns")
    }

    /// With eight seeds, a channel beside four of them is what YouTube puts next to anything, and one beside two is a close match.
    @Test func aChannelSuggestedBesideEverythingSinks() throws {
        var lists = (0..<8).map { s in (seed: seed(960 + s, channel("q")), related: [video(2_000 + s, "UC" + String(format: "%022d", 2_000 + s))]) }
        let broad = channel("g"), close = channel("h")
        for s in 0..<4 { lists[s].related.insert(video(3_000 + s % 2, broad, days: 1, views: "500K views"), at: 0) }
        for s in 4..<6 { lists[s].related.insert(video(3_100, close, days: 1, views: "500K views"), at: 0) }
        let picks = FreshPicks.rank(lists, followed: [], excluded: [], now: Self.now)
        let broadScore = try #require(picks.first { $0.video.channelID == broad }).score
        #expect(try #require(picks.first { $0.video.channelID == close }).score > 2 * broadScore)
    }

    @Test func nothingToRank() {
        #expect(FreshPicks.rank([], followed: [], excluded: [], now: Self.now).isEmpty)
        #expect(FreshPicks.rank(lists, followed: [], excluded: [], now: Self.now, limit: 0).isEmpty)
    }

    @Test(arguments: [("1.2M views", 1_200_000), ("12K views", 12_000), ("1,234 views", 1_234), ("1 view", 1), ("No views", 0), ("3B", 3e9)])
    func viewsAreRead(_ text: String, _ count: Double) { #expect(FreshPicks.views(text) == count) }

    @Test(arguments: [nil, "", "10K watching", "abc views"])
    func whatIsNotACountOfViews(_ text: String?) { #expect(FreshPicks.views(text) == nil) }

    // MARK: The row

    @Test func theRowBringsWhatHomeDoesNotShow() {
        func card(_ id: String, _ channel: String) -> FeedVideo { FeedVideo(id: id, title: id, channelID: channel, channelTitle: channel, duration: 600, timestamp: nil) }
        let home = [card("home1", "A"), card("home2", "B")]
        let picks = [card("home1", "X"), card("new1", "A"), card("new2", "C"), card("new3", "C"), card("new4", "D"), card("new5", "B")]
        #expect(FreshPicks.row(picks, besides: home, limit: 2).map(\.id) == ["new2", "new4"], "one per channel, never a video Home has")
        #expect(FreshPicks.row(picks, besides: home, limit: 5).map(\.id) == ["new2", "new4", "new1", "new5"], "Home's own channels only to fill it")
        #expect(FreshPicks.row(picks, besides: [], limit: 0).isEmpty && FreshPicks.row([], besides: home, limit: 4).isEmpty)
    }
}
