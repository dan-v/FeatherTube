import AVFoundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// A connection that goes while a video plays, and comes back: the network's word is the test's, and so are the failures.
@MainActor @Suite struct NetworkReturnTests {
    /// A player, its connection, and a YouTube that can't be reached while that's down.
    @MainActor final class Setup {
        let network = FakeNetwork(), video = FeedVideo.sample(1, duration: 60)
        private(set) var asked = 0, lastAsked = ContinuousClock.now, opened = ContinuousClock.now
        var online = true
        private(set) var model: PlayerModel!
        init(window: Double = 0, settle: Double = 0) {
            // The usual patience: with none, a start's own moment of buffering is a stall, and the video opens twice.
            let recovery = PlaybackRecovery(waits: .init(window: window, settle: settle, stallSettle: settle), network: network.source)
            model = PlayerModel.quiet(recovery: recovery) { [unowned self] _ in
                asked += 1; lastAsked = .now
                if !online { throw URLError(.notConnectedToInternet) }
                return .minute()
            }
        }
        /// Paused before it ends: the tests are done with it.
        func done() { model.stop() }
        func connection(_ up: Bool) { online = up; network.report(up) }
        func playing(after place: Double? = nil) async {
            await until({ self.model.phase == .playing && self.model.seekTarget == nil && self.model.player.currentItem?.status == .readyToPlay }, "it plays")
            if let place { #expect(model.isOn(from: place, since: opened), "\(model.seconds), from \(place)") }
        }
        func open(at start: Double? = nil) async { opened = .now; model.openVideo(video, startAt: start); await playing() }
        func lose() {
            connection(false)
            failItem()
        }
        func failItem(_ error: URLError.Code = .networkConnectionLost) {
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: model.player.currentItem,
                                            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: URLError(error)])
        }
        /// Failed for want of a connection, and listening for it.
        func offline() async { lose(); await until({ self.model.phase == .failed }, "it says so") }
    }
    func pause(_ milliseconds: Int = 60) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    @Test func whatFailedOfflinePlaysOnWhenTheConnectionReturns() async {
        let setup = Setup()
        await setup.open(at: 30)
        #expect(setup.network.listening == 0)
        await setup.offline()
        #expect(setup.network.listening == 1 && setup.asked == 1, "listening, with no request that can only fail")
        #expect(setup.model.playbackFailure == FailureMessage.unreachable && !setup.model.wantsToPlay)
        await pause()
        #expect(setup.model.phase == .failed && setup.asked == 1, "nothing happens until the network says so")
        setup.connection(true)
        await setup.playing(after: 30)
        #expect(setup.asked == 2 && setup.model.playbackFailure == nil && setup.network.listening == 0)
        setup.done()
    }

    /// One recovery a window: a second loss waits for the rest of it.
    @Test func aSecondLossWaitsOutTheLimit() async {
        let setup = Setup(window: 1)
        await setup.open(at: 30)
        await setup.offline()
        let recovery = ContinuousClock.now
        setup.connection(true)
        await setup.playing()
        await setup.offline()
        setup.connection(true)
        await setup.playing(after: 30)
        #expect(setup.asked == 3 && setup.lastAsked - recovery >= .seconds(1) && setup.network.listening == 0)
        setup.done()
    }

    @Test func goingAgainBeforeTheRetryStopsItAndStopLetsGo() async {
        let setup = Setup(settle: 0.2)
        await setup.open()
        await setup.offline()
        let asked = setup.asked
        setup.connection(true); setup.connection(false)   // in one go: a busy Mac could take longer over a pause than the retry waits
        await pause(400)
        #expect(setup.asked == asked && setup.network.listening == 1)
        setup.model.stop()
        #expect(setup.network.listening == 0)
    }

    @Test func anOpenThatFailedOfflineStartsWhenTheConnectionReturns() async {
        let setup = Setup()
        setup.connection(false)
        setup.model.openVideo(setup.video)
        await until({ setup.model.phase == .failed })
        #expect(setup.network.listening == 1 && setup.model.error == FailureMessage.unreachable)
        setup.connection(true)
        await setup.playing()
        #expect(setup.network.listening == 0)
        setup.done()
    }

    /// Closed with the failure up, opened again where there's Wi-Fi: it's ready where it was, and says nothing until asked.
    @Test(arguments: [true, false]) func afterSleepItComesBackPaused(inMidPlay: Bool) async {
        let setup = Setup(), start = ContinuousClock.now
        if inMidPlay { await setup.open(at: 30); await setup.offline() } else {
            setup.connection(false)
            setup.model.openVideo(setup.video, startAt: 30)
            await until({ setup.model.phase == .failed })
        }
        setup.model.pauseForSleep()
        setup.connection(true)
        await until({ setup.model.player.currentItem?.status == .readyToPlay && !setup.model.loading && setup.model.seekTarget == nil && setup.model.playbackFailure == nil })
        #expect(!setup.model.wantsToPlay && setup.model.player.rate == 0 && setup.network.listening == 0)
        #expect(setup.model.isOn(from: 30, since: start))
        setup.model.togglePlayback()
        await setup.playing()
        setup.done()
    }

    @Test func aMomentsTroubleRetriesWithNothingShown() async {
        let setup = Setup()
        await setup.open(at: 20)
        setup.failItem()
        await until({ setup.asked == 2 || setup.model.phase == .failed })
        #expect(setup.model.phase != .failed && setup.model.playbackFailure == nil, "the connection is up: straight to the retry")
        await setup.playing(after: 20)
        #expect(setup.network.listening == 0)
        setup.done()
    }

    /// A dead connection left from before sleep, say: the network is there, so the open is tried again with nothing said.
    @Test func anOpenThatCouldntConnectIsTriedOnceMoreIfTheNetworkIsUp() async {
        let network = FakeNetwork(), video = FeedVideo.sample(1, duration: 60)
        var asked = 0, failed = false
        let model = PlayerModel.quiet(recovery: PlaybackRecovery(waits: .init(window: 100, settle: 0), network: network.source)) { _ in
            asked += 1
            if asked != 2 { throw URLError(.networkConnectionLost) }
            return .minute()
        }
        model.openVideo(video)
        await until({ failed = failed || model.phase == .failed; return model.phase == .playing }, "it plays")
        #expect(asked == 2 && !failed && network.listening == 0)
        // Once: after that it says so, and waits for the network to change.
        model.stop()
        model.openVideo(.sample(2, duration: 60))
        await until({ model.phase == .failed })
        await pause()
        #expect(asked == 4 && !model.loading && model.playbackFailure == FailureMessage.unreachable && network.listening == 1)
        model.stop()
    }

    /// Resumed hours later, before the connection is back: its addresses have run out, so it has to be opened again.
    @Test func whatRanOutWhileAwayWaitsForTheConnection() async {
        let network = FakeNetwork(), start = ContinuousClock.now
        var asked = 0
        let model = PlayerModel.quiet(recovery: PlaybackRecovery(waits: .init(window: 0, settle: 0), network: network.source)) { _ in
            asked += 1
            if asked == 2 { throw URLError(.notConnectedToInternet) }
            return .minute(expiring: asked == 1 ? .distantPast : .distantFuture)
        }
        model.openVideo(.sample(1, duration: 60), startAt: 20)
        await until({ model.phase == .playing && model.seekTarget == nil })
        model.togglePlayback()
        network.report(false)
        model.togglePlayback()
        await until({ model.phase == .failed }, "it says so")
        #expect(asked == 2 && !model.loading && network.listening == 1 && model.playbackFailure == FailureMessage.unreachable)
        network.report(true)
        await until({ model.phase == .playing && model.seekTarget == nil })
        #expect(asked == 3 && model.isOn(from: 20, since: start))
        model.stop()
    }

    /// Stalled, and the Mac goes from Wi-Fi to a cable: never offline, but what was open is dead.
    @Test func aStallOnANetworkThatChangedIsTriedAgain() async {
        let network = FakeNetwork()
        var since = Date.distantPast, retried = 0, stuck = true
        let recovery = PlaybackRecovery(waits: .init(window: 0, settle: 0, stallSettle: 0.05), network: network.source, networkSince: { since })
        recovery.installedAt = Date() - 30
        func stall() { recovery.listen(for: "a", stalled: true, stillStalled: { stuck }, show: nil) { retried += 1 } }
        stall()
        await pause(150)
        #expect(retried == 0, "slow, on the network it began on")
        network.report(true, over: "en7")
        await until({ retried == 1 }, "it changes while it's stalled")
        // The buffer had hidden it: changed ten seconds before the stall.
        since = Date() - 10
        stall()
        await until({ retried == 2 })
        // Long ago, or before the item went in: it has played on this network since.
        for (changed, installed) in [(90.0, 300.0), (10, 5)] {
            since = Date() - changed; recovery.installedAt = Date() - installed
            stall()
            await pause(150)
        }
        #expect(retried == 2)
        // AVPlayer got going by itself.
        since = Date() - 10; recovery.installedAt = Date() - 30; stuck = false
        stall()
        await pause(150)
        #expect(retried == 2)
        recovery.cancelWait()
    }

    @Test func pausedWhenItFailedItStaysPaused() async {
        let setup = Setup()
        await setup.open(at: 20)
        setup.model.togglePlayback()
        setup.lose()
        await until({ setup.asked == 2 && !setup.model.loading }, "tried once more, and it can't")
        #expect(setup.network.listening == 0)
        setup.connection(true)
        await pause()
        #expect(!setup.model.wantsToPlay && setup.model.player.rate == 0 && setup.asked == 2)
        setup.done()
    }

    /// Away from the watch page the retry is ready and paused, and plays on coming back.
    @Test func awayFromThePageItWaitsPausedWhereItWas() async {
        let setup = Setup(), start = ContinuousClock.now
        await setup.open(at: 30)
        await setup.offline()
        setup.model.showingPlayer = false
        setup.connection(true)
        await until({ setup.asked == 2 && !setup.model.loading && setup.model.player.currentItem?.status == .readyToPlay && setup.model.seekTarget == nil })
        #expect(!setup.model.wantsToPlay && setup.model.player.rate == 0 && setup.model.playbackFailure == nil && setup.network.listening == 0)
        #expect(setup.model.isOn(from: 30, since: start))
        setup.model.showingPlayer = true
        await setup.playing(after: 30)
        setup.done()
    }

    /// The server's own answer: there's nothing to wait for.
    @Test func aRefusalIsntALostConnection() async {
        let setup = Setup(window: 100)
        await setup.open()
        for _ in 0..<2 {   // the first is recovered from
            let item = setup.model.player.currentItem
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item,
                                            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12660)])
            await until({ setup.model.phase == .failed || setup.model.player.currentItem !== item && !setup.model.loading })
        }
        #expect(setup.model.phase == .failed && setup.network.listening == 0)
        setup.done()
    }

    /// The system's own monitor: it says how things are at once, and nothing is left of it afterwards.
    @Test func theSystemsMonitorAnswersAndIsLetGo() async {
        final class Count: @unchecked Sendable { var released = 0 }
        let count = Count()
        let counted: NetworkWait.PathSource = { listener in
            let stop = NetworkWait.system(listener)
            return { count.released += 1; stop() }
        }
        var answered = false
        var waiting: NetworkWait? = NetworkWait(path: counted, delay: { 0 }, online: { answered = true }, offline: { answered = true }, returned: {})
        await until({ answered })
        #expect(count.released == 0 && waiting != nil)
        waiting = nil
        #expect(count.released == 1)
    }
}
