import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The next page of Home and playlists.
extension LibraryTests {
    /// A list in pages of video numbers. A page that is nil fails the first time it's asked for, then has one video, its number + 1000.
    @MainActor final class Pages {
        let script: [[Int]?]
        private(set) var asked: [Int] = []
        private var failed = Set<Int>()
        init(_ script: [[Int]?]) { self.script = script }
        func first() throws -> FeedPage { try page(0) }
        func page(_ number: Int) throws -> FeedPage {
            asked.append(number)
            if script[number] == nil, failed.insert(number).inserted { throw Refused() }
            var page = FeedPage(videos: (script[number] ?? [1000 + number]).map { .sample($0) }, more: nil)
            if number + 1 < script.count { page.more = { try self.page(number + 1) } }
            // The first page names the playlist, as YouTube's does.
            if number == 0 { page.details = PlaylistDetails(title: "One, named", owner: "Owner", count: "57 videos") }
            return page
        }
    }

    /// Home on screen, its first page one video, and what comes after it.
    private func home(then more: @escaping @MainActor () async throws -> FeedPage) async -> Library {
        let library = library()
        feeds.homeMore = more
        library.selection = .home
        library.refresh(recommended: true)
        await give([.sample(1)], to: feeds.home, for: library)
        return library
    }

    // MARK: Home

    @Test func homePagesAsItIsScrolled() async {
        let pages = Pages([[1], [1, 2, 3], [3, 4]]), library = await home { try pages.page(1) }
        #expect(pages.asked.isEmpty && library.hasMore("home"), "nothing ahead of scrolling")
        library.loadMore("home")
        await until({ !library.loadingMore })
        #expect(library.homeVideos == [.sample(1), .sample(2), .sample(3)] && library.hasMore("home"), "each video once")
        library.loadMore("home")
        await until({ !library.loadingMore })
        #expect(library.homeVideos.count == 4 && !library.hasMore("home") && pages.asked == [1, 2])
    }

    @Test func aNextPageFromBeforeARefreshIsDropped() async throws {
        let next = Answer<FeedPage>(), library = await home { try await next() }
        library.loadMore("home")
        await until({ next.isWaiting })
        library.refresh(recommended: true)
        await give([.sample(2)], to: feeds.home, for: library)
        await next.giveLate(FeedPage(videos: [.sample(99)], more: nil))
        #expect(library.homeVideos == [.sample(2)])
    }

    /// The next page followed the list from before: added to the new one's first cards, it skipped what lies between and repeated others.
    @Test func aRefreshCancelledHalfwayLeavesNoNextPageFromTheOldList() async {
        let library = await home { FeedPage(videos: [.sample(99)], more: nil) }
        library.refresh(recommended: true)
        await until({ feeds.home.isWaiting })
        #expect(library.hasMore("home"), "nothing new yet")
        feeds.homePart?([.sample(2), .sample(3)])
        library.cancelRefresh()
        await feeds.home.giveLate([])
        #expect(library.homeVideos == [.sample(2), .sample(3)] && !library.hasMore("home"))
        library.selection = .latest; library.selection = .home
        library.loadSelectedPageIfNeeded()
        await until({ feeds.home.isWaiting }, "read again when it's next shown")
        await give([.sample(2), .sample(3), .sample(4)], to: feeds.home, for: library)
        #expect(library.homeVideos.count == 3 && library.hasMore("home"))
    }

    @Test func aSearchCancelledHalfwayIsAskedAgainWhenItIsNextShown() async {
        let library = library()
        feeds.searchMore = { FeedPage(videos: [.sample(99)], more: nil) }
        library.search(query: "cats")
        await give([.sample(1)], to: feeds.search, for: library)
        library.search(query: "cats")
        await until({ feeds.search.isWaiting })
        feeds.searchPart?([.sample(2)])
        library.cancelRefresh()
        await feeds.search.giveLate([])
        #expect(library.searchResults == [.sample(2)] && !library.hasMore("search"))
        library.selection = .latest; library.selection = .search()
        library.loadSelectedPageIfNeeded()
        await give([.sample(2), .sample(3)], to: feeds.search, for: library)
        #expect(library.searchResults == [.sample(2), .sample(3)] && library.hasMore("search") && feeds.searches.count == 3)
        library.selection = .latest; library.selection = .search()
        library.loadSelectedPageIfNeeded()
        #expect(!library.refreshing, "answered, it stays as it was")
    }

