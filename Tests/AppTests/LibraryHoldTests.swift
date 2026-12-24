import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Answers that wait: nothing moves under someone who has scrolled down or is choosing videos.
extension LibraryTests {
    @Test func anAnswerThatWaitsSurvivesARetryThatFails() async throws {
        let library = library()
        library.setFeedScrolled(true)
        library.refresh()
        await give([upload(1)], to: feeds.latest, for: library)
        #expect(library.page("latest").hasNews)
        library.refresh()
        await fail(feeds.latest, for: library)
        #expect(library.page("latest").hasNews && library.videos.isEmpty)
        library.setFeedScrolled(false)
        #expect(library.videos.map(\.title) == ["Video 1"] && !library.page(library.selectedPage).hasNews)
    }

    /// The first reached back further, and has an upload the second was asked too late to see.
    @Test func twoAnswersThatWaitBothGoIn() async throws {
        let library = library()
        try library.restoreChannels([.sample(1)], merge: false)
        library.refresh()
        await give([upload(1)], to: feeds.latest, for: library)
        library.setFeedScrolled(true)
        for number in [2, 3] {
            clock.now += 1_200
            library.refresh()
            await give([upload(number, minutesAgo: 1), .sample(1)], to: feeds.latest, for: library)
            #expect(library.page("latest").hasNews && library.videos.map(\.title) == ["Video 1"])
        }
        library.setFeedScrolled(false)
        #expect(Set(library.videos.map(\.title)) == ["Video 1", "Video 2", "Video 3"])
    }

    @Test func choosingVideosHoldsAPageUntilItIsLeft() async {
        let library = library()
        library.setFeedScrolled(true)
        library.refresh()
        await give([upload(1)], to: feeds.latest, for: library)
        library.setFeedSelecting(true)
        library.setFeedScrolled(false)
        #expect(library.videos.isEmpty && library.page("latest").hasNews, "at the top, but still choosing")
        library.selection = .home
        #expect(library.videos.isEmpty && library.page("latest").hasNews)
        library.selection = .latest
        #expect(library.videos.map(\.title) == ["Video 1"] && !library.page(library.selectedPage).hasNews)
        library.setFeedSelecting(true)
        library.refresh()
        await give([upload(2), upload(1)], to: feeds.latest, for: library)
        #expect(!library.videos.contains { $0.title == "Video 2" } && library.page("latest").hasNews)
        library.setFeedSelecting(false)
        #expect(library.videos.contains { $0.title == "Video 2" } && !library.page(library.selectedPage).hasNews)
    }

    /// Another group of the same page: its own start.
    @Test func startingThePageOverLetsTheAnswerIn() async {
        let library = library()
        library.setFeedScrolled(true); library.setFeedSelecting(true)
        library.refresh()
        await give([upload(1)], to: feeds.latest, for: library)
        library.resetFeedUpdateHold()
        #expect(library.selection == .latest && library.videos.map(\.title) == ["Video 1"] && !library.page(library.selectedPage).hasNews)
    }

    /// Latest with video 1, left for another page, and being read in the background from there.
    private func readingQuietly() async throws -> Library {
        let library = library()
        try library.restoreChannels([.sample(1)], merge: false)
        library.refresh()
        await give([upload(1)], to: feeds.latest, for: library)
        clock.now += 1_200
        library.selection = .history
        library.refreshLatestQuietly()
        await until({ feeds.latest.isWaiting })
        return library
    }

    @Test func aBackgroundReadDoesNotComeInUnderSomeoneReading() async throws {
        let library = try await readingQuietly()
        library.selection = .latest
        library.setFeedScrolled(true)
        await feeds.latest.giveLate([upload(2)])
        #expect(library.videos.map(\.title) == ["Video 1"] && library.page("latest").hasNews)
        library.setFeedScrolled(false)
        #expect(library.videos.map(\.title) == ["Video 2", "Video 1"])
    }

    /// Its answer came last but was asked for first, and took the newer one, waiting for the top, in with it.
    @Test func aBackgroundReadGivesWayToLatestsOwn() async throws {
        let library = try await readingQuietly()
        library.selection = .latest
        library.loadSelectedPageIfNeeded()
        library.setFeedScrolled(true)
        await until({ feeds.latest.asked == 3 })
        feeds.latest.giveNewest([upload(3)])
        await until({ library.page("latest").hasNews })
        await feeds.latest.giveLate([upload(2)])
        #expect(library.videos.map(\.title) == ["Video 1"])
        library.setFeedScrolled(false)
        #expect(library.videos.map(\.title) == ["Video 3", "Video 1"])
    }

    @Test func theSameVideosAgainAreNotNews() async {
        let library = library()
        library.selection = .home
        library.refresh(recommended: true)
        await give([.sample(1), .sample(2)], to: feeds.home, for: library)
        library.setFeedScrolled(true)
        library.refresh(recommended: true)
        await give([.sample(1)], to: feeds.home, for: library)
        #expect(library.homeVideos == [.sample(1), .sample(2)] && !library.page(library.selectedPage).hasNews, "no cards move, and no pill says so")
        library.setFeedScrolled(false)
        #expect(library.homeVideos == [.sample(1)])
    }

    @Test func aChannelsNewUploadWaitsBehindThePill() async {
        let library = library(), channel = Channel.sample(1)
        library.openChannel(channel)
        await give(ChannelFeed(channel: channel, videos: [.sample(1)]), to: feeds.channel, for: library)
        library.setFeedScrolled(true)
        library.refresh(channelID: channel.id)
        await give(ChannelFeed(channel: channel, videos: [.sample(2), .sample(1)]), to: feeds.channel, for: library)
        #expect(library.page(channel.id).hasNews && library.videos(forChannelID: channel.id) == [.sample(1)])
        library.setFeedScrolled(false)
        #expect(!library.page(library.selectedPage).hasNews && library.videos(forChannelID: channel.id) == [.sample(2), .sample(1)])
    }

