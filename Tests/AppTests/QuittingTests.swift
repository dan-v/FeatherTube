import AppKit
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Quitting, the Mac going to sleep, and Next: what the whole app does about each.
@MainActor @Suite struct QuittingTests {
    let video = FeedVideo.sample(1, duration: 60), next = FeedVideo.sample(2, duration: 60)

    @MainActor final class Setup {
        let app = AppModel.quiet(playback: .quiet { _ in .minute() })
        /// What the next launch finds.
        var saved: PlaybackLibrary { PlaybackLibrary(store: HistoryStore(only: app.playbackLibrary.store.url)) }
    }
    func playing(_ video: FeedVideo, in model: PlayerModel) async {
        await until({ model.currentVideo?.id == video.id && model.player.currentItem?.status == .readyToPlay && model.player.rate > 0 && model.seekTarget == nil }, "it plays")
    }

    // MARK: Quitting

    @Test func quittingStopsAndSavesThePlace() async {
        let setup = Setup(), model = setup.app.playback
        model.openVideo(video, startAt: 30)
        await playing(video, in: model)
        setup.app.stop()
        #expect(!model.hasSelection && model.player.rate == 0)
        #expect(setup.saved.resumePosition(for: video.id).map { $0 >= 30 } == true)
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
