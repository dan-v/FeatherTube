import Foundation
import Observation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Reading pages: what's kept when a read fails or is left behind, when a page is read again, and the file they're saved in.
extension LibraryTests {
    // MARK: Latest

    @Test func aFailedOrEmptyLatestKeepsTheListAndItsTime() async throws {
        let library = library(), start = clock.now
        try library.restoreChannels([.sample(1)], merge: false)
        library.refresh()
        await until({ feeds.latest.isWaiting })
        clock.now += 40
        feeds.latest.give([upload(1, minutesAgo: 2)])
        await until({ !library.refreshing })
        #expect(library.lastRefresh == start, "from when it was asked, not answered")

        library.refresh()
        await fail(feeds.latest, for: library)
        #expect(library.videos.map(\.title) == ["Video 1"] && library.lastRefresh == start)
        library.refresh()
        await give([], to: feeds.latest, for: library)
        #expect(library.videos.map(\.title) == ["Video 1"] && library.lastRefresh == start)
        #expect(library.pageError?.contains("cached Latest feed was kept") == true)

        clock.now += 60
        library.refresh()
        let rounded = FeedVideo(id: FeedVideo.sample(3).id, title: "Video 3", channelID: Channel.sample(1).id, channelTitle: "", duration: 300,
                                timestamp: clock.now.timeIntervalSince1970 - 10, timestampResolution: 3600)
        await give([rounded, upload(2, minutesAgo: 1), upload(1, minutesAgo: 4)], to: feeds.latest, for: library)
        #expect(library.lastRefresh == clock.now && library.videos.map(\.title) == ["Video 3", "Video 2", "Video 1"])
    }

    @Test func latestIsReadBesideAnotherPageToKeepTheSidebarCurrent() async throws {
        let library = library()
        try library.restoreChannels([.sample(1)], merge: false)
        library.refresh()
        await give([upload(1, minutesAgo: 60)], to: feeds.latest, for: library)
        library.refreshLatestQuietly()
        #expect(feeds.begun == 1, "on Latest itself, or with it fresh, there's nothing to do")
        library.selection = .watchLater
        library.loadSelectedPageIfNeeded()
        await until({ feeds.watchLater.isWaiting })
        clock.now += 14 * 60
        library.refreshLatestQuietly()
        #expect(feeds.begun == 2, "read less than fifteen minutes ago")
        clock.now += 6 * 60
        library.refreshLatestQuietly()
        await until({ feeds.latest.isWaiting })
        #expect(library.refreshing && feeds.cancelled == 0, "the page's own request goes on")
        library.refreshLatestQuietly()
        #expect(feeds.begun == 3, "one at a time")
        feeds.latest.give([upload(2), upload(1, minutesAgo: 80)])
        await until({ library.videos.count == 2 })
        #expect(library.selection == .watchLater && library.refreshing)
        await give([], to: feeds.watchLater, for: library)
        // Opened meanwhile, Latest's own answer is the newer one.
        clock.now += 1_200
        library.refreshLatestQuietly()
        await until({ feeds.latest.isWaiting })
        library.selection = .latest
        library.loadSelectedPageIfNeeded()
        await until({ feeds.latest.asked == 4 })
        feeds.latest.give([upload(3)])
        try await Task.sleep(for: .milliseconds(10))
        #expect(!library.videos.contains { $0.title == "Video 3" }, "a quiet answer doesn't land over a newer request")
        await give([upload(4), upload(2, minutesAgo: 40)], to: feeds.latest, for: library)
        #expect(library.videos.contains { $0.title == "Video 4" })
    }

    /// It can wait minutes for its turn (`RequestPacer`), which the next account's doesn't wait for.
    @Test func aQuietReadOfLatestEndsWithItsAccount() async throws {
        let library = library()
        library.selection = .watchLater
        library.refreshLatestQuietly()
        await until({ feeds.latest.isWaiting })
        account.key = "another"; account.fingerprint = "another session"
        library.invalidateAccount()
        library.refreshLatestQuietly()
        await until({ feeds.latest.asked == 2 })
        feeds.latest.give([upload(1)])
        try await Task.sleep(for: .milliseconds(5))
        #expect(library.videos.isEmpty, "the last account's")
        feeds.latest.give([upload(2)])
        await until({ library.videos.map(\.title) == ["Video 2"] })
    }

    // MARK: Channels

    /// Caches from before channel pages could have a channel's uploads mixed into Latest.
    @Test func anOldCacheIsReadAgainOnce() throws {
        struct OldCache: Encodable { let channels: [Channel], videos: [FeedVideo], refreshed: Date }
        try JSONEncoder().encode(OldCache(channels: [.sample(1)], videos: [upload(1)], refreshed: clock.now)).write(to: file.appendingPathExtension("json"))
        let library = Library(cacheURL: file, importing: file.appendingPathExtension("json"), account: account, makeResolver: { self.feeds }, now: { self.clock.now })
        #expect(library.lastRefresh == nil && library.videos.map(\.title) == ["Video 1"])
    }

