import AVFoundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The player on files made here: no network, no account, no window.
@MainActor @Suite struct PlayerTests {
    let video = FeedVideo.sample(1, duration: 60)

    /// A player with the video open and ready.
    func playing(_ model: PlayerModel, startAt: Double? = nil) async {
        model.openFile(TestMedia.minute, as: video, startAt: startAt)
        await until({ model.player.currentItem?.status == .readyToPlay && model.seekTarget == nil && model.player.rate > 0 }, "the file plays")
    }

    @Test func aVideoResumesALittleBeforeWhereItWasLeft() async {
        let library = PlaybackLibrary.empty(), model = PlayerModel.quiet(library: library)
        library.recordWatch(video, seconds: 42)
        await playing(model)
        #expect(model.resumedAt == 39 && model.seconds > 38.5, "it has played on for as long as this took to notice")
        model.stop()
    }

    /// Its card said it's for members, its views and how exact its date is; opening it dropped them, and History kept what was left.
    @Test func aVideoKeepsWhatItsCardSaid() async {
        let marks = Answer<WatchMarks?>(), library = PlaybackLibrary.empty()
        let details = WatchDetails(.init(related: { _ in [] }, marks: { _ in try? await marks() ?? nil }, knownMarks: { _ in nil }, storyboard: { _ in nil }))
        let model = PlayerModel.quiet(library: library, details: details) { _ in
            var stream = FeatherTube.Stream.minute()
            stream.lean = true
            return stream
        }
        let picture = URL(string: "https://i.ytimg.com/1.jpg")!, avatar = URL(string: "https://yt3.ggpht.com/1")!
        var card = FeedVideo(id: video.id, title: "On its card", channelID: Channel.sample(1).id, channelTitle: "", duration: 60, timestamp: 1_790_000_000,
                             avatarURL: avatar, thumbnailURL: picture, timestampResolution: 3600, membersOnly: true, live: false, views: "1.2M views")
        model.openVideo(card, startAt: 20)
        await until({ model.player.currentItem != nil })
        card.title = model.title
        #expect(model.currentVideo == card)
        await until({ marks.isWaiting }); marks.give(WatchMarks(channelTitle: "Its channel"))
        card.channelTitle = "Its channel"
        await until({ model.currentVideo == card })
        model.saveProgress()
        #expect(library.history.first?.video == card)
        model.stop()
    }

    @Test func leavingBeforeItIsReadyKeepsThePlace() async {
        let library = PlaybackLibrary.empty(), model = PlayerModel.quiet(library: library)
        library.recordWatch(video, seconds: 42)
        model.openFile(TestMedia.minute, as: video)
        #expect(model.player.currentItem?.status != .readyToPlay)
        model.stop()
        #expect(library.resumePosition(for: video.id) == 42)
    }

    @Test func leavingInTheMiddleOfASeekKeepsWhereItWasGoing() async {
        let library = PlaybackLibrary.empty(), model = PlayerModel.quiet(library: library)
        await playing(model, startAt: 10)
        model.seek(to: 40)
        model.showingPlayer = false
        #expect(library.resumePosition(for: video.id) == 40)
        model.stop()
    }

    @Test func aTimedLinkToTheVideoPlayingOnlyMovesThere() async {
        let model = PlayerModel.quiet()
        await playing(model)
        let item = model.player.currentItem, asked = ContinuousClock.now
        model.open(video.url.absoluteString + "&t=27")
        await until({ model.seconds > 26 && model.seekTarget == nil })
        #expect(model.player.currentItem === item && model.wantsToPlay && model.isOn(from: 27, since: asked))
        model.stop()
    }

    @Test func aTimedLinkLeavesAPausedFloatingPlayerPaused() async {
        let model = PlayerModel.quiet()
        await playing(model)
        model.togglePlayback()
        model.floatingPlayerChanged(open: true)
        model.open(video.url.absoluteString + "&t=20")
        await until({ abs(model.seconds - 20) < 0.25 })
        #expect(!model.wantsToPlay && model.floatingPlayerOpen && !model.showingPlayer)
        model.stop()
    }

