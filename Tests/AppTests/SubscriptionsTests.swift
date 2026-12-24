import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The channels followed by themselves; what they do to the pages is in LibraryAccountTests.
@MainActor @Suite struct SubscriptionsTests {
    let feeds = FakeFeeds(), account = FakeAccount(), list: Subscriptions
    init() {
        let feeds = feeds
        list = Subscriptions(account: account, requests: FeedRequests(makeResolver: { feeds }))
    }
    private func read(_ channels: [Channel]) async {
        list.sync()
        await until({ feeds.subscriptions.isWaiting })
        feeds.subscriptions.give(channels)
        await until({ !list.syncing })
    }

    @Test func aReadSaysWhoLeftAndKeepsPicturesItCameWithout() async {
        var left: [Channel] = [], joined: [Bool] = []
        list.tell = { if case .read(let gone, let new) = $0 { left += gone; joined.append(new) } }
        let pictured = Channel(id: Channel.sample(2).id, title: "Channel 2", avatarURL: URL(string: "https://example.test/avatar.jpg"))
        await read([pictured, .sample(1), .sample(1)])
        #expect(list.channels == [.sample(1), pictured], "by name, each once")
        await read([.sample(2), .sample(1)])
        #expect(list.channels == [.sample(1), pictured] && left.isEmpty)
        await read([.sample(2), .sample(3)])
        #expect(left == [.sample(1)] && list[Channel.sample(1).id] == nil)
        await read([.sample(3)])
        #expect(left == [.sample(1), pictured] && joined == [false, false, true, false], "nobody is new to a first list: nothing was read without one")
    }

    @Test func anEmptyAnswerKeepsTheListAndOnlySaysSoWhenAskedFor() async {
        var failures = 0
        list.tell = { if case .failed = $0 { failures += 1 } }
        list.syncIfMissing()
        await until({ feeds.subscriptions.isWaiting })
        feeds.subscriptions.fail()
        await until({ !list.syncing })
        list.syncIfMissing(); list.syncIfDue()
        #expect(failures == 0 && !list.syncing, "it waits before trying on its own again")
        await read([.sample(1)])
        await read([])
        #expect(failures == 1 && list.channels == [.sample(1)])
    }

    /// ⌘Z before YouTube has answered.
    @Test func theNewestWishFollowsTheChangeOnItsWay() async {
        let channel = Channel.sample(1)
        func answer(_ taken: Bool = true) async {
            await until({ account.subscriptionWrites.isWaiting })
            if taken { account.subscriptionWrites.give(()) } else { account.subscriptionWrites.fail() }
        }
        list.change(channel, subscribed: true); list.change(channel, subscribed: false)
        #expect(!list.wants(channel.id))
        await answer(); await answer()
        await until({ list.changing.isEmpty })
        #expect(list.channels.isEmpty && account.writes.map(\.added) == [true, false])
        list.change(channel, subscribed: true); list.change(channel, subscribed: false); list.change(channel, subscribed: true)
        await answer()
        await until({ list.changing.isEmpty })
        #expect(list.channels == [channel] && account.writes.count == 3, "wanted as it came out")
        list.change(channel, subscribed: false); list.change(channel, subscribed: true)
        await answer(false)
        await until({ list.changing.isEmpty })
        #expect(list.wants(channel.id) && account.writes.count == 4, "refused, it's as it was")
    }

    @Test func aChangeForTheLastAccountCountsForNothing() async throws {
        list.belong(to: "one", fingerprint: nil)
        var told = 0
        list.tell = { _ in told += 1 }
        list.change(.sample(1), subscribed: true); list.change(.sample(1), subscribed: false); list.sync()
        await until({ account.subscriptionWrites.isWaiting && feeds.subscriptions.isWaiting })
        list.reset(); list.belong(to: "another", fingerprint: nil)
        account.subscriptionWrites.give(()); feeds.subscriptions.give([.sample(2)])
        try await Task.sleep(for: .milliseconds(5))
        #expect(told == 0 && list.channels.isEmpty && !list.syncing && list.changing.isEmpty && account.writes.count == 1)
    }

    @Test func aChannelsOwnPageFillsInOnlyOneThatIsFollowed() throws {
        try list.restore([.sample(1)], merge: false)
        list.update(Channel(id: Channel.sample(1).id, title: "Renamed")); list.update(.sample(2))
        #expect(list.channels.map(\.title) == ["Renamed"])
        #expect(throws: AppFailure.self) { try list.restore([Channel(id: "bad", title: "")], merge: false) }
        #expect(list.channels.count == 1)
    }
}