    @Test func aChannelsPageIsItsOwnAndLastsFifteenMinutes() async throws {
        let library = library(), channel = Channel.sample(1)
        func feed(_ videos: [FeedVideo]) -> ChannelFeed { ChannelFeed(channel: channel, videos: videos) }
        try library.restoreChannels([channel], merge: false)
        library.refresh()
        await give([upload(1)], to: feeds.latest, for: library)
        let latest = library.lastRefresh
        library.selection = .channel(channel.id); library.loadSelectedPageIfNeeded()
        #expect(library.videos(forChannelID: channel.id).map(\.title) == ["Video 1"], "Latest's, until its own arrive")
        await give(feed([upload(2)]), to: feeds.channel, for: library)
        #expect(library.videos.map(\.title) == ["Video 1"] && library.lastRefresh == latest)
        #expect(library.videos(forChannelID: channel.id).map(\.title) == ["Video 2"])
        library.loadSelectedPageIfNeeded()
        #expect(!library.refreshing, "fresh")
        clock.now += 901
        library.loadSelectedPageIfNeeded()
        await give(feed([]), to: feeds.channel, for: library)
        #expect(library.videos(forChannelID: channel.id).isEmpty, "an empty page is an answer, not a reason to show Latest's")
        library.loadSelectedPageIfNeeded()
        #expect(!library.refreshing)
        clock.now += 901
        library.loadSelectedPageIfNeeded()
        await fail(feeds.channel, for: library)
        library.loadSelectedPageIfNeeded()
        #expect(!library.refreshing, "a page that failed waits before it tries on its own")
        clock.now += 61
        library.loadSelectedPageIfNeeded()
        await give(feed([]), to: feeds.channel, for: library)
        #expect(feeds.channel.asked == 4)
    }

    @Test func aChannelIsBrowsedWithoutSubscribing() async throws {
        let library = library(), followed = Channel.sample(1), visited = Channel.sample(2)
        try library.restoreChannels([followed], merge: false)
        library.openChannel(Channel(id: "not-a-channel", title: "Invalid"))
        #expect(library.selection == .latest && feeds.begun == 0)
        library.openChannel(visited)
        await until({ feeds.channel.isWaiting })
        #expect(library.selectedChannel == visited && library.channels == [followed])
        library.syncSubscriptions()
        await until({ feeds.subscriptions.isWaiting })
        feeds.subscriptions.give([followed])
        await until({ !library.syncingSubscriptions })
        #expect(library.selection == .channel(visited.id) && library.selectedChannel == visited && library.refreshing && feeds.cancelled == 0)
        let pictured = Channel(id: visited.id, title: visited.title, avatarURL: URL(string: "https://example.test/avatar.jpg"))
        await give(ChannelFeed(channel: pictured, videos: [.sample(5, channel: visited)]), to: feeds.channel, for: library)
        #expect(library.selectedChannel == pictured && library.channel(forID: visited.id)?.avatarURL == pictured.avatarURL)
        #expect(library.videos.isEmpty && library.videos(forChannelID: visited.id).map(\.title) == ["Video 5"])
        let begun = feeds.begun
        library.openChannel(visited)
        #expect(feeds.begun == begun, "fresh")

        library.openChannel(.sample(3))
        await until({ feeds.channel.isWaiting })
        library.openChannel(visited)
        #expect(feeds.cancelled == 1 && !library.refreshing)
        feeds.channel.fail()
        try await Task.sleep(for: .milliseconds(5))
        #expect(library.selectedChannel == pictured && library.pageError == nil)
        #expect(account.writes.isEmpty)

        library.changeSubscription(visited, subscribed: true)
        await until({ account.subscriptionWrites.isWaiting })
        account.subscriptionWrites.give(())
        await until({ library.changingChannels.isEmpty })
        #expect(library.channels.contains { $0.id == visited.id } && library.selection == .channel(visited.id))
        library.changeSubscription(visited, subscribed: false)
        await until({ account.subscriptionWrites.isWaiting })
        account.subscriptionWrites.give(())
        await until({ library.changingChannels.isEmpty })
        #expect(library.channels == [followed] && library.selectedChannel == pictured)
        #expect(library.videos(forChannelID: visited.id).map(\.title) == ["Video 5"], "still there to read")
        library.refreshCurrent()
        await fail(feeds.channel, for: library)
        #expect(library.pageError != nil && library.selectedChannel == pictured)
        library.refreshCurrent()
        await give(ChannelFeed(channel: pictured, videos: []), to: feeds.channel, for: library)
        #expect(library.pageError == nil && library.videos(forChannelID: visited.id).isEmpty)
        library.flush()
        let next = self.library()
        #expect(next.channels == [followed] && next.selection == .latest && next.browsedChannel == nil)
    }

