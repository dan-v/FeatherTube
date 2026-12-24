import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// A channel's Live, Playlists and About tabs, and its videos in another order.
@MainActor @Suite struct ChannelPagesTests {
    let pages = ChannelPages(), channel = Channel.sample(1)

    /// YouTube sends a page with nothing on it and more behind it: the list goes on, when asked.
    @Test func anEmptyPageOfAnotherOrderWaitsForLoadMore() async {
        let list = pages.uploads(of: channel.id, by: .popular), later = Answer<FeedPage>()
        pages.fetchSortedUploads = { _, _ in
            FeedPage(videos: [.sample(1)], more: { FeedPage(videos: [], more: { try await later() }) })
        }
        pages.load(.popular, of: channel)
        await until({ list.read != nil })
        list.loadMore()
        await until({ !list.loadingMore })
        #expect(list.more != nil && list.manualContinuation)
        list.loadMore()
        #expect(!list.loadingMore, "scrolling doesn't run through empty pages")
        list.loadMore(retry: true)
        await until({ later.isWaiting })
        later.give(FeedPage(videos: [.sample(1), .sample(2)], more: nil))
        await until({ !list.loadingMore })
        #expect(list.videos == [.sample(1), .sample(2)] && list.more == nil && !list.manualContinuation)
    }

    @Test func anotherOrderPagesAndIsReadAgain() async {
        let first = Answer<FeedPage>(), second = Answer<FeedPage>()
        pages.fetchSortedUploads = { _, _ in try await first() }
        pages.load(.popular, of: channel); pages.load(.popular, of: channel)
        let list = pages.uploads(of: channel.id, by: .popular)
        await until({ first.isWaiting })
        #expect(first.asked == 1 && list.refreshing)
        first.give(FeedPage(videos: [.sample(1)], more: { try await second() }))
        await until({ !list.refreshing })
        pages.load(.popular, of: channel)
        #expect(!list.refreshing && list.videos == [.sample(1)], "kept for the session")
        list.loadMore()
        await until({ second.isWaiting })
        second.fail()
        await until({ list.moreError != nil })
        list.loadMore()
        #expect(!list.loadingMore, "only Try Again asks again")
        list.loadMore(retry: true)
        await until({ second.isWaiting })
        // Read again meanwhile: the old list's next page isn't added to the new one.
        pages.load(.popular, of: channel, force: true)
        await until({ first.isWaiting })
        first.give(FeedPage(videos: [.sample(5)], more: nil))
        await until({ !list.refreshing })
        second.give(FeedPage(videos: [.sample(2)], more: nil))
        try? await Task.sleep(for: .milliseconds(5))
        #expect(list.videos == [.sample(5)] && !list.loadingMore)
    }

    @Test func aFailedLiveTabSaysSoAndIsAskedAgain() async {
        let streams = Answer<[FeedVideo]>()
        pages.fetchStreams = { _ in try await streams() }
        let live = pages.streams(of: channel.id)
        pages.load(.live, of: channel)
        await until({ streams.isWaiting }); streams.fail()
        await until({ !live.refreshing })
        #expect(live.error != nil && live.read == nil)
        pages.load(.live, of: channel)
        await until({ streams.isWaiting }); streams.give([.sample(3)])
        await until({ !live.refreshing })
        #expect(live.error == nil)
    }

    @Test func liveIsReadAgainAfterFifteenMinutesAndPlaylistsAreKept() async {
        var time = Date(timeIntervalSince1970: 1_800_000_000), streams = 0, playlists = 0
        let pages = ChannelPages(now: { time })
        pages.fetchStreams = { _ in streams += 1; return [] }
        pages.fetchPlaylists = { _ in playlists += 1; return [] }
        func visit() async {
            pages.load(.live, of: channel); pages.load(.playlists, of: channel)
            await until({ !pages.loading })
        }
        await visit(); await visit()
        #expect(streams == 1 && playlists == 1, "nothing is an answer")
        time += 901
        await visit()
        #expect(streams == 2 && playlists == 1)
        pages.forget(channel.id)
        await visit()
        #expect(streams == 3 && playlists == 2)
    }

    @Test func aRefreshReadsTheTabOrOrderOnScreen() async {
        var asked: [String] = []
        pages.fetchPlaylists = { _ in asked.append("playlists"); throw Refused() }
        pages.fetchSortedUploads = { asked.append($1.rawValue); return FeedPage(videos: [], more: nil) }
        #expect(!pages.refreshShown(channel), "its newest videos are the library's")
        pages.shownSort = (channel.id, .oldest)
        #expect(pages.refreshShown(channel) && !pages.refreshShown(.sample(2)))
        await until({ !pages.loading })
        pages.shownTab = (channel.id, .playlists)
        #expect(pages.refreshShown(channel))
        await until({ !pages.loading })
        #expect(asked == ["oldest", "playlists"] && pages.playlists.errors[channel.id] != nil && pages.playlists.values[channel.id] == nil)
    }
}
