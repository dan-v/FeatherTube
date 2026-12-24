import AppKit
import AVFoundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Streams that fail while they play, and opens that fail over them, with YouTube's answers given here.
@MainActor @Suite struct PlayerFailureTests {
    let first = FeedVideo.sample(1, duration: 60), second = FeedVideo.sample(2, duration: 60)

    func open(_ video: FeedVideo, in model: PlayerModel, at start: Double? = nil) async {
        model.openVideo(video, startAt: start)
        await playing(video, in: model)
    }
    func playing(_ video: FeedVideo, in model: PlayerModel) async {
        await until({ model.currentVideo?.id == video.id && !model.loading && model.player.rate > 0 && model.seekTarget == nil
            && model.player.currentItem?.status == .readyToPlay }, "it plays")
    }
    func fail(_ item: AVPlayerItem?, _ error: AVError? = nil) {
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item,
                                        userInfo: error.map { [AVPlayerItemFailedToPlayToEndTimeErrorKey: $0] })
    }
    /// Twice: the first failure is recovered from without a word, the second is shown.
    func failForGood(_ model: PlayerModel) async {
        for _ in 0..<2 {
            let item = model.player.currentItem
            fail(item)
            await until({ model.phase == .failed || model.player.currentItem !== item && !model.loading })
        }
        #expect(model.phase == .failed)
    }
    /// An answer nothing can be made of: two sounds and no picture.
    var unusable: FeatherTube.Stream {
        var stream = FeatherTube.Stream.minute()
        stream.vcodec = "avc1.64001e"
        stream.requested_formats = stream.requested_formats.map { $0 + $0 }
        return stream
    }

    @Test func tryAgainCarriesOnFromWhereItFailedNearTheEnd() async throws {
        let library = PlaybackLibrary.empty(), answers = Answer<FeatherTube.Stream>(), start = ContinuousClock.now
        let model = PlayerModel.quiet(library: library) { _ in try await answers() }
        model.openVideo(first, startAt: 50)
        await until({ answers.isWaiting }); answers.give(.minute())
        await playing(first, in: model)
        // The first failure is recovered from without a word, the second is shown.
        fail(model.player.currentItem)
        await until({ answers.isWaiting }); answers.give(.minute())
        await playing(first, in: model)
        #expect(model.isOn(from: 50, since: start))
        fail(model.player.currentItem)
        await until({ model.phase == .failed })
        #expect(!library.state.isWatched(first.id), "it stopped by itself, short of the end")
        model.retry()
        await until({ answers.isWaiting })
        #expect(model.phase == .preparing && model.waitsForPicture, "the stage says it's on its way")
        answers.give(.minute())
        await playing(first, in: model)
        #expect(model.isOn(from: 50, since: start) && !library.state.isWatched(first.id))
        model.stop()
    }

    /// The failure stopped it there, not the person, who may well come back for the rest.
    @Test(arguments: [true, false]) func leavingAVideoThatFailedNearItsEndDoesntFinishIt(forTheNextOne: Bool) async {
        let library = PlaybackLibrary.empty(), model = PlayerModel.quiet(library: library) { _ in .minute() }
        var left: [String] = []
        model.onWatchFinished = { video, _, _ in left.append(video.id) }
        await open(first, in: model, at: 50)
        if forTheNextOne { model.floatingPlayerChanged(open: true) }   // which keeps it up until that one is ready
        await failForGood(model)
        model.saveProgress()   // as another app comes forward
        if forTheNextOne { await open(second, in: model) } else { model.stop() }
        #expect(!library.isWatched(first.id) && library.resumePosition(for: first.id).map { $0 >= 49 } == true && left.isEmpty)
        model.stop()
    }

    /// Paused for hours, its addresses run out: opened again where it stopped, instead of playing what's left and failing.
    @Test func resumingPastTheAddressesEndOpensAgain() async {
        var asked = 0
        let start = ContinuousClock.now
        let model = PlayerModel.quiet { _ in
            asked += 1
            return .minute(expiring: asked == 1 ? .distantPast : .distantFuture)
        }
        await open(first, in: model, at: 20)
        model.togglePlayback()
        #expect(!model.wantsToPlay)
        model.togglePlayback()
        await until({ asked == 2 })
        await playing(first, in: model)
        #expect(model.isOn(from: 20, since: start))
        model.togglePlayback(); model.togglePlayback()
        #expect(!model.loading && asked == 2, "fresh ones just play on")
        model.stop()
    }

    @Test func whatThisMacCantDecodeGoesOnInH264WhereItWas() async {
        var asked = 0
        let start = ContinuousClock.now
        let model = PlayerModel.quiet { _ in
            asked += 1
            var stream = FeatherTube.Stream.minute()
            stream.vcodec = asked == 1 ? "av01.0.08M.08" : "avc1.64001e"
            return stream
        }
        model.openVideo(first, revealPlayer: false, startAt: 20)   // out of the watch page, as in the Floating Player
        await playing(first, in: model)
        fail(model.player.currentItem, AVError(.decoderNotFound))
        await until({ asked == 2 })
        await playing(first, in: model)
        #expect(model.isOn(from: 20, since: start) && !model.allowsAV1(first.url) && !model.showingPlayer)
        model.stop()
    }

    /// AVPlayer can tell of one failure twice, by the item's status and by a notification.
    @Test func aFailureToldTwiceIsRecoveredFromOnce() async {
        let answers = Answer<FeatherTube.Stream>(), model = PlayerModel.quiet { _ in try await answers() }, start = ContinuousClock.now
        model.openVideo(first, startAt: 20)
        await until({ answers.isWaiting }); answers.give(.minute())
        await playing(first, in: model)
        let item = model.player.currentItem
        fail(item); fail(item)
        await until({ answers.isWaiting })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.phase == .preparing && model.wantsToPlay && model.playbackFailure == nil)
        answers.give(.minute())
        await playing(first, in: model)
        #expect(answers.asked == 2 && model.isOn(from: 20, since: start))
        model.stop()
    }

    @Test func anUntitledAnswerKeepsTheNameItWasOpenedBy() async {
        let model = PlayerModel.quiet { _ in .minute("") }
        await open(first, in: model)
        #expect(model.title == first.title && model.currentVideo?.title == first.title)
        model.stop()
    }

    /// The Floating Player keeps a video up while the next one opens.
    @Test func aFailureUnderTheNextVideoLeavesThatOneOpening() async {
        var asked: [String?] = []
        let next = Answer<FeatherTube.Stream>()
        let model = PlayerModel.quiet { url in
            asked.append(VideoLink.videoID(in: url))
            return asked.count == 1 ? .minute() : try await next()
        }
        await open(first, in: model)
        model.floatingPlayerChanged(open: true)
        model.openVideo(second)
        await until({ next.isWaiting })
        fail(model.player.currentItem)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(asked == [first.id, second.id], "nothing asks for the old one again")
        next.give(.minute())
        await playing(second, in: model)
        model.stop()
    }

    /// Paused in the Floating Player, with another video clicked: whatever went wrong on the way, what was clicked plays from where it
    /// was asked to.
    @Test func aRetryUnderTheFloatingPlayerIsStillTheOpenYouAskedFor() async {
        let answers = Answer<FeatherTube.Stream>(), start = ContinuousClock.now
        let model = PlayerModel.quiet { _ in try await answers() }
        model.openVideo(first)
        await until({ answers.isWaiting }); answers.give(.minute())
        await playing(first, in: model)
        model.floatingPlayerChanged(open: true)
        model.togglePlayback()
        model.openVideo(second, startAt: 20)
        await until({ answers.isWaiting }); answers.give(unusable)
        await until({ answers.asked == 3 && answers.isWaiting }, "it's asked for once more")
        #expect(model.currentVideo?.id == first.id && !model.wantsToPlay && model.error == nil, "nothing is said, and the first stays as it was")
        answers.give(.minute())
        await playing(second, in: model)
        #expect(model.isOn(from: 20, since: start))
        // Unless you pause while it's on its way.
        model.openVideo(first)
        await until({ answers.isWaiting }); answers.give(unusable)
        await until({ answers.asked == 5 && answers.isWaiting })
        model.togglePlayback()
        answers.give(.minute())
        await until({ model.currentVideo?.id == first.id && !model.loading })
        #expect(!model.wantsToPlay && model.player.rate == 0)
        model.stop()
    }

    @Test func aRetryDoesntBringBackThePageYouLeft() async {
        let answers = Answer<FeatherTube.Stream>(), model = PlayerModel.quiet { _ in try await answers() }
        model.openVideo(first)
        await until({ answers.isWaiting })
        model.showingPlayer = false
        #expect(!model.wantsToPlay)
        answers.give(unusable)
        await until({ answers.asked == 2 && answers.isWaiting }, "it's asked for once more")
        answers.give(.minute())
        await until({ model.currentVideo?.id == first.id && !model.loading })
        #expect(!model.showingPlayer && !model.wantsToPlay && model.player.rate == 0)
        model.showingPlayer = true
        await playing(first, in: model)   // as with any video leaving had paused
        model.stop()
    }

    /// Asked for without end, it would be requests in the account's name for as long as the app is open.
    @Test func aVideoThatCantBePreparedIsAskedForTwiceUnderTheFloatingPlayer() async {
        var asked = 0
        let model = PlayerModel.quiet { [second, unusable] url in
            guard url == second.url else { return .minute() }
            asked += 1
            if asked > 5 { throw AppFailure(message: "It never stops.") }
            return unusable
        }
        await open(first, in: model)
        model.floatingPlayerChanged(open: true)
        model.openVideo(second)
        await until({ model.error != nil && !model.loading })
        #expect(asked == 2 && model.currentVideo?.id == first.id && model.wantsToPlay && model.playbackFailure == nil, "it says so, and the first plays on")
        model.stop()
    }

    @Test func tryAgainIsForTheVideoThatFailedLast() async {
        let model = PlayerModel.quiet { [second] url in
            if url == second.url { throw AppFailure(message: "This video is private.") }
            return .minute()
        }
        await open(first, in: model)
        model.floatingPlayerChanged(open: true)
        model.openVideo(second)
        await until({ model.error != nil && !model.loading })
        await failForGood(model)
        model.retry()
        await playing(first, in: model)
        model.stop()
    }

    @Test func tryAgainStartsWhereTheLinkSaid() async {
        let answers = Answer<FeatherTube.Stream>(), start = ContinuousClock.now
        let model = PlayerModel.quiet { _ in try await answers() }
        model.open(first.url.absoluteString + "&t=20", video: first)
        await until({ answers.isWaiting }); answers.fail()
        await until({ model.phase == .failed })
        model.retry()
        await until({ answers.isWaiting }); answers.give(.minute())
        await playing(first, in: model)
        #expect(model.isOn(from: 20, since: start))
        model.stop()
    }

    /// In the Floating Player its card is still there to click, and that's as good as Try Again.
    @Test func choosingAVideoThatFailedOpensItAgain() async {
        let video = FeedVideo.sample(77, duration: 60), start = ContinuousClock.now
        let streams = MediaEngine.shared.streams, key = Resolver.playbackCacheKey(video.url, height: 1080, av1: false)
        var asked = 0
        let model = PlayerModel.quiet { _ in
            asked += 1
            streams.restore(.minute(), for: key, until: .distantFuture)   // as the resolver does
            return .minute()
        }
        model.maxHeight = 1080
        await open(video, in: model)
        model.floatingPlayerChanged(open: true)
        await failForGood(model)
        #expect(Resolver.cachedPlayback(key) == nil, "the stream that failed isn't used again")
        model.openVideo(video, startAt: 20)
        await playing(video, in: model)
        #expect(asked == 3 && model.playbackFailure == nil && model.isOn(from: 20, since: start))
        await failForGood(model)
        model.open(video.url.absoluteString + "&t=30")
        await playing(video, in: model)
        #expect(model.playbackFailure == nil && model.isOn(from: 30, since: start))
        streams.forget(key)
        model.stop()
    }

    @Test func switchingWithNoPictureToHoldSaysItIsLoading() async {
        let answers = Answer<FeatherTube.Stream>()
        let model = PlayerModel.quiet { _ in try await answers() }
        model.openVideo(first)
        await until({ answers.isWaiting }); answers.give(.minute())
        await playing(first, in: model)
        model.setAudioOnly(true)
        await until({ answers.isWaiting }); answers.give(.minute())
        await until({ !model.loading })
        #expect(!model.frameHeld)
        model.stop()
    }

    /// A resume position past a sponsor at the start: the clock reads 0 until the seek there lands.
    @Test func aSkipWaitsForTheSeekOnItsWay() async throws {
        let segment = try JSONDecoder().decode(SponsorSegment.self, from: Data(#"{"category":"sponsor","actionType":"skip","segment":[0,12]}"#.utf8))
        SponsorBlock.cache[first.id] = [segment]
        defer { SponsorBlock.cache[first.id] = nil }
        let player = AVPlayer(playerItem: AVPlayerItem(url: TestMedia.minute))
        var landing = 40.0, seeks: [Double] = []
        let sponsors = SponsorBlock(player: player, seek: { to, _ in seeks.append(to) }, skipped: { _ in })
        sponsors.position = { landing }
        var drawn = false
        sponsors.spansChanged = { drawn = !$0.isEmpty }
        sponsors.start(videoID: first.id, duration: 60)
        await until({ drawn })
        #expect(seeks.isEmpty)
        drawn = false; landing = 5
        sponsors.start(videoID: first.id, duration: 60)
        await until({ drawn && !seeks.isEmpty })
        #expect(seeks.first.map { abs($0 - 12.03) < 0.01 } == true)
    }

    @Test func aChannelIsReadFromItsPage() throws {
        let id = "UC" + String(repeating: "a", count: 22)
        let page = #"<meta property="og:title" content="Tom &amp; Jo"><script>{"channelMetadataRenderer": {"x": 1, "externalId": "\#(id)"}}</script>"#
        let channel = try PublicChannel.channel(inPage: page, input: "@tomjo")
        #expect(channel.id == id && channel.title == "Tom & Jo")
        #expect(throws: AppFailure.self) { try PublicChannel.channel(inPage: "<html></html>", input: "@tomjo") }
    }

    /// YouTube's "Sign in to confirm you're not a bot": signed out there's something to do about it, signed in only to wait.
    @Test(arguments: [false, true]) func aBotCheckOffersSigningInOnlySignedOut(_ signedIn: Bool) async throws {
        let model = PlayerModel.quiet { _ in throw AppFailure(message: "ERROR: [youtube] abcdefghijk: Sign in to confirm you’re not a bot. Use --cookies-from-browser") }
        model.signedIn = { signedIn }
        var asked = 0
        model.signIn = { asked += 1 }
        model.openVideo(first)
        await until({ model.playbackFailure != nil })
        let kind = FailureMessage.Kind(message: try #require(model.playbackFailure)), actions = PlaybackFailureAction.available(for: kind, url: nil)
        #expect(kind == (signedIn ? .botCheck : .signInNeeded) && actions == (signedIn ? [.tryAgain] : [.signIn, .tryAgain]))
        actions.first?.perform(model: model)
        #expect(asked == (signedIn ? 0 : 1))
        model.stop()
    }

    /// A session YouTube no longer takes: signing in again is the button, not the way to a setting.
    @Test func aRejectedSessionOffersSigningInAgain() {
        let model = PlayerModel.quiet()
        var asked = 0
        model.signIn = { asked += 1 }
        let actions = PlaybackFailureAction.available(for: .sessionRejected, url: nil)
        #expect(actions.map(\.title) == ["Sign In Again…", "Try Again"])
        actions.first?.perform(model: model)
        #expect(asked == 1)
    }
}