    // MARK: Leaving a page

    @Test func whatALeftPageAnswersChangesNothing() async throws {
        let library = library()
        library.refresh()
        await until({ feeds.latest.isWaiting })
        library.selection = .home; library.loadSelectedPageIfNeeded()
        await until({ feeds.home.isWaiting }, "without waiting for the old request to stop")
        #expect(feeds.cancelled == 1 && library.refreshing)
        feeds.latest.fail()
        try await Task.sleep(for: .milliseconds(5))
        #expect(library.refreshing && library.pageError == nil && library.error == nil)
        await give([.sample(3)], to: feeds.home, for: library)
        #expect(library.homeVideos == [.sample(3)])
    }

    /// A page isn't redrawn by another page's request.
    @Test func eachPageHasAStatusOfItsOwn() async {
        final class Touched: @unchecked Sendable { var value = false }
        let library = library(), latest = library.page("latest"), home = library.page("home")
        library.selection = .home
        let latestTouched = Touched(), homeTouched = Touched()
        withObservationTracking { _ = (latest.refreshing, latest.progress, latest.error, latest.more, latest.moreError, latest.loadingMore) }
            onChange: { latestTouched.value = true }
        withObservationTracking { _ = home.refreshing } onChange: { homeTouched.value = true }
        library.refresh(recommended: true)
        #expect(homeTouched.value && library.refreshing)
        await give([.sample(1)], to: feeds.home, for: library)
        #expect(!latestTouched.value && library.page("latest") === latest)
    }

    @Test func aFailureIsSaidOnItsOwnPageOnly() async {
        let library = library()
        library.selection = .home
        library.refresh(recommended: true)
        await give([.sample(3)], to: feeds.home, for: library)
        library.refresh(recommended: true)
        await fail(feeds.home, AppFailure(message: "WARNING: repeated detail\nERROR: [youtube:tab] UC______________________: YouTube said: This channel does not exist.\n"), for: library)
        #expect(library.pageErrorSummary == "This channel does not exist.")
        #expect(library.error == nil && library.homeVideos == [.sample(3)])
        library.selection = .search()
        #expect(library.pageError == nil)
        library.selection = .home
        #expect(library.pageError != nil)
        library.dismissPageError()
        #expect(library.pageError == nil)
    }

    @Test func aRefusedSessionAsksToReconnect() async {
        let library = library()
        library.refresh()
        await fail(feeds.latest, SessionRejected(), for: library)
        #expect(library.pageNeedsAccount && library.pageError == SessionRejected().localizedDescription)
        library.dismissPageError()
        #expect(!library.pageNeedsAccount && library.pageError == nil)
    }

    @Test func aLostConnectionIsRetriedWhenItReturns() async throws {
        let library = library(), channel = Channel.sample(1)
        var trouble: [Bool] = []
        try library.restoreChannels([channel], merge: false)
        library.connectionTrouble = { trouble.append($0) }
        library.selection = .channel(channel.id)
        library.refreshCurrent()
        await fail(feeds.channel, AppFailure(message: "ERROR: Unable to download webpage: <urlopen error [Errno 8] nodename nor servname provided, or not known>"), for: library)
        #expect(trouble == [true] && library.pageError != nil)
        library.loadSelectedPageIfNeeded()
        #expect(feeds.begun == 1, "the usual wait holds until then")
        library.retryAfterConnectionReturned()
        await give(ChannelFeed(channel: channel, videos: []), to: feeds.channel, for: library)
        #expect(trouble == [true, false] && library.pageError == nil)
        library.retryAfterConnectionReturned()
        #expect(feeds.begun == 2, "nothing failed, so nothing to retry")
        library.refreshCurrent()
        await fail(feeds.channel, AppFailure(message: "ERROR: Unable to download webpage: HTTP Error 403: Forbidden"), for: library)
        #expect(trouble == [true, false] && library.pageError != nil, "a refusal isn't a lost connection")
    }

    // MARK: Search

    @Test func onlyTheNewestSearchLands() async throws {
        let library = library()
        library.search(query: "first")
        await until({ feeds.searches == ["first"] })
        library.search(query: "second")
        await until({ feeds.searches == ["first", "second"] })
        feeds.search.give([.sample(4)])
        try await Task.sleep(for: .milliseconds(5))
        #expect(feeds.cancelled == 1 && library.searchResults.isEmpty && library.refreshing)
        await give([.sample(5)], to: feeds.search, for: library)
        #expect(library.searchResults == [.sample(5)] && library.searchQuery == "second")
    }

