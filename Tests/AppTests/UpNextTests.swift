import AVFoundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Up Next as the player goes through it: at the end of a video, by itself or by Next, and past what YouTube won't play.
@MainActor @Suite struct UpNextTests {
    let first = FeedVideo.sample(1, duration: 60), second = FeedVideo.sample(2, duration: 60), third = FeedVideo.sample(3, duration: 60)

    /// A player and its queue, and a YouTube that won't play some of it.
    @MainActor final class Setup {
        let library = PlaybackLibrary.empty(), reports = WatchReporterTests.Reports()
        private(set) var asked: [String?] = [], finished: [String] = []
        private(set) var model: PlayerModel!
        init(_ queue: [FeedVideo], refusing refused: FeedVideo? = nil, after answer: Answer<Void>? = nil) {
            model = PlayerModel.quiet(library: library, reports: reports.reporter) { [unowned self] url in
                asked.append(VideoLink.videoID(in: url))
                guard url == refused?.url else { return .minute() }
                try await answer?()
                throw AppFailure(message: "This video is private.")
            }
            model.onWatchFinished = { [unowned self] video, reachedEnd, _ in if reachedEnd { finished.append(video.id) } }
            queue.forEach { library.enqueue($0) }
        }
        func playing(_ video: FeedVideo) async {
            await until({ self.model.currentVideo?.id == video.id && self.model.phase == .playing && self.model.seekTarget == nil }, "it plays")
        }
        /// What plays is over in a moment, wherever it is.
        func end() { model.player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: model.seconds + 0.2, preferredTimescale: 600) }
    }

    @Test func atTheEndOfAVideoTheNextOnePlays() async {
        let setup = Setup([second, third]), model = setup.model!
        model.playbackRate = 2
        model.openVideo(first)
        await setup.playing(first)
        let heard = model.seconds   // a busy Mac tells the reporter late: it counts from there
        await until({ model.seconds > heard + 7 }, "long enough to be a watch")
        #expect(setup.finished.isEmpty)
        let place = model.seconds
        setup.end()
        await setup.playing(second)
        #expect(setup.library.isWatched(first.id) && setup.finished == [first.id], "done, and said once")
        await until({ setup.library.queue.map(\.id) == [third.id] }, "what plays has left Up Next")
        await setup.reports.reporter.settled()
        #expect(setup.reports.kinds == ["playback", "watchtime"] && setup.reports.value(1, "final") == "1")
        #expect(setup.reports.value(1, "et").flatMap(Double.init).map { $0 > place } == true)
        #expect(setup.asked == [first.id, second.id])
        model.stop()
        #expect(setup.finished == [first.id])
    }

    /// Private, for members, not started yet: it stays in Up Next, and doesn't hold up the rest.
    @Test(arguments: [false, true]) func whatYouTubeWontPlayIsPassedOver(floating: Bool) async {
        let setup = Setup([second, third], refusing: second), model = setup.model!
        model.openVideo(first)
        await setup.playing(first)
        if floating { model.floatingPlayerChanged(open: true) }   // where the first one's end stays up meanwhile
        setup.end()
        await setup.playing(third)
        #expect(model.error == "Skipped “\(second.title)”. This video is private." && model.playbackFailure == nil)
        await until({ setup.library.queue.map(\.id) == [second.id] })
        setup.end()
        await until({ model.phase == .ended })
        #expect(setup.asked == [first.id, second.id, third.id], "nor is it asked for again at every end")
        model.stop()
    }

    /// No connection when it's the next one's turn, and then there is. In the Floating Player the first one's end stays up meanwhile.
    @Test(arguments: [false, true], [false, true]) func whatCouldntConnectComesInPlayingOnceItCan(floating: Bool, pausedMeanwhile: Bool) async {
        let network = FakeNetwork(), library = PlaybackLibrary.empty(), answers = Answer<FeatherTube.Stream>()
        let model = PlayerModel.quiet(library: library, recovery: PlaybackRecovery(waits: .init(window: 0, settle: 0), network: network.source)) { [first] url in
            url == first.url ? .minute() : try await answers()
        }
        library.enqueue(second)
        model.openVideo(first)
        await until({ model.phase == .playing })
        if floating { model.floatingPlayerChanged(open: true) }
        model.player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: model.seconds + 0.2, preferredTimescale: 600)
        await until({ answers.isWaiting })
        network.report(false); answers.fail(URLError(.notConnectedToInternet))
        await until({ model.error == FailureMessage.unreachable && !model.loading }, "it says so")
        network.report(true)
        await until({ answers.isWaiting }, "it's asked for again")
        if pausedMeanwhile { model.togglePlayback() }
        answers.give(.minute())
        await until({ model.currentVideo?.id == second.id && !model.loading && model.player.currentItem?.status == .readyToPlay })
        #expect(model.wantsToPlay == !pausedMeanwhile && (model.player.rate > 0) == !pausedMeanwhile && model.error == nil)
        await until({ library.queue.isEmpty })
        model.stop()
    }

    /// The first answer was no good, or never came: it's still Up Next's turn for the second.
    @Test(arguments: [false, true], [false, true]) func whatTurnsOutPrivateOnARetryIsPassedOver(floating: Bool, unanswered: Bool) async {
        let library = PlaybackLibrary.empty(), network = FakeNetwork()
        var asked = 0
        let model = PlayerModel.quiet(library: library, recovery: PlaybackRecovery(waits: .init(settle: 0), network: network.source)) { [second] url in
            guard url == second.url else { return .minute() }
            asked += 1
            if asked > 1 { throw AppFailure(message: "This video is private.") }
            if unanswered { throw URLError(.networkConnectionLost) }
            var stream = FeatherTube.Stream.minute()
            stream.vcodec = "avc1.64001e"
            stream.requested_formats = stream.requested_formats.map { $0 + $0 }   // two sounds and no picture
            return stream
        }
        library.enqueue(second); library.enqueue(third)
        model.openVideo(first)
        await until({ model.phase == .playing })
        if floating { model.floatingPlayerChanged(open: true) }
        model.player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: model.seconds + 0.2, preferredTimescale: 600)
        await until({ model.currentVideo?.id == third.id && model.phase == .playing })
        #expect(asked == 2 && model.error == "Skipped “\(second.title)”. This video is private.")
        model.stop()
    }

    @Test func nextGoesPastTheOneThatFailed() async {
        let setup = Setup([second, third], refusing: second), model = setup.model!
        model.openVideo(second)
        await until({ model.phase == .failed })
        #expect(model.playbackFailure == FailureMessage.Kind.privateVideo.message && model.currentVideo?.id == second.id, "chosen by hand, it says so in its place")
        #expect(setup.library.nextVideo?.id == third.id)
        model.stop()
    }

    /// An answer can be there at once (a prefetch that failed): each open then starts inside the last one's failure.
    @Test func theOneAfterARefusalCanBeStopped() async {
        let answer = Answer<Void>(), library = PlaybackLibrary.empty(), playable = third
        var cancelled: Bool?
        let model = PlayerModel.quiet(library: library) { url in
            guard url == playable.url else { throw AppFailure(message: "This video is private.") }
            try await answer()
            cancelled = Task.isCancelled
            return .minute()
        }
        library.enqueue(second); library.enqueue(third)
        model.openVideo(first, trigger: .queue)
        #expect(answer.isWaiting && model.currentVideo?.id == third.id)
        #expect(model.error == "Skipped “\(second.title)”. This video is private.", "the last one, as when they take their time")
        model.stop()
        answer.give(())
        await until({ cancelled != nil })
        #expect(cancelled == true)
    }

    /// To be played once more: another stream of what's playing isn't that.
    @Test func whatPlaysCanBePutInUpNext() async {
        let setup = Setup([first, second]), model = setup.model!
        model.openVideo(first)
        await setup.playing(first)
        await until({ setup.library.queue.map(\.id) == [second.id] })
        setup.library.enqueue(first)
        let item = model.player.currentItem
        model.setAudioOnly(true)
        await until({ model.player.currentItem !== item })
        await setup.playing(first)
        #expect(setup.library.queue.map(\.id) == [second.id, first.id])
        model.stop()
    }

    /// Next, with what plays first in Up Next: it's what comes next, so it starts again, as another watch.
    @Test func nextStartsWhatPlaysAgain() async {
        let setup = Setup([second]), model = setup.model!, account = setup.reports
        /// Long enough to be a watch.
        func watches(from place: Double) async {
            await until({ model.phase == .playing && model.seekTarget == nil && model.seconds > place })
            model.player.rate = 8
            await until({ model.seconds > place + 7 })
        }
        model.openVideo(first, startAt: 30)
        await watches(from: 30)
        setup.library.apply(.insert(first, at: 0))
        model.togglePlayback()
        model.openVideo(setup.library.nextVideo!, revealPlayer: false, trigger: .queue)
        #expect(setup.library.queue.map(\.id) == [second.id] && model.seekTarget == 0 && model.wantsToPlay, "playing, though it was paused")
        await watches(from: 0)
        model.stop()
        await account.reporter.settled()
        #expect(setup.asked == [first.id], "with the stream it has")
        #expect(account.kinds == ["playback", "watchtime", "playback", "watchtime"] && account.value(2, "cpn") != account.value(0, "cpn"))
        #expect(account.value(3, "st").flatMap(Double.init).map { $0 < 30 } == true)
    }

    /// Its first stream fails on the way in. Another is asked for without a word, and that's it playing.
    @Test func whatIsRecoveredOnTheWayInLeavesUpNext() async {
        let library = PlaybackLibrary.empty()
        var asked = 0
        let model = PlayerModel.quiet(library: library) { _ in
            asked += 1
            var stream = FeatherTube.Stream.minute()
            if asked == 1 { stream.url = TestMedia.folder.appending(path: "gone.m4a") }
            return stream
        }
        library.enqueue(first); library.enqueue(second)
        model.openVideo(first)
        await until({ model.phase == .playing }, "it plays")
        await until({ library.queue.map(\.id) == [second.id] })
        #expect(asked == 2)
        model.stop()
    }

    @Test(arguments: [true, false]) func pausedOrToldToStopThereItStays(paused: Bool) async {
        let answer = Answer<Void>(), setup = Setup([second, third], refusing: second, after: answer), model = setup.model!
        if !paused { model.stopAfterQueuedID = second.id }
        model.openVideo(first)
        await setup.playing(first)
        setup.end()
        await until({ answer.isWaiting })
        if paused { model.togglePlayback() }
        answer.give(())
        await until({ model.phase == .failed })
        #expect(model.currentVideo?.id == second.id && setup.asked == [first.id, second.id] && setup.library.queue.count == 2)
        model.stop()
    }
}
