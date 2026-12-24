import AppKit
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Quitting, the Mac going to sleep, and Next: what the whole app does about each, with YouTube's answers given here.
@MainActor @Suite struct QuittingTests {
    let video = FeedVideo.sample(1, duration: 60), next = FeedVideo.sample(2, duration: 60)

    /// The app, and an account that answers when the test says so.
    @MainActor final class Setup {
        let pings = Answer<Void>(), account = FakeAccount(), reporter: WatchReporter, app: AppModel
        /// How often the app was told to go.
        private(set) var went = 0

        init(limit: Duration = .seconds(30), reports: Bool = true) {
            let session = UUID()
            reporter = WatchReporter(tracking: { _ in WatchReporterTests.addresses }, send: { [pings] _ in try? await pings() }, enabled: { reports },
                                     signedIn: { true }, historyPaused: { false }, developmentSession: { false }, session: { session })
            app = .quiet(account: account, playback: .quiet(reports: reporter) { _ in .minute() })
            app.quitWait = QuitWait(limit: limit)
        }
        func quit() -> Bool { app.quit { self.went += 1 } }
        /// Forty seconds of a video and a pause, which YouTube is told of.
        func watchSome() {
            reporter.itemChanging(to: FeedVideo.sample(1).id, duration: 60, continuing: false, position: 0)
            reporter.sync(playing: true, wanted: true, position: 0)
            reporter.sync(playing: false, wanted: false, position: 40)
        }
        /// What the next launch finds.
        var saved: PlaybackLibrary { PlaybackLibrary(store: HistoryStore(only: app.playbackLibrary.store.url)) }
    }
    func pause() async { try? await Task.sleep(for: .milliseconds(200)) }
    func playing(_ video: FeedVideo, in model: PlayerModel) async {
        await until({ model.currentVideo?.id == video.id && model.player.currentItem?.status == .readyToPlay && model.player.rate > 0 && model.seekTarget == nil }, "it plays")
    }

    // MARK: Quitting

    @Test func whatPlaysAsYouQuitIsReportedFirst() async throws {
        let setup = Setup(), model = setup.app.playback
        model.playbackRate = 2
        model.openVideo(video)
        await until({ model.phase == .playing }, "it plays")
        let heard = model.seconds   // a busy Mac tells the reporter late: it counts from there
        await until({ model.seconds > heard + 7 }, "long enough to be a watch")
        try #require(setup.quit() && !model.hasSelection, "stopped at once, and waiting")
        await until({ setup.pings.isWaiting })
        #expect(setup.quit(), "⌘Q again: the same wait")
        await pause()
        #expect(setup.went == 0)
        setup.pings.give(()); await until({ setup.pings.isWaiting }); setup.pings.give(())
        await until({ setup.went > 0 })
        await pause()
        #expect(setup.went == 1 && setup.pings.asked == 2, "told to go once")
    }

    @Test func itGoesWithoutAnAnswerWhenTheTimeIsUp() async {
        let setup = Setup(limit: .milliseconds(300)), start = ContinuousClock.now
        setup.watchSome()
        #expect(setup.quit())
        await until({ setup.went == 1 })
        #expect(ContinuousClock.now - start >= .milliseconds(300) && setup.reporter.unsent == 1)
        #expect(!setup.quit(), "and doesn't wait again")
        await until({ setup.pings.isWaiting }); setup.pings.give(())
    }

    @Test func withNothingToTellItGoesAtOnceWithThePlaceSaved() async {
        let setup = Setup(reports: false), model = setup.app.playback
        #expect(!setup.quit())
        model.openVideo(video, startAt: 30)
        await playing(video, in: model)
        #expect(!setup.quit() && !model.hasSelection && setup.went == 0)
        #expect(setup.saved.resumePosition(for: video.id).map { $0 >= 30 } == true)
    }

    @Test func aChangeToAListGetsThereToo() async {
        let setup = Setup()
        setup.app.library.setWatchLater(video: video, saved: true)
        setup.app.library.changeSubscription(.sample(1), subscribed: true)
        #expect(setup.quit())
        await until({ setup.account.watchLaterWrites.isWaiting && setup.account.subscriptionWrites.isWaiting })
        setup.account.watchLaterWrites.give(())
        await pause()
        #expect(setup.went == 0)
        setup.account.subscriptionWrites.give(())
        await until({ setup.went == 1 })
    }

    @Test func closingTheWindowQuitsUnlessSomethingPlaysWithoutIt() async {
        let setup = Setup(), model = setup.app.playback, lifecycle = ApplicationLifecycle()
        func quits() -> Bool { lifecycle.applicationShouldTerminateAfterLastWindowClosed(.shared) }
        #expect(quits(), "before the app is up")
        lifecycle.app = setup.app
        model.openVideo(video)
        await playing(video, in: model)
        #expect(quits())
        model.floatingPlayerChanged(open: true)
        #expect(!quits())
        model.floatingPlayerChanged(open: false)
        model.setAudioOnly(true)
        await until({ model.audioOnlyInstalled && !model.loading })
        #expect(!quits())
        model.togglePlayback()
        #expect(quits(), "paused, there's nothing to go on for")
        model.stop()
    }

    // MARK: Sleep

    @Test func sleepPausesAndSavesThePlace() async {
        let setup = Setup(), model = setup.app.playback
        model.openVideo(video, startAt: 30)
        await playing(video, in: model)
        setup.app.prepareForSleep()
        #expect(!model.wantsToPlay && model.player.rate == 0 && model.hasSelection)
        #expect(setup.saved.resumePosition(for: video.id).map { $0 >= 30 } == true)
        model.stop()
    }

    // MARK: Next

    @Test func nextGoesOnWhereTheVideoIs() async {
        let setup = Setup(), model = setup.app.playback, queue = setup.app.playbackLibrary
        #expect(model.playNextInQueue?() == false, "nothing queued")
        queue.enqueue(video); queue.enqueue(next)
        #expect(model.playNextInQueue?() == true && model.showingPlayer, "nothing open: as a click on it")
        await playing(video, in: model)
        model.showingPlayer = false
        #expect(model.playNextInQueue?() == true)
        await playing(next, in: model)
        #expect(!model.showingPlayer, "from the page you're on, without leaving it")
        await until({ queue.queue.isEmpty }, "it leaves Up Next as it plays")
        model.stop()
    }

    @Test func signedOutThereIsNoNext() {
        let account = FakeAccount()
        account.signedIn = false
        let app = AppModel.quiet(account: account)
        app.playbackLibrary.enqueue(video)
        #expect(app.library.signedOut && app.playback.playNextInQueue?() == false && !app.playback.hasSelection)
    }
}