    /// Back returns to each new search, a changed filter included.
    @Test func aNewSearchIsAStepAndTheSameOneAgainIsNot() async {
        let library = library(), long = SearchFilter(length: .long)
        var steps = 0
        library.search(query: "cats")
        await give([.sample(1)], to: feeds.search, for: library)
        library.onNavigate = { steps += 1 }
        library.search(query: "cats", filter: long)
        #expect(steps == 1 && library.searchFilter == long && library.searchResults.isEmpty && library.selection == .search())
        await give([.sample(2)], to: feeds.search, for: library)
        library.search(query: "cats")
        #expect(steps == 1 && library.searchFilter == long, "the same words keep the filter in use")
        await give([.sample(2)], to: feeds.search, for: library)
        library.search(query: "dogs")
        #expect(steps == 2 && library.searchFilter == SearchFilter(), "new words start without one")
        await give([.sample(3)], to: feeds.search, for: library)
        library.filterSearch(SearchFilter(uploaded: .week))
        #expect(steps == 3 && library.searchFilter.uploaded == .week && library.searchResults.isEmpty)
        await give([.sample(4)], to: feeds.search, for: library)
        #expect(feeds.searches == ["cats", "cats", "cats", "dogs", "dogs"])
    }

    @Test func aSearchBackWithinFifteenMinutesIsAsItWas() async throws {
        let library = library()
        var steps = 0
        library.search(query: "cats")
        await give([.sample(1)], to: feeds.search, for: library)
        library.search(query: "dogs")
        await give([.sample(2)], to: feeds.search, for: library)
        library.onNavigate = { steps += 1 }
        library.search(query: "cats")
        #expect(!library.refreshing && library.searchResults == [.sample(1)] && library.searchQuery == "cats" && steps == 1)
        #expect(library.page("search").paginationInitialized)
        // Back to one that's held while a newer one is still on its way: that one's answer lands nowhere.
        library.search(query: "birds")
        await until({ feeds.search.isWaiting })
        let cancelled = feeds.cancelled
        library.search(query: "dogs")
        #expect(feeds.cancelled == cancelled + 1 && !library.refreshing && library.searchResults == [.sample(2)])
        feeds.search.give([.sample(3)])
        try await Task.sleep(for: .milliseconds(5))
        #expect(library.searchQuery == "dogs" && library.searchResults == [.sample(2)])
        clock.now += 16 * 60
        library.search(query: "cats")
        #expect(library.searchResults.isEmpty && library.refreshing, "too old to trust")
        await give([.sample(5)], to: feeds.search, for: library)
        #expect(library.searchResults == [.sample(5)])
    }

    @Test func aSearchBackDoesNotShowTheFailureOfTheOneLeft() async {
        let library = library()
        library.search(query: "cats")
        await give([.sample(1)], to: feeds.search, for: library)
        library.search(query: "dogs")
        await fail(feeds.search, for: library)
        #expect(library.pageError != nil)
        library.search(query: "cats")
        #expect(library.searchResults == [.sample(1)] && library.pageError == nil)
    }

    /// Its channels and playlists push the results down, so they're left out once those are being read; another page's place says nothing.
    @Test func searchExtrasMindOnlyWhereTheSearchIsScrolled() async throws {
        let library = library(), extras = Answer<SearchExtras>()
        library.searching.fetchExtras = { _ in try await extras() }
        library.search(query: "cats")
        await give([.sample(1)], to: feeds.search, for: library)
        library.selection = .latest; library.setFeedScrolled(true)
        await until({ extras.isWaiting })
        extras.give(.parse([:]))
        await until({ library.searchExtras?.query == "cats" })
        library.search(query: "dogs")
        await give([.sample(2)], to: feeds.search, for: library)
        library.setFeedScrolled(true)
        await until({ extras.isWaiting })
        extras.give(.parse([:]))
        try await Task.sleep(for: .milliseconds(5))
        #expect(library.searchExtras == nil)
    }

    // MARK: The file

    @Test func theSixteenChannelsReadLastAreKept() async throws {
        let library = library(), channels = (1...18).map { Channel.sample($0) }
        try library.restoreChannels(channels, merge: false)
        for channel in channels {
            library.selection = .channel(channel.id)
            library.refresh(channelID: channel.id)
            await give(ChannelFeed(channel: channel, videos: (0..<20).map { .sample(100 + $0, channel: channel) }), to: feeds.channel, for: library)
            #expect(library.videos(forChannelID: channel.id).count == 20)
            clock.now += 1
        }
        #expect(library.lastRefresh == nil && library.videos.isEmpty)
        library.flush()
        #expect(FeedCache(url: file).load().pages.keys.filter(Library.isChannelPage).count == 16)
        #expect(library.lastUpdated(for: channels[0].id) == nil)
        let next = self.library()
        #expect(next.videos(forChannelID: channels[17].id) == library.videos(forChannelID: channels[17].id))
    }
}