    /// An answer held from before a channel was dropped isn't shown after it.
    @Test func aHeldLatestIsReadAgainWhenTheSubscriptionsChange() async throws {
        let library = library()
        try library.restoreChannels([.sample(1)], merge: false)
        library.setFeedScrolled(true)
        library.refresh()
        await give([upload(1)], to: feeds.latest, for: library)
        #expect(library.page("latest").hasNews)
        library.syncSubscriptions()
        await until({ feeds.subscriptions.isWaiting })
        feeds.subscriptions.give([.sample(2)])
        await until({ !library.syncingSubscriptions })
        library.setFeedScrolled(false)
        #expect(library.videos.isEmpty && !library.page(library.selectedPage).hasNews)
        library.loadSelectedPageIfNeeded()
        let current = FeedVideo.sample(3, channel: .sample(2), timestamp: clock.now.timeIntervalSince1970)
        await give([current], to: feeds.latest, for: library)
        #expect(library.videos == [current] && library.lastRefresh != nil)
    }

    /// Back at a playlist twenty minutes later, scrolled past its first page: a refresh mustn't cut it short.
    @Test func aPlaylistScrolledPastItsFirstPageIsNotCutShort() async {
        let library = library(), pages = Pages((0..<3).map { Array($0 * 20..<$0 * 20 + 20) })
        feeds.playlist = pages.first
        let playlist = Playlist(id: "PLone", title: "One"), page = playlist.page
        library.openPlaylist(playlist)
        await until({ !library.refreshing })
        library.setFeedScrolled(true)
        library.loadMore(page)
        await until({ !library.loadingMore && library.videos(forPlaylistPage: page).count == 40 })
        func whole(_ library: Library) -> Bool { library.videos(forPlaylistPage: page).count == 40 }
        clock.now += 1_200
        library.loadSelectedPageIfNeeded()
        await until({ pages.asked == [0, 1, 0] && !library.refreshing })
        #expect(whole(library) && !library.page(library.selectedPage).hasNews, "nothing new came, so no pill")
        library.loadSelectedPageIfNeeded()
        #expect(!library.refreshing, "one is held already")
        // Back: the page first says it's at the top, before it's scrolled to where it was.
        library.selection = .latest; library.openPlaylist(playlist)
        library.setFeedScrolled(false)
        #expect(whole(library))
        library.setFeedScrolled(true)
        #expect(whole(library))
        library.selection = .latest; library.openPlaylist(playlist)
        library.scrollSettled(away: true)
        #expect(whole(library), "settled away from the top")
        clock.now += 1_200
        library.loadSelectedPageIfNeeded()
        await until({ pages.asked == [0, 1, 0, 0] && !library.refreshing }, "held too long, it's asked for again")
        // Nowhere to scroll back to: it settles at the top without a scroll ever being reported.
        library.selection = .latest; library.openPlaylist(playlist)
        library.scrollSettled(away: false)
        #expect(library.videos(forPlaylistPage: page).count == 20)
    }

    /// The next page asked for before the held answer goes in belongs to the list that answer replaces.
    @Test func aNextPageOfTheOldListDoesNotJoinTheNewOne() async {
        let library = library(), playlist = Playlist(id: "PLone", title: "One"), page = playlist.page, late = Answer<FeedPage>()
        func videos(_ numbers: Range<Int>) -> [FeedVideo] { numbers.map { .sample($0) } }
        feeds.playlist = { FeedPage(videos: videos(0..<20), more: { try await late() }) }
        library.openPlaylist(playlist)
        await until({ library.videos(forPlaylistPage: page).count == 20 && !library.refreshing })
        library.setFeedScrolled(true)
        // Twenty were added at the front since.
        feeds.playlist = { FeedPage(videos: videos(100..<120), more: { FeedPage(videos: videos(0..<20), more: nil) }) }
        clock.now += 1_200
        library.loadSelectedPageIfNeeded()
        await until({ library.page(page).hasNews && !library.refreshing })
        library.loadMore(page)
        await until({ late.isWaiting })
        library.setFeedScrolled(false)
        #expect(!library.loadingMore)
        library.loadMore(page)
        await late.giveLate(FeedPage(videos: videos(20..<40), more: nil))
        await until({ !library.loadingMore })
        #expect(library.videos(forPlaylistPage: page) == videos(100..<120) + videos(0..<20))
    }

    /// The old list's next page failed while the new one waited: the new list hasn't failed, and goes on as it's scrolled.
    @Test func aNewListDoesNotInheritTheOldOnesFailure() async {
        let library = library(), playlist = Playlist(id: "PLone", title: "One"), page = playlist.page
        feeds.playlist = { FeedPage(videos: [.sample(1)], more: { throw Refused() }) }
        library.openPlaylist(playlist)
        await until({ library.videos(forPlaylistPage: page).count == 1 && !library.refreshing })
        library.setFeedScrolled(true)
        feeds.playlist = { FeedPage(videos: [.sample(2)], more: { FeedPage(videos: [.sample(3)], more: nil) }) }
        library.refreshCurrent()
        await until({ library.page(page).hasNews && !library.refreshing })
        library.loadMore(page)
        await until({ library.loadMoreError(page) != nil })
        library.setFeedScrolled(false)
        #expect(library.loadMoreError(page) == nil && library.videos(forPlaylistPage: page) == [.sample(2)])
        library.loadMore(page)
        await until({ !library.loadingMore })
        #expect(library.videos(forPlaylistPage: page) == [.sample(2), .sample(3)])
    }
}