    @Test func tryingAgainCarriesOnWhereItFailed() async throws {
        let model = PlayerModel.quiet()
        await playing(model, startAt: 30)
        let failed = try #require(model.player.currentItem)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: failed)
        await until({ model.phase == .failed })
        let place = model.seconds, asked = ContinuousClock.now
        model.retry()
        await until({ model.player.currentItem !== failed && model.player.rate > 0 && model.seekTarget == nil })
        // It has played on for as long as this took to notice, which on a busy Mac is a while.
        let since = (ContinuousClock.now - asked) / .seconds(1)
        #expect(place >= 30 && model.seconds > place - 1.5 && model.seconds < place + since + 0.5, "\(model.seconds), from \(place), after \(since) s")
        model.stop()
    }

    @Test func stopAfterThisVideoStopsOnceAndLeavesTheQueue() async {
        // With streams of its own it gets nothing ready for what comes next. Without, YouTube itself was asked for video 2, hasn't got it,
        // and every page in this process then leaves that video out.
        let library = PlaybackLibrary.empty(), model = PlayerModel.quiet(library: library) { _ in throw Refused() }
        library.enqueue(.sample(2))
        model.continuesQueue = true; model.stopsAfterThisVideo = true
        await playing(model, startAt: 30)
        model.player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: model.seconds + 0.2, preferredTimescale: 600)
        await until({ model.phase == .ended })
        #expect(!model.stopsAfterThisVideo && library.nextVideo?.id == FeedVideo.sample(2).id)
        model.stop()
    }

    /// It counts as watched, and the account and Watch Later hear of it, once each. Then Up Next goes on by itself.
    @Test func theEndOfAVideoIsTakenOnceAndUpNextGoesOn() async throws {
        let library = PlaybackLibrary.empty(), account = WatchReporterTests.Reports(), next = FeedVideo.sample(2, duration: 60)
        let model = PlayerModel.quiet(library: library, reports: account.reporter) { _ in .minute() }
        var heard: [(id: String, reachedEnd: Bool, position: Double)] = []
        model.onWatchFinished = { heard.append(($0.id, $1, $2)) }
        /// It's in, and on from `place`: a speed set before its clock moves can leave AVPlayer standing there, with a plain file of sound.
        func plays(_ video: FeedVideo, past place: Double = 0) async {
            await until({ model.currentVideo?.id == video.id && model.player.currentItem?.status == .readyToPlay && model.seekTarget == nil
                && model.isPlaying && model.seconds > place })
        }
        /// After six seconds of it, which is a watch: the first five aren't.
        func endSoon() {
            model.player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: model.seconds + 6, preferredTimescale: 600)
            model.player.rate = 8
        }
        library.enqueue(next)
        model.continuesQueue = true
        model.openVideo(video, startAt: 30)
        await plays(video, past: 30)
        endSoon()
        await plays(next)
        await until({ library.queue.isEmpty }, "it leaves the queue once it's known to play")
        await account.reporter.settled()
        #expect(library.isWatched(video.id) && heard.map(\.id) == [video.id] && heard[0].reachedEnd)
        #expect(account.kinds == ["playback", "watchtime"])

        // With nothing to follow, the end is told then rather than when it's closed, however soon after a pause; closing adds nothing.
        model.player.rate = 8
        await until({ model.seconds > 6 })
        model.togglePlayback()
        await account.reporter.settled()
        #expect(account.kinds.suffix(2) == ["playback", "watchtime"] && account.sent.count == 4 && account.value(2, "cpn") != account.value(0, "cpn"))
        let paused = model.seconds
        model.togglePlayback()
        await plays(next, past: paused)
        endSoon()
        await until({ model.phase == .ended })
        await account.reporter.settled()
        #expect(account.kinds.last == "watchtime" && account.sent.count == 5 && account.value(4, "final") == "1")
        model.stop()
        await account.reporter.settled()
        #expect(account.sent.count == 5 && heard.map(\.id) == [video.id, next.id] && library.isWatched(next.id))

        // Left partway, Watch Later hears where: it decides whether that was the outro.
        model.openVideo(video, startAt: 20)
        await plays(video, past: 20)
        let place = model.seconds
        model.stop()
        let left = try #require(heard.count == 3 ? heard.last : nil)
        #expect(left.id == video.id && !left.reachedEnd && left.position >= place)
    }

    @Test func aLoudVideoIsTurnedDownUnderYourOwnVolume() async {
        let model = PlayerModel.quiet { url in .minute(loudness: VideoLink.videoID(in: url) == FeedVideo.sample(1).id ? 6.02 : nil) }
        model.volume = 0.8
        model.openVideo(video)
        await until({ model.player.currentItem != nil })
        #expect(abs(model.player.volume - 0.4) < 0.001 && model.volume == 0.8)
        model.volume = 0.5
        #expect(abs(model.player.volume - 0.25) < 0.001 && model.volume == 0.5)
        model.openVideo(.sample(2, duration: 60))
        await until({ model.currentVideo?.id == FeedVideo.sample(2).id && model.player.currentItem != nil })
        #expect(model.player.volume == 0.5, "no level known: as it is")
        model.stop()
    }

    /// Its item, place and buffer stay as they are: only the layers let go.
    @Test func aPictureLeftPausedRestsUntilItCouldChange() async {
        let model = PlayerModel.quiet { _ in .minute() }
        model.surfaces.restsAfter = .milliseconds(60)
        let page = FakePage(model.surfaces)
        model.openVideo(video)
        await until({ model.player.currentItem?.status == .readyToPlay && model.player.rate > 0 })
        model.firstFrameReady()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(!model.pictureRests, "playing")
        model.togglePlayback()
        await until({ model.pictureRests })
        #expect(page.layers.last == .resting)
        let item = model.player.currentItem, place = model.seconds
        model.stepFrame(1)
        #expect(!model.pictureRests && page.layers.last == .live, "a frame step needs it")
        await until({ model.pictureRests })
        model.seek(to: 20)
        #expect(!model.pictureRests)
        await until({ model.pictureRests && model.seekTarget == nil })
        #expect(abs(model.seconds - 20) < 0.2 && place < 20 && model.player.currentItem === item)
        model.showingPlayer = false
        #expect(!model.pictureRests, "shown somewhere else")
        await until({ model.pictureRests })
        model.togglePlayback()
        #expect(!model.pictureRests && model.player.rate > 0 && model.player.currentItem === item)
        model.stop()
    }

    /// Back, then Space, before the player has got there.
    @Test func playRightAfterASeekBackFromTheEndPlaysFromThere() async {
        let model = PlayerModel.quiet()
        model.openFile(TestMedia.minute, as: video, startAt: 58)
        await until({ model.phase == .ended })
        let asked = ContinuousClock.now
        model.seek(to: 40); model.togglePlayback()
        await until({ model.seekTarget == nil && model.seconds > 40.2 }, "it plays on from there")
        #expect(model.wantsToPlay && model.isOn(from: 40, since: asked), "\(model.seconds)")
        model.stop()
    }

    /// Where one track is shorter, a seek past its end lands early and the player says it's over from there. An end from before a
    /// seek back says so too, but then it's playing.
    @Test func anEarlyEndIsTheEndOnlyIfThePlayerStopped() async throws {
        let model = PlayerModel.quiet()
        model.openFile(TestMedia.minute, as: video, startAt: 30)
        await until({ model.phase == .playing && model.seconds > 30 })
        let item = try #require(model.player.currentItem)
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.phase == .playing)
        item.forwardPlaybackEndTime = CMTime(seconds: model.seconds + 0.3, preferredTimescale: 600)
        await until({ model.phase == .ended })
        #expect(!model.wantsToPlay)
        model.stop()
    }
}