    @Test func aNextPageThatFailsWaitsToBeAskedAgain() async {
        let next = Answer<FeedPage>(), library = await home { try await next() }
        library.loadMore("home")
        await until({ next.isWaiting })
        next.fail()
        await until({ !library.loadingMore })
        #expect(library.loadMoreError("home") != nil)
        library.loadMore("home")
        #expect(!library.loadingMore)
        library.loadMore("home", retry: true)
        await until({ next.isWaiting })
        next.give(FeedPage(videos: [.sample(3)], more: nil))
        await until({ !library.loadingMore })
        #expect(library.homeVideos == [.sample(1), .sample(3)] && library.loadMoreError("home") == nil)
    }

    /// Trying again won't do once YouTube no longer takes the session: signing in again will.
    @Test func aNextPageRefusedToTheSessionAsksToSignInAgain() async {
        let library = await home { throw SessionRejected() }
        library.loadMore("home")
        await until({ !library.loadingMore })
        #expect(library.pageNeedsAccount && library.loadMoreError("home") == library.pageError && library.homeVideos == [.sample(1)])
        library.refreshAfterConnecting()
        await give([.sample(2)], to: feeds.home, for: library)
        #expect(!library.pageNeedsAccount && library.loadMoreError("home") == nil && library.homeVideos == [.sample(2)])
    }

    /// Everything on it filtered out: the one after waits for Load More.
    @Test func aNextPageWithNothingOnItWaitsForAClick() async {
        let later = Answer<FeedPage>(), library = await home { FeedPage(videos: [], more: { try await later() }) }
        library.loadMore("home")
        await until({ !library.loadingMore })
        #expect(library.hasMore("home") && library.page("home").manualContinuation)
        library.loadMore("home")
        #expect(!library.loadingMore)
        library.loadMore("home", retry: true)
        await until({ later.isWaiting })
        later.fail()
        await until({ !library.loadingMore })
        #expect(library.loadMoreError("home") != nil && library.hasMore("home") && library.homeVideos == [.sample(1)])
        library.loadMore("home")
        #expect(!library.loadingMore && later.asked == 1)
        library.loadMore("home", retry: true)
        await until({ later.isWaiting })
        later.give(FeedPage(videos: [.sample(4)], more: nil))
        await until({ !library.loadingMore })
        #expect(library.homeVideos == [.sample(1), .sample(4)] && later.asked == 2)
        #expect(!library.hasMore("home") && !library.page("home").manualContinuation && library.loadMoreError("home") == nil)
    }

    // MARK: Playlists

    /// A playlist on screen, its first page read.
    private func playlist(_ script: [[Int]?]) async -> (library: Library, pages: Pages, page: String) {
        let library = library(), pages = Pages(script), playlist = Playlist(id: "PLone", title: "One")
        feeds.playlist = pages.first
        library.openPlaylist(playlist)
        await until({ !library.refreshing && library.selectedPlaylist != nil })
        return (library, pages, playlist.page)
    }

