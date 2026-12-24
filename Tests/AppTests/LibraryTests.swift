import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// What YouTube's lists do as they're read, kept, held and changed. The other Library…Tests files add to this suite.
@MainActor @Suite struct LibraryTests {
    let feeds = FakeFeeds(), account = FakeAccount(), clock = Clock()
    /// In the run's own folder: loose in the Mac's temporary one they were never deleted, sixty thousand of them.
    let file = TestMedia.folder.appending(path: "library-\(UUID()).sqlite")
    /// Moved on by hand.
    final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }

    func library() -> Library { Library(cacheURL: file, account: account, makeResolver: { feeds.begun += 1; return feeds }, now: { clock.now }) }
    /// Answers what the page on screen asked for, and waits for it to be taken in.
    func give<Value>(_ value: Value, to answer: Answer<Value>, for library: Library, sourceLocation: SourceLocation = #_sourceLocation) async {
        await until({ answer.isWaiting }, "it's asked for", sourceLocation: sourceLocation)
        answer.give(value, sourceLocation: sourceLocation)
        await until({ !library.refreshing }, "it's taken in", sourceLocation: sourceLocation)
    }
    func fail<Value>(_ answer: Answer<Value>, _ error: any Error = Refused(), for library: Library, sourceLocation: SourceLocation = #_sourceLocation) async {
        await until({ answer.isWaiting }, "it's asked for", sourceLocation: sourceLocation)
        answer.fail(error, sourceLocation: sourceLocation)
        await until({ !library.refreshing }, "the failure is taken in", sourceLocation: sourceLocation)
    }
    func upload(_ n: Int, minutesAgo: Double = 0) -> FeedVideo { .sample(n, timestamp: clock.now.timeIntervalSince1970 - minutesAgo * 60) }
    /// A library whose Latest shows video 1 and is scrolled down, with an answer holding video 2 waiting for the top.
    func holdingAnAnswer() async throws -> Library {
        let library = library()
        try library.restoreChannels([.sample(1)], merge: false)
        library.refresh()
        await until({ feeds.latest.isWaiting })
        feeds.latest.give([upload(1, minutesAgo: 30)])
        await until({ !library.refreshing })
        library.setFeedScrolled(true)
        clock.now += 60
        library.refresh()
        await until({ feeds.latest.isWaiting })
        feeds.latest.give([upload(2), upload(1, minutesAgo: 31)])
        await until({ library.page("latest").hasNews })
        return library
    }

    // MARK: Latest, scrolled down

    @Test func aHeldAnswerDoesNotCountAsRead() async throws {
        let library = try await holdingAnAnswer()
        #expect(library.videos.map(\.title) == ["Video 1"])
        #expect(library.lastRefresh == clock.now - 60)
        library.setFeedScrolled(false)
        #expect(library.videos.map(\.title) == ["Video 2", "Video 1"])
        #expect(library.lastRefresh == clock.now)
    }

    /// Quit with "New Videos" showing, and those uploads were missing until fifteen minutes had passed.
    @Test func quittingWithNewVideosWaitingAsksForThemAtTheNextLaunch() async throws {
        let library = try await holdingAnAnswer()
        library.flush()
        clock.now += 60
        let relaunched = self.library()
        relaunched.loadSelectedPageIfNeeded()
        await until({ feeds.latest.isWaiting }, "Latest is read again although it's two minutes old")
        #expect(feeds.latestSince.last == clock.now - 120, "as far back as the list that was saved")
    }

    @Test func aFreshLatestIsNotReadAgainAtTheNextLaunch() async throws {
        let library = try await holdingAnAnswer()
        library.setFeedScrolled(false)
        library.flush()
        let asked = feeds.latest.asked, relaunched = self.library()
        relaunched.loadSelectedPageIfNeeded()
        await settled()
        #expect(feeds.latest.asked == asked)
        #expect(relaunched.videos.count == 2)
    }

    // MARK: Watch Later

    /// The page was reading while a video was added: its answer is out of date, and was dropped for good.
    @Test func watchLaterIsReadAgainWhenAWriteOvertookIt() async throws {
        let library = library()
        library.selection = .watchLater
        library.loadWatchLater()
        await until({ feeds.watchLater.isWaiting })
        library.setWatchLater(video: .sample(3), saved: true)
        await until({ account.watchLaterWrites.isWaiting })
        feeds.watchLater.give([.sample(1), .sample(2)])
        await until({ !library.refreshing })
        #expect(library.watchLaterVideos.isEmpty, "not with a write on its way")
        account.watchLaterWrites.give(())
        await until({ feeds.watchLater.isWaiting }, "read again once the write is done")
        feeds.watchLater.give([.sample(3), .sample(1), .sample(2)])
        await until({ library.watchLaterVideos.count == 3 })
    }

    @Test func anAddThatFailsLeavesTheListAsItWas() async throws {
        let library = library()
        library.setWatchLater(video: .sample(3), saved: true)
        #expect(library.wantsInWatchLater(FeedVideo.sample(3).id))
        await until({ account.watchLaterWrites.isWaiting })
        account.watchLaterWrites.fail()
        await until({ library.changingWatchLater.isEmpty })
        #expect(!library.wantsInWatchLater(FeedVideo.sample(3).id))
        #expect(library.error != nil)
    }

    // MARK: History

    @Test func youTubeHistoryWaitsForTheTopOfThePage() async throws {
        let library = library()
        library.selection = .history
        library.selectHistorySource(.youtube)
        await until({ feeds.history.isWaiting })
        feeds.history.give((1...40).map { .sample($0) })
        await until({ library.accountHistoryVideos.count == 40 })
        library.setFeedScrolled(true)
        clock.now += 1_000
        library.loadSelectedPageIfNeeded()
        await until({ feeds.history.isWaiting })
        feeds.history.give([.sample(1)])
        await until({ !library.refreshing })
        #expect(library.accountHistoryVideos.count == 40, "still being read further down")
        library.setFeedScrolled(false)
        #expect(library.accountHistoryVideos.count == 1)
    }

    /// Far down this Mac's history, nothing of YouTube's is being read yet.
    @Test func theOtherHistoryWaitsForNoTop() async {
        let library = library()
        library.selection = .history
        library.setFeedScrolled(true)
        library.selectHistorySource(.youtube)
        await give([.sample(1)], to: feeds.history, for: library)
        #expect(library.accountHistoryVideos == [.sample(1)] && !library.page("history").hasNews)
    }

    // MARK: Signing in and out

    /// As a sign-in or a sign-out is announced.
    private func sessionChanges() { account.announcements.post(name: .sessionChanged, object: nil) }

    /// Latest, Home and the channel list, read with the account and saved.
    private func signedInLibrary() async throws -> Library {
        let library = library()
        sessionChanges()
        library.refresh()
        await until({ feeds.latest.isWaiting })
        feeds.latest.give([upload(1)])
        library.syncSubscriptions()
        await until({ feeds.subscriptions.isWaiting && !library.refreshing })
        feeds.subscriptions.give([.sample(1), .sample(2)])
        await until({ !library.syncingSubscriptions })
        library.refresh(recommended: true)
        await until({ feeds.home.isWaiting })
        feeds.home.give([.sample(7)])
        await until({ !library.homeVideos.isEmpty && !library.refreshing })
        library.flush()
        return library
    }

    @Test(arguments: [Route.latest, .home, .watchLater, .history, .channels, .search(), .channel(Channel.sample(1).id)])
    func signedOutNothingIsAskedFor(_ page: Route) async throws {
        account.signedIn = false
        let library = library()
        library.selectHistorySource(.youtube)
        library.selection = page
        library.loadSelectedPageIfNeeded()
        library.refreshCurrent()
        #expect(library.signedOut && !library.canRefreshSelection && !library.refreshing && library.pageError == nil)
        #expect(feeds.begun == 0)
    }

    /// The Keychain didn't answer at launch: what's kept stays, and when it does, the pages load, or it was signed out all along.
    @Test(arguments: [true, false]) func aKeychainThatAnswersLate(_ signedIn: Bool) async throws {
        _ = try await signedInLibrary()
        account.signedIn = nil
        let library = library()
        library.selection = .watchLater
        library.loadWatchLater(force: true)
        await until({ library.pageError != nil })
        #expect(!library.signedOut && !library.videos.isEmpty && feeds.watchLater.asked == 0)
        account.signedIn = signedIn
        library.sessionRead()
        #expect(library.signedOut == !signedIn && library.videos.isEmpty == !signedIn && library.pageError == nil)
        await until({ feeds.watchLater.isWaiting == signedIn })
        if signedIn { feeds.watchLater.give([]) }
    }

    /// Days later, over the list that was kept: a read of the newest hundred alone would leave a gap for good.
    @Test func latestReadsOnFromWhatWasKeptOnceTheKeychainAnswers() async throws {
        _ = try await signedInLibrary()
        let read = clock.now
        clock.now += 4 * 86_400
        account.signedIn = nil
        let library = library()
        library.loadSelectedPageIfNeeded()
        await until({ library.pageError != nil })
        account.signedIn = true
        library.sessionRead()
        await give([upload(2)], to: feeds.latest, for: library)
        #expect(feeds.latestSince.last == read && library.videos.map(\.title) == ["Video 2", "Video 1"])
    }

    @Test func signingInAgainKeepsWhatTheAccountShowed() async throws {
        let library = try await signedInLibrary(), read = clock.now
        clock.now += 4 * 86_400
        account.fingerprint = "a newer session"
        sessionChanges()
        #expect(library.channels.count == 2 && library.videos.count == 1 && library.homeVideos.count == 1)
        library.refreshAfterConnecting()
        await give([upload(2)], to: feeds.latest, for: library)
        #expect(feeds.latestSince.last == read && library.videos.map(\.title) == ["Video 2", "Video 1"])
        library.selection = .home
        library.loadSelectedPageIfNeeded()
        await give([.sample(8)], to: feeds.home, for: library)
        #expect(library.homeVideos.map(\.title) == ["Video 8"], "read again all the same")
    }

    @Test func signingOutForgetsWhatTheAccountShowed() async throws {
        let library = try await signedInLibrary()
        account.signedIn = false
        sessionChanges()
        #expect(library.channels.isEmpty && library.videos.isEmpty && library.homeVideos.isEmpty)
        library.flush()
        account.signedIn = true
        let relaunched = self.library()
        #expect(relaunched.channels.isEmpty && relaunched.videos.isEmpty, "nor is it in the file")
    }

    @Test func aSessionGoneSinceTheLastLaunchShowsNothingOfIt() async throws {
        _ = try await signedInLibrary()
        account.signedIn = false
        let relaunched = library()
        #expect(relaunched.signedOut && relaunched.channels.isEmpty && relaunched.videos.isEmpty && relaunched.homeVideos.isEmpty)
    }

    /// The Keychain not answering isn't the same as signed out: the lists must survive it.
    @Test func aKeychainThatDoesNotAnswerChangesNothing() async throws {
        _ = try await signedInLibrary()
        account.signedIn = nil
        let relaunched = library()
        #expect(!relaunched.signedOut && relaunched.channels.count == 2 && relaunched.videos.count == 1)
    }

    @Test func anotherAccountDoesNotGetTheLastOnesChannels() async throws {
        let library = try await signedInLibrary()
        account.key = "another"; account.fingerprint = "another session"
        sessionChanges()
        #expect(library.channels.isEmpty && library.videos.isEmpty && library.homeVideos.isEmpty)
        library.refreshAfterConnecting()
        await give([], to: feeds.latest, for: library)
        #expect(feeds.latestSince.last == .some(nil), "it starts with the newest, as a first read does")
    }

    /// The app stopped between a new sign-in and the cache's write. Whose lists they are is noted by handle once there is one, before that
    /// by the sign-in.
    @Test(arguments: [("another", "another session", false), ("account", "a newer session", true), ("its handle", "account", true)])
    func aLaunchKeepsOnlyTheListsOfWhoeverIsSignedIn(_ key: String, _ fingerprint: String, _ kept: Bool) async throws {
        _ = try await signedInLibrary()
        account.key = key; account.fingerprint = fingerprint
        let relaunched = library()
        #expect(relaunched.channels.isEmpty != kept && relaunched.videos.isEmpty != kept && relaunched.homeVideos.isEmpty != kept)
        relaunched.flush()
        let saved = FeedCache(url: file).load()
        #expect(saved.channels.isEmpty != kept && saved.pages["latest"]?.videos.isEmpty != kept, "in the file, too")
    }

    /// The Keychain didn't say at launch who's signed in.
    @Test func anotherAccountsListsGoOnceTheKeychainAnswers() async throws {
        _ = try await signedInLibrary()
        account.signedIn = nil; account.key = nil; account.fingerprint = nil
        let library = library()
        #expect(library.channels.count == 2)
        account.signedIn = true; account.key = "another"; account.fingerprint = "another session"
        library.sessionRead()
        #expect(library.channels.isEmpty && library.videos.isEmpty)
        await give([], to: feeds.latest, for: library)
    }

    /// The file from before there was a database is an account's lists as well.
    @Test(arguments: [true, false]) func signingOutRemovesTheEarlierFile(_ launchedSignedOut: Bool) async throws {
        let earlier = TestMedia.folder.appending(path: "\(UUID()).json")
        try Data(#"{"channels":[{"id":"\#(Channel.sample(1).id)","title":"Channel 1"}]}"#.utf8).write(to: earlier)
        account.signedIn = !launchedSignedOut
        let library = Library(cacheURL: file, importing: earlier, account: account, makeResolver: { feeds })
        #expect(library.channels.isEmpty == launchedSignedOut)
        if !launchedSignedOut {
            library.flush()
            #expect(FileManager.default.fileExists(atPath: earlier.path))
            account.signedIn = false
            sessionChanges()
        }
        library.flush()
        #expect(!FileManager.default.fileExists(atPath: earlier.path))
    }

    /// The same words are asked again for the same account. For another they aren't: it never searched for them.
    @Test(arguments: [true, false]) func theLastSearchIsItsAccounts(_ same: Bool) async throws {
        let app = AppModel.quiet(feeds: feeds, account: account), library = app.library
        sessionChanges()
        app.navigator.open(.search(query: "cats", filter: SearchFilter(uploaded: .week)))
        await give([upload(1)], to: feeds.search, for: library)
        if !same { account.key = "another" }
        account.fingerprint = "a newer session"
        sessionChanges()
        library.refreshAfterConnecting()
        if same {
            await give([upload(2)], to: feeds.search, for: library)
            #expect(feeds.searches == ["cats", "cats"] && library.searchFilter == SearchFilter(uploaded: .week) && app.navigator.searchText == "cats")
        } else {
            await give([], to: feeds.latest, for: library)
            #expect(feeds.searches == ["cats"] && library.selection == .latest && library.searchKey == SearchSession().key)
            #expect(app.navigator.searchText.isEmpty && !app.navigator.canGoBack)
        }
    }

    // MARK: Fresh for you

    /// Home on screen with one card, and the picks for the row above it answered by hand.
    private func home(_ picks: Answer<[FeedVideo]>) async -> Library {
        let library = library()
        library.buildFresh = { try await picks() }
        library.selection = .home
        library.refresh(recommended: true)
        await until({ picks.isWaiting && feeds.home.isWaiting }, "asked for beside Home, not after it")
        return library
    }

    @Test func picksThatArriveFirstAreThereWhenHomeIsDrawn() async {
        let picks = Answer<[FeedVideo]>(), library = await home(picks)
        picks.give([.sample(1)])
        await until({ library.freshVideos.count == 1 })
        #expect(library.homeVideos.isEmpty && library.heldFresh == nil)
    }

    @Test func picksThatArriveLateWaitRatherThanMoveTheCards() async {
        let picks = Answer<[FeedVideo]>(), library = await home(picks)
        feeds.home.give([.sample(7)])
        await until({ !library.refreshing })
        picks.give([.sample(1)])
        await until({ library.heldFresh != nil })
        #expect(library.freshVideos.isEmpty)
        library.refresh(recommended: true)
        await until({ feeds.home.isWaiting })
        #expect(library.freshVideos.isEmpty, "still waiting while Home is read again")
        feeds.home.give([.sample(8)])
        await until({ !library.refreshing })
        #expect(library.freshVideos == [.sample(1)] && library.heldFresh == nil, "in with Home's answer")
    }

    @Test func leavingHomePutsTheWaitingRowInPlace() async {
        let picks = Answer<[FeedVideo]>(), library = await home(picks)
        feeds.home.give([.sample(7)])
        await until({ !library.refreshing })
        picks.give([.sample(1)])
        await until({ library.heldFresh != nil })
        library.selection = .latest
        #expect(library.freshVideos == [.sample(1)])
    }

    @Test func picksAreMadeOnceInHalfAnHourAndAFailureKeepsTheRow() async throws {
        let picks = Answer<[FeedVideo]>(), library = await home(picks)
        picks.give([.sample(1)])
        await until({ library.freshVideos.count == 1 })
        clock.now += 1_799
        library.refreshFresh()
        await settled()
        #expect(picks.asked == 1)
        clock.now += 1
        library.refreshFresh()
        await until({ picks.isWaiting })
        await picks.failLate()
        #expect(library.freshVideos == [.sample(1)] && library.heldFresh == nil)
    }

    @Test func theRowComesBackWithHomeForADay() async {
        let picks = Answer<[FeedVideo]>(), library = await home(picks)
        picks.give([.sample(1)])
        await until({ library.freshVideos.count == 1 })
        library.flush()
        #expect(self.library().freshVideos == [.sample(1)])
        clock.now += Library.freshShelfLife + 1
        #expect(self.library().freshVideos.isEmpty)
    }
}

extension LibraryTests {
    /// Reading the subscriptions afresh leaves the pages that aren't channels alone.
    @Test func onlyAChannelsIDIsAChannelPage() {
        #expect(Library.isChannelPage(Channel.sample(1).id))
        for page in ["latest", "offline", "history"] { #expect(!Library.isChannelPage(page)) }
    }
}
