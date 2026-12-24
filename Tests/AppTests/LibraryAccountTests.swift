import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Watch Later, history and subscriptions: the lists the account keeps, read and changed at once.
extension LibraryTests {
    // MARK: Watch Later

    /// Watch Later on screen, holding `videos`.
    private func watchLater(_ videos: [FeedVideo]) async -> Library {
        let library = library()
        library.selection = .watchLater
        library.loadWatchLater(force: true)
        await give(videos, to: feeds.watchLater, for: library)
        return library
    }
    private func finishWrite(in library: Library) async {
        await until({ account.watchLaterWrites.isWaiting })
        account.watchLaterWrites.give(())
        await until({ !account.watchLaterWrites.isWaiting && library.changingWatchLater.isEmpty })
    }

    @Test func anEmptyWatchLaterIsAnAnswer() async {
        let library = await watchLater([])
        #expect(library.watchLaterVideos.isEmpty && library.page("watchLater").read == clock.now)
    }

    @Test func aReadFromBeforeASaveDoesNotUndoIt() async {
        let library = await watchLater([.sample(1)])
        library.loadWatchLater(force: true)
        await until({ feeds.watchLater.isWaiting })
        library.setWatchLater(video: .sample(2), saved: true)
        library.setWatchLater(video: .sample(2), saved: true)
        await until({ account.watchLaterWrites.isWaiting })
        #expect(library.changingWatchLater == [FeedVideo.sample(2).id])
        await finishWrite(in: library)
        #expect(account.writes == [.init(id: FeedVideo.sample(2).id, added: true)], "pressed twice, sent once")
        #expect(library.watchLaterVideos == [.sample(2), .sample(1)])
        feeds.watchLater.give([.sample(1)])
        await until({ feeds.watchLater.asked == 3 }, "it's read again")
        #expect(library.watchLaterVideos == [.sample(2), .sample(1)])
        await give([.sample(2), .sample(1)], to: feeds.watchLater, for: library)
    }

    @Test func aReadDuringARemovalDoesNotCountAsFresh() async {
        let library = await watchLater([.sample(2), .sample(1)]), read = library.page("watchLater").read
        clock.now += 60
        library.setWatchLater(video: .sample(2), saved: false)
        await until({ account.watchLaterWrites.isWaiting })
        library.loadWatchLater(force: true)
        await give([.sample(2), .sample(1)], to: feeds.watchLater, for: library)
        #expect(library.page("watchLater").read == read)
        await finishWrite(in: library)
        #expect(library.watchLaterVideos == [.sample(1)])
        await give([.sample(1)], to: feeds.watchLater, for: library)
        #expect(library.page("watchLater").read == clock.now)
    }

    @Test func aRefusedSaveSaysSoOverAnOldReadsFailure() async {
        let library = await watchLater([.sample(1)])
        library.loadWatchLater(force: true)
        await until({ feeds.watchLater.isWaiting })
        library.setWatchLater(video: .sample(2), saved: true)
        await until({ account.watchLaterWrites.isWaiting })
        account.watchLaterWrites.fail(AppFailure(message: "The list is full."))
        await until({ library.changingWatchLater.isEmpty })
        await fail(feeds.watchLater, for: library)
        #expect(library.pageError == nil && library.error == "The list is full." && library.watchLaterVideos == [.sample(1)])
    }

    @Test func onlyTheSavedCopyOfWatchLaterIsCutToAHundred() async throws {
        let library = await watchLater((1...100).map { .sample($0) })
        library.setWatchLater(video: .sample(200), saved: true)
        await finishWrite(in: library)
        #expect(library.watchLaterVideos.count == 101 && library.watchLaterVideos.first == .sample(200))
        library.flush()
        #expect(FeedCache(url: file).load().pages["watchLater"]?.videos.count == 100)
        #expect(account.writes.count == 1, "cutting the copy takes nothing out of the account")
    }

    /// ⌘Z before YouTube has answered: the removal follows the save.
    @Test func undoneBeforeItsAnswerASaveIsTakenBack() async {
        let library = library(), video = FeedVideo.sample(1)
        library.setWatchLater(video: video, saved: true)
        await until({ account.writes.count == 1 })
        library.setWatchLater(video: video, saved: false)
        #expect(!library.wantsInWatchLater(video.id) && !library.isInWatchLater(video.id) && account.writes.count == 1, "one write at a time")
        account.watchLaterWrites.give(())
        await until({ account.writes.count == 2 })
        #expect(account.writes.last == .init(id: video.id, added: false))
        await finishWrite(in: library)
        #expect(!library.isInWatchLater(video.id) && !library.wantsInWatchLater(video.id))
        library.setWatchLater(video: video, saved: true)
        await until({ account.writes.count == 3 })
        library.setWatchLater(video: video, saved: false); library.setWatchLater(video: video, saved: true)
        await finishWrite(in: library)
        #expect(library.isInWatchLater(video.id) && account.writes.count == 3, "back where it was: nothing more to send")
    }

