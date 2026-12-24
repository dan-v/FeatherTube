import AppKit
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// What a channel's page says of the tab or order on show, and not of another.
@MainActor @Suite struct ShownListTests {
    let feeds = FakeFeeds(), channel = Channel.sample(1), popular = Answer<FeedPage>()

    /// The channel's page on Popular, with three videos and, unless they're all, more behind them.
    private func onPopular(all: Bool = false) async -> PageStage {
        let app = AppModel.quiet(feeds: feeds), popular = popular
        app.library.channelPages.fetchSortedUploads = { _, _ in try await popular() }
        app.navigator.browseChannel(channel)
        await until({ feeds.channel.isWaiting })
        feeds.channel.give(ChannelFeed(channel: channel, videos: [.sample(1), .sample(2)]))
        let stage = PageStage(app)
        app.navigator.channelTabRequest = .init(channel: channel.id, tab: .videos, sort: .popular)
        await until({ stage.layOut(); return popular.isWaiting })
        var first = FeedPage(videos: [.sample(5), .sample(6), .sample(7)], more: nil)
        if !all { first.more = { try await popular() } }
        popular.give(first)
        await until({ stage.layOut(); return stage.grid?.videos.count == 3 })
        return stage
    }
    /// How far down the page its cards begin: a banner puts them lower.
    private func top(_ stage: PageStage) -> CGFloat? {
        stage.layOut()
        return stage.grid.flatMap { grid in stage.scroll?.documentView.map { grid.convert(grid.bounds, to: $0).minY } }
    }

    @Test func aRefreshThatFailsIsSaidOverThatOrdersCards() async throws {
        let stage = await onPopular(all: true), app = stage.app, plain = try #require(top(stage))
        app.library.refreshCurrent()
        await until({ popular.isWaiting })
        popular.fail(AppFailure(message: "YouTube said no."))
        await until({ top(stage) ?? 0 > plain + 30 }, "a banner over them")
        #expect(stage.grid?.videos.count == 3)
        app.navigator.channelTabRequest = .init(channel: channel.id, tab: .videos, sort: .latest)
        await until({ stage.layOut(); return stage.grid?.videos.count == 2 })
        #expect(top(stage) == plain, "nothing is wrong with the newest")
        // And the other way round.
        app.library.refresh(channelID: channel.id)
        await until({ feeds.channel.isWaiting })
        feeds.channel.fail(AppFailure(message: "YouTube said no."))
        await until({ top(stage) ?? 0 > plain + 30 })
        app.library.channelPages.uploads(of: channel.id, by: .popular).error = nil
        app.navigator.channelTabRequest = .init(channel: channel.id, tab: .videos, sort: .popular)
        await until({ stage.layOut(); return stage.grid?.videos.count == 3 })
        #expect(top(stage) == plain)
    }

    @Test func withEveryCardDismissedThereIsStillMoreToLoad() async {
        /// How long the page is once its cards have gone. Until the message is laid out, which is 320 pt by itself, the page guesses.
        func length(all: Bool) async -> CGFloat {
            let stage = await onPopular(all: all)
            stage.app.edits.dismiss([.sample(5), .sample(6), .sample(7)])
            func length() -> CGFloat { stage.layOut(); return stage.grid == nil ? stage.scroll?.documentView?.frame.height ?? 0 : 0 }
            await until({ length() > 320 }, "the message")
            return length()
        }
        let whole = await length(all: true), longer = await length(all: false)
        #expect(longer >= whole + 40, "Load More")
    }

    /// Playlists and About fail like the lists of videos.
    @Test func aTabWithoutVideosSaysItsOwnToo() async {
        let library = Library(cacheURL: TestMedia.folder.appending(path: "\(UUID()).json"), account: FakeAccount(), makeResolver: { FakeFeeds() })
        var playlists = [Playlist(id: "PLone", title: "One")]
        library.channelPages.fetchPlaylists = { _ in if playlists.isEmpty { throw AppFailure(message: "YouTube said no.") }; return playlists }
        let shown = ShownList(library: library, page: channel.id, tab: .playlists)
        #expect(shown.loading && shown.isEmpty(FeedListing()))
        library.channelPages.load(.playlists, of: channel)
        await until({ !shown.loading })
        #expect(!shown.isEmpty(FeedListing()) && shown.failure == nil && shown.continued == nil)
        playlists = []
        library.channelPages.load(.playlists, of: channel, force: true)
        await until({ !shown.loading })
        #expect(!shown.isEmpty(FeedListing()) && shown.failure?.message == "YouTube said no.")
        #expect(ShownList(library: library, page: channel.id).failure == nil && ShownList(library: library, page: channel.id, tab: .about).failure == nil)
        shown.dismissFailure()
        #expect(shown.failure == nil)
    }
}