    @Test func aPlaylistIsAPageOfItsOwn() async {
        let (library, pages, page) = await playlist([[1, 2], [3, 4], [5]])
        #expect(library.selectedPage == page && library.selectedPlaylist?.id == "PLone" && library.selectedChannel == nil)
        #expect(library.selectedPlaylist?.title == "One, named" && library.selectedPlaylist?.owner == "Owner" && library.selectedPlaylist?.count == "57 videos",
                "opened from a link, only its ID was known")
        #expect(pages.asked == [0] && library.hasMore(page))
        #expect(await library.loadEntirePlaylist(page, limit: 500).count == 5)
        #expect(pages.asked == [0, 1, 2] && !library.hasMore(page))
        library.selection = .latest
        #expect(await library.loadEntirePlaylist(page, limit: 500).count == 5, "leaving it loses nothing")
        account.key = "another"; account.fingerprint = "another session"
        library.invalidateAccount()
        #expect(library.videos(forPlaylistPage: page).isEmpty, "another account sees none of it")
        #expect(account.writes.isEmpty)
    }

    @Test func aWholePlaylistStopsAtTheLimit() async {
        let (library, pages, page) = await playlist([[1, 2], [3, 4], [5, 6]])
        #expect(await library.loadEntirePlaylist(page, limit: 2).count == 2 && pages.asked == [0], "enough already")
        #expect(await library.loadEntirePlaylist(page, limit: 3) == [.sample(1), .sample(2), .sample(3)] && pages.asked == [0, 1])
        #expect(library.hasMore(page) && library.videos(forPlaylistPage: page).count == 4, "what was read stays for scrolling")
    }

    @Test func aPlaylistsFailedPageIsAskedForAgainOnlyOnRetry() async {
        let (library, pages, page) = await playlist([[1, 2], nil, [3]])
        #expect(await library.loadEntirePlaylist(page, limit: 500).count == 2)
        #expect(library.loadMoreError(page) != nil && pages.asked == [0, 1])
        #expect(await library.loadEntirePlaylist(page, limit: 500).count == 2 && pages.asked == [0, 1])
        library.loadMore(page, retry: true)
        await until({ !library.loadingMore })
        #expect(library.loadMoreError(page) == nil && library.videos(forPlaylistPage: page).count == 3 && pages.asked == [0, 1, 1])
        #expect(await library.loadEntirePlaylist(page, limit: 500).count == 4)
        #expect(!library.hasMore(page) && pages.asked == [0, 1, 1, 2])
    }

    /// A next page that repeats itself can't run for ever.
    @Test func aPlaylistsPageWithNothingNewEndsIt() async {
        let (library, pages, page) = await playlist([[1, 2], [2, 1], [3]])
        #expect(await library.loadEntirePlaylist(page, limit: 500).count == 2)
        #expect(!library.hasMore(page) && pages.asked == [0, 1])
    }

    @Test func aPartlyRepeatedPageAddsOnlyWhatIsNew() async {
        let (library, _, page) = await playlist([[1, 2], [2, 3, 3, 4]])
        #expect(await library.loadEntirePlaylist(page, limit: 500) == [.sample(1), .sample(2), .sample(3), .sample(4)])
    }

    @Test func anEmptyPlaylistIsAnAnswer() async {
        let (library, _, page) = await playlist([[]])
        #expect(await library.loadEntirePlaylist(page, limit: 500).isEmpty && !library.hasMore(page) && library.pageError == nil)
    }

    @Test func aPlaylistIDThatCouldReachAURLIsNeverOpened() {
        let library = library(), bad = Playlist(id: "PL/../x", title: "Bad")
        library.openPlaylist(bad)
        #expect(library.selectedPage != bad.page && library.selectedPlaylist == nil && feeds.begun == 0)
    }

    @Test func theSixteenPlaylistsOpenedLastAreKept() async {
        let library = library()
        feeds.playlist = Pages([[1, 2]]).first
        let opened = (0..<17).map { Playlist(id: "PLbound\($0)", title: "Bound \($0)") }
        for playlist in opened {
            library.openPlaylist(playlist)
            await until({ !library.refreshing && library.videos(forPlaylistPage: playlist.page).count == 2 })
        }
        #expect(library.videos(forPlaylistPage: opened[0].page).isEmpty)
        #expect(opened.dropFirst().allSatisfy { library.videos(forPlaylistPage: $0.page).count == 2 })
    }
}