    // MARK: History

    @Test func thisMacsHistoryAsksYouTubeNothing() async throws {
        let library = library()
        try library.restoreChannels([.sample(1)], merge: false)
        library.selection = .history
        library.loadSelectedPageIfNeeded(); library.refreshCurrent()
        #expect(library.historySource == .local && !library.canRefreshSelection && feeds.begun == 0)
        #expect(library.lastUpdated(for: "history") == nil)
        library.selectHistorySource(.youtube)
        await give([upload(8, minutesAgo: 90), upload(9)], to: feeds.history, for: library)
        #expect(library.accountHistoryVideos.map(\.title) == ["Video 8", "Video 9"], "in the order watched, not published")
        #expect(library.lastUpdated(for: "history") == clock.now)
        library.selectHistorySource(.local); library.selectHistorySource(.youtube)
        #expect(feeds.begun == 1, "still fresh")
        library.refreshCurrent()
        await until({ feeds.history.isWaiting })
        library.selectHistorySource(.local)
        feeds.history.fail()
        try await Task.sleep(for: .milliseconds(5))
        #expect(feeds.cancelled == 1 && !library.canRefreshSelection && !library.refreshing && library.pageError == nil && library.error == nil)
        #expect(library.lastUpdated(for: "history") == nil && library.accountHistoryVideos.count == 2)
        #expect(account.writes.isEmpty)
    }

    /// What was saved ends at its hundredth video, so a fresh list is read again too: it would end there until it's stale.
    @Test(arguments: [Route.history, .watchLater]) func aKeptListGoesOnAtTheNextLaunch(_ route: Route) async throws {
        let library = library(), answer = route == .history ? feeds.history : feeds.watchLater
        library.selection = route
        library.selectHistorySource(.youtube)
        library.loadSelectedPageIfNeeded()
        await give((1...150).map { upload($0) }, to: answer, for: library)
        library.flush()
        clock.now += 600
        let relaunched = self.library()
        relaunched.selection = route
        relaunched.selectHistorySource(.youtube)
        relaunched.loadSelectedPageIfNeeded()
        #expect(relaunched.page(route.pageKey).videos.count == 100)
        await until({ answer.isWaiting })
        answer.give([upload(1)])
        await until({ !relaunched.refreshing })
        relaunched.loadSelectedPageIfNeeded()
        #expect(!relaunched.refreshing, "and once is enough")
    }

    // MARK: Subscriptions

    @Test func aSyncFromBeforeASubscriptionDoesNotUndoIt() async throws {
        let library = library()
        library.selection = .watchLater   // on Latest, a changed list also reads it again
        try library.restoreChannels([.sample(1)], merge: false)
        library.syncSubscriptions()
        await until({ feeds.subscriptions.isWaiting })
        library.changeSubscription(.sample(2), subscribed: true)
        await until({ account.subscriptionWrites.isWaiting })
        account.subscriptionWrites.give(())
        await until({ library.changingChannels.isEmpty })
        #expect(library.channels.count == 2)
        feeds.subscriptions.give([.sample(1)])
        await until({ !library.syncingSubscriptions })
        #expect(library.channels.count == 2)

        library.changeSubscription(.sample(2), subscribed: false)
        await until({ account.subscriptionWrites.isWaiting })
        library.syncSubscriptions()
        await until({ feeds.subscriptions.isWaiting })
        feeds.subscriptions.give([.sample(1)])
        await until({ !library.syncingSubscriptions })
        account.subscriptionWrites.fail()
        await until({ library.changingChannels.isEmpty })
        #expect(library.channels.count == 2, "nor does one read during an unsubscribe that's refused")
    }

    @Test func anUnsubscribeReadsLatestAgain() async throws {
        let library = library()
        try library.restoreChannels([.sample(1), .sample(2)], merge: false)
        library.refresh()
        await give([upload(1)], to: feeds.latest, for: library)
        library.refresh()
        await until({ feeds.latest.isWaiting })
        library.changeSubscription(.sample(2), subscribed: false)
        await until({ account.subscriptionWrites.isWaiting })
        account.subscriptionWrites.give(())
        await until({ library.changingChannels.isEmpty })
        feeds.latest.give([upload(1), .sample(3, channel: .sample(2), timestamp: clock.now.timeIntervalSince1970)])
        await until({ feeds.latest.asked == 3 }, "the older answer is dropped and Latest asked for again")
        #expect(library.videos.map(\.title) == ["Video 1"])
        await give([upload(1)], to: feeds.latest, for: library)
        #expect(library.lastRefresh != nil && library.channels == [.sample(1)])
    }

