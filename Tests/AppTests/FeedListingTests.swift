import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Which videos each page shows, and in what groups.
@Suite struct FeedListingTests {
    let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
    func ago(days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
    /// Video `n`, published that long ago.
    func video(_ n: Int, channel: Int = 1, days: Double = 0) -> FeedVideo { .sample(n, channel: .sample(channel), timestamp: ago(days: days).timeIntervalSince1970) }
    func id(_ n: Int) -> String { FeedVideo.sample(n).id }
    func shown(_ listing: FeedListing) -> [[String]] { listing.sections.map { $0.videos.map(\.id) } }

    static let feeds: [Route] = [.latest, .home, .channel(Channel.sample(1).id)], own: [Route] = [.watchLater, .history, .playlist("PLmadeup")]

    // MARK: What's left out

    /// Dismissed videos leave the feeds; your own lists and what you search for keep them.
    @Test(arguments: feeds + own + [.search()]) func aDismissedVideoLeavesTheFeedsOnly(route: Route) {
        let videos = [video(1), video(2)]
        let stays = !Self.feeds.contains(route)
        #expect(FeedListing(route: route, source: videos, columns: 4, dismissed: [id(1)], now: now).videos.map(\.id) == (stays ? [id(1), id(2)] : [id(2)]))
        #expect(FeedListing.keepsDismissed(route) == stays)
        #expect(FeedListing(route: route, source: videos, columns: 4, showsDismissed: true, dismissed: [id(1)], now: now).videos.count == 2, "Show Dismissed Videos")
    }

    /// A video that's private or removed goes from search too. Your own lists keep it: it's what you put there.
    @Test(arguments: feeds + own + [.search()]) func aRemovedVideoStaysInYourOwnLists(route: Route) {
        let listing = FeedListing(route: route, source: [video(1), video(2)], columns: 4, gone: [id(1)], now: now)
        #expect(listing.videos.map(\.id) == (Self.own.contains(route) ? [id(1), id(2)] : [id(2)]))
    }

    /// Hidden from recommendations, which only Home is: a channel you follow is still in Latest.
    @Test(arguments: feeds + own + [.search()]) func aHiddenChannelLeavesHomeOnly(route: Route) {
        let listing = FeedListing(route: route, source: [video(1), video(2)], columns: 4, isHidden: { $0 == Channel.sample(1).id }, now: now)
        #expect(listing.isEmpty == (route == .home) && listing.videos.count == (route == .home ? 0 : 2))
    }

    @Test func aChannelsPageHoldsItsOwnVideosOnceEach() {
        let listing = FeedListing(route: .channel(Channel.sample(2).id), source: [video(1), video(2, channel: 2), video(3, channel: 2), video(2, channel: 2)], columns: 4, now: now)
        #expect(shown(listing) == [[id(2), id(3)]] && listing.sections[0].title.isEmpty)
    }

    // MARK: Latest

    @Test func latestIsInDaysWithBurstsFolded() {
        let burst = [video(1), video(2), video(3, channel: 2), video(4)], yesterday = [video(5, days: 1), video(6, days: 1), video(7, days: 1)]
        let folded = FeedListing(route: .latest, source: burst + yesterday, columns: 4, now: now)
        #expect(folded.sections.map(\.title) == ["Today", "Yesterday"] && shown(folded) == [[id(1), id(3)], [id(5)]])
        #expect(folded.stacks == [id(1): [id(2), id(4)], id(5): [id(6), id(7)]])
        let open = FeedListing(route: .latest, source: burst + yesterday, columns: 4, opened: [id(5), id(6), id(7)], now: now)
        #expect(shown(open) == [[id(1), id(3)], [id(5), id(6), id(7)]] && open.stacks.keys.sorted() == [id(1)], "one day's stack opens alone")
        let dismissed = FeedListing(route: .latest, source: burst, columns: 4, dismissed: [id(1)], now: now)
        #expect(shown(dismissed) == [[id(2), id(3), id(4)]] && dismissed.stacks.isEmpty, "two aren't a burst")
    }

    @Test(arguments: [Route.home, .search(), .watchLater, .playlist("PLmadeup"), .channel(Channel.sample(1).id)])
    func everythingElseKeepsItsOrder(route: Route) {
        let videos = [video(3, days: 40), video(1), video(2), video(4, days: 1)]
        let listing = FeedListing(route: route, source: videos, columns: 2, now: now)
        #expect(shown(listing) == [videos.map(\.id)] && listing.sections[0].title.isEmpty && listing.stacks.isEmpty)
    }

    // MARK: Home

    @Test func thisMacsPicksLeadHomeAsOneRow() {
        var state = PlaybackState()
        state.recordWatch(video(12, channel: 12), seconds: 300, at: now)
        let account = [video(1), video(2)]
        func home(_ source: [FeedVideo], columns: Int = 2) -> FeedListing {
            FeedListing(route: .home, source: source, columns: columns, dismissed: [id(10)], gone: [id(11)], isHidden: { $0 == Channel.sample(13).id }, state: state,
                        fresh: (10...16).map { video($0, channel: $0) }, now: now)
        }
        #expect(home(account).sections.map(\.title) == [FeedListing.fresh, FeedListing.recommended])
        #expect(shown(home(account)) == [[id(14), id(15)], [id(1), id(2)]], "not the dismissed, removed, watched or hidden")
        #expect(shown(home(account, columns: 9))[0] == [id(14), id(15), id(16)])
        #expect(home([]).isEmpty, "nothing leads a Home that hasn't loaded")
    }

    // MARK: History

    /// Unfinished videos lead, from the last two weeks, and aren't shown again in their days.
    @Test func continueWatchingLeadsHistory() {
        var state = PlaybackState()
        for (n, days) in [(1, 20.0), (2, 1), (3, 0.2), (4, 0.1), (5, 0)] { state.recordWatch(video(n, days: 90), seconds: n == 4 ? 600 : 120, completed: n == 4, at: ago(days: days)) }
        func history(columns: Int = 4, dismissed: Set<String> = [], query: String = "") -> FeedListing {
            FeedListing(route: .history, source: state.history.map(\.video), columns: columns, dismissed: dismissed, state: state, watched: true,
                        resumable: [id(5), id(3), id(2), id(1)], query: query, now: now)
        }
        #expect(history().sections.map(\.title) == [FeedListing.resuming, "Today", "This month"], "by when you watched, not when it was published")
        #expect(shown(history()) == [[id(5), id(3), id(2)], [id(4)], [id(1)]])
        #expect(shown(history(columns: 1)) == [[id(5)], [id(4), id(3)], [id(2)], [id(1)]], "one row")
        #expect(shown(history(dismissed: [id(5)])) == [[id(3), id(2)], [id(5), id(4)], [id(1)]], "a dismissed one doesn't lead, but it's still history")
        #expect(history(query: "video 3").sections == [.init(title: "Today", videos: [video(3, days: 90)])], "searching, nothing is moved up")
        #expect(history(query: "channel 1").videos.count == 5 && history(query: "nothing like it").isEmpty)
    }

    /// The account's own history comes in YouTube's order, with no places to resume here.
    @Test func theAccountsHistoryIsOneList() {
        let listing = FeedListing(route: .history, source: [video(2, days: 3), video(1)], columns: 4, resumable: [id(1)], now: now)
        #expect(shown(listing) == [[id(2), id(1)]] && listing.sections[0].title.isEmpty)
    }
}
