import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Watch Later's changes by themselves; what they do to its page in the app is in LibraryAccountTests.
@MainActor @Suite struct WatchLaterTests {
    let account = FakeAccount(), list: WatchLater
    init() { list = WatchLater(account: account, requests: FeedRequests { FakeFeeds() }) }

    @Test func aReadCountsOnlyIfNothingChangedSinceItBegan() async {
        let before = list.revision
        #expect(list.isCurrent(before))
        list.set(.sample(1), saved: true)
        let during = list.revision
        #expect(!list.isCurrent(before) && !list.isCurrent(during))
        await until({ account.watchLaterWrites.isWaiting })
        account.watchLaterWrites.give(())
        await until({ list.changing.isEmpty })
        #expect(!list.isCurrent(before) && !list.isCurrent(during) && list.isCurrent(list.revision))
    }

    @Test func aRefusedReadIsAskedForOnceTheLastChangeIsDone() async {
        var again = 0
        list.tell = { if case .readAgain = $0 { again += 1 } }
        list.set(.sample(1), saved: true); list.set(.sample(2), saved: true)
        list.overtaken()
        await until({ account.writes.count == 2 })
        account.watchLaterWrites.give(())
        await until({ list.changing.count == 1 })
        #expect(again == 0)
        account.watchLaterWrites.fail()
        await until({ list.changing.isEmpty })
        #expect(again == 1 && list.page.videos.count == 1)
    }

    /// Saved on a phone meanwhile, a video counts as not in the list only until it's read again.
    @Test func theListIsLookedThroughAgainAfterAnHour() async {
        let feeds = FakeFeeds(), start = Date(timeIntervalSince1970: 1_800_000_000)
        var now = start
        let list = WatchLater(account: account, requests: FeedRequests { feeds }, now: { now })
        async let first = list.hasBelow(FeedVideo.sample(1).id)
        await until({ feeds.watchLater.isWaiting })
        feeds.watchLater.give([.sample(2)])
        #expect(await !first)
        now = start + 3600
        #expect(await !list.hasBelow(FeedVideo.sample(1).id) && feeds.watchLater.asked == 1)
        now = start + 3601
        async let later = list.hasBelow(FeedVideo.sample(1).id)
        await until({ feeds.watchLater.isWaiting })
        feeds.watchLater.give([.sample(1), .sample(2)])
        #expect(await later)
    }

    @Test func aChangeForTheLastAccountCountsForNothing() async throws {
        var told = 0
        list.tell = { _ in told += 1 }
        list.set(.sample(1), saved: true)
        await until({ account.watchLaterWrites.isWaiting })
        list.set(.sample(1), saved: false)
        list.reset()
        #expect(list.changing.isEmpty && !list.wants(FeedVideo.sample(1).id))
        // The new account saves the same video before the old answer comes.
        list.set(.sample(1), saved: true)
        await until({ account.writes.count == 2 })
        await account.watchLaterWrites.giveLate(())
        #expect(told == 0 && list.page.videos.isEmpty && list.changing.count == 1)
        account.watchLaterWrites.give(())
        await until({ list.changing.isEmpty })
        #expect(told == 1 && list.page.videos == [.sample(1)] && account.writes.count == 2)
    }
}