    /// Latest's days were read without the channel. Asked for since the last read alone, only its newest would ever be there.
    @Test(arguments: ["here", "elsewhere"]) func aChannelJustFollowedIsLookedForInAllOfLatestsDays(_ followed: String) async throws {
        let library = library()
        try library.restoreChannels([.sample(1)], merge: false)
        library.refresh()
        await give([upload(1)], to: feeds.latest, for: library)
        library.selection = .watchLater
        if followed == "here" {
            library.changeSubscription(.sample(2), subscribed: true)
            await until({ account.subscriptionWrites.isWaiting })
            account.subscriptionWrites.give(())
        } else {
            library.syncSubscriptions()
            await until({ feeds.subscriptions.isWaiting })
            feeds.subscriptions.give([.sample(1), .sample(2)])
        }
        await until({ library.channels.count == 2 && library.changingChannels.isEmpty && !library.syncingSubscriptions })
        library.flush()
        clock.now += 60
        let next = self.library(), asked = clock.now
        next.loadSelectedPageIfNeeded()
        await give([upload(1), .sample(2, channel: .sample(2), timestamp: asked.timeIntervalSince1970 - 13 * 86_400)], to: feeds.latest, for: next)
        #expect(feeds.latestSince.last == asked - 14 * 86_400 && next.videos.map(\.title) == ["Video 1", "Video 2"])
        clock.now += 1_000
        next.loadSelectedPageIfNeeded()
        await give([upload(1)], to: feeds.latest, for: next)
        #expect(feeds.latestSince.last == asked, "once")
    }

    /// Subscriptions made elsewhere.
    @Test func subscriptionsAreReadOnceADay() async throws {
        let library = library()
        try library.restoreChannels([.sample(1)], merge: false)
        library.selection = .watchLater
        library.syncSubscriptionsIfDue()
        await until({ feeds.subscriptions.isWaiting })
        feeds.subscriptions.give([.sample(1), .sample(2)])
        await until({ !library.syncingSubscriptions && library.channels.count == 2 })
        clock.now += 3_600
        library.syncSubscriptionsIfDue()
        #expect(!library.syncingSubscriptions)
        library.flush()
        clock.now += 86_400
        let next = self.library()
        next.selection = .watchLater
        next.syncSubscriptionsIfDue()
        await until({ feeds.subscriptions.isWaiting }, "the date is kept across launches")
        feeds.subscriptions.give([.sample(2)])
        await until({ !next.syncingSubscriptions })
        #expect(next.channels == [.sample(2)], "one left elsewhere goes too")
    }

    /// Signed in with no channel list, it's filled from the account once, beside the page's own read.
    @Test func aMissingChannelListComesBackBesideLatest() async {
        let library = library()
        library.loadSelectedPageIfNeeded()
        await until({ feeds.subscriptions.isWaiting && feeds.latest.isWaiting })
        library.loadSelectedPageIfNeeded(); library.loadSelectedPageIfNeeded()
        #expect(library.syncingSubscriptions && library.refreshing)
        feeds.subscriptions.give([.sample(1)])
        await until({ !library.syncingSubscriptions })
        #expect(library.channels == [.sample(1)] && library.refreshing)
        await give([upload(7)], to: feeds.latest, for: library)
        #expect(library.videos.map(\.title) == ["Video 7"], "a read from before they came back still counts")
        #expect(feeds.subscriptions.asked == 1 && feeds.latest.asked == 1)
    }

    /// Kept through a fresh sign-in, whether the account was first known by its session or its handle.
    @Test func theChannelListStaysWithItsAccount() throws {
        let library = library()
        func signIn(_ session: String, _ key: String) { account.fingerprint = session; account.key = key; library.invalidateAccount() }
        signIn("session a", "session a")
        try library.restoreChannels([.sample(1)], merge: false)
        signIn("session a", "session a")
        #expect(library.channels.count == 1)
        signIn("session a", "handle a")
        #expect(library.channels.count == 1, "its handle is now known")
        signIn("session a2", "handle a")
        #expect(library.channels.count == 1, "new cookies, the same account")
        signIn("session b", "handle b")
        #expect(library.channels.isEmpty)
    }
}
