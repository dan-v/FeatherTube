import AVFoundation
import Foundation
import MediaFixtures
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Real video through AVPlayer over a connection the tests slow and cut, each on its own server. They take half a minute
/// or more between them, so they run when asked for: `scripts/yt check`, or `scripts/yt test playback`.
@MainActor @Suite(.enabled(if: RealPlayback.wanted)) struct RealPlaybackTests {
    let video = FeedVideo.sample(1, duration: MadeMedia.duration)

    /// For what AVPlayer decides in its own time.
    func eventually(_ condition: () -> Bool, _ what: Comment = "", within seconds: Double = 40, sourceLocation: SourceLocation = #_sourceLocation) async {
        let limit = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < limit {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out. \(what)", sourceLocation: sourceLocation)
    }

    /// The model, the server its stream comes from, and what is asked of YouTube.
    @MainActor final class Show {
        let server: DistantServer, library = PlaybackLibrary.empty()
        /// What the next answers are like, and how many have been asked for.
        var change: DistantServer.Change, asked = 0, answers = true
        private(set) var model: PlayerModel!
        init(_ server: DistantServer, _ change: DistantServer.Change = .init(), recovery: PlaybackRecovery? = nil, reports: WatchReporter? = nil) {
            self.server = server; self.change = change
            model = PlayerModel.quiet(library: library, recovery: recovery, reports: reports) { [unowned self] _ in
                asked += 1
                guard answers else { try await Task.sleep(for: .milliseconds(20)); throw AppFailure(message: "The helper stopped.") }
                return server.stream(self.change)
            }
            model.maxHeight = 720
        }
        var item: AVPlayerItem? { model.player.currentItem }
        var ready: Bool { !model.loading && !model.switchingQuality && model.seekTarget == nil && item?.status == .readyToPlay }
        var playing: Bool { ready && model.phase == .playing && model.seconds > 0.1 }
        /// The height of the frame on screen now.
        func height(_ output: AVPlayerItemVideoOutput) -> Int {
            output.pixelBufferAndDisplayTime(forItemTime: model.player.currentTime()).pixelBuffer?.withUnsafeBuffer { CVPixelBufferGetHeight($0) } ?? 0
        }
    }

    // MARK: Quality

    /// Up when the connection gets better and down when it slows, in one item with no jump and nothing asked of YouTube, though the
    /// size between them can't be read.
    @Test func thePictureFollowsTheConnection() async throws {
        let server = try await DistantServer.made(["middle.mp4": MadeMedia.files.value["low.mp4"]!])
        server.set { $0.bytesPerSecond = 45_000 }
        server.every("middle.mp4", .noRange)
        let show = Show(server, .init(middle: true)), model = show.model!
        model.openVideo(video)
        await eventually { show.item != nil }
        let item = try #require(show.item), output = AVPlayerItemVideoOutput()
        item.add(output)
        #expect(model.adaptiveVariantCount == 3, "a slow start keeps a small size to fall back on")
        var height = 0, last = 0.0, backwards = false
        func shows(_ wanted: Int) -> Bool {
            let now = model.seconds
            if now.isFinite { backwards = backwards || now + 0.25 < last; last = now }
            let decoded = show.height(output)
            if decoded > 0 { height = decoded }
            return height == wanted && model.player.timeControlStatus == .playing
        }
        await eventually({ shows(180) }, "it starts small")
        server.set { $0.bytesPerSecond = 10_000_000 }
        await eventually({ shows(720) }, "it climbs", within: 90)
        server.set { $0.bytesPerSecond = 45_000 }
        await eventually({ shows(180) }, "and comes down", within: 90)
        #expect(server.count("high.mp4") > 1 && show.item === item && !backwards && show.asked == 1)
        model.stop()
    }

    /// Paused, a quality or language change leaves you paused where you were, from the stream already known.
    @Test func switchingKeepsYourPlaceAndYourPause() async throws {
        let server = try await DistantServer.made(["captions.vtt": Data("WEBVTT\n\n00:00:00.000 --> 00:02:00.000\nMade here\n".utf8)])
        let show = Show(server, .init(spanish: true)), model = show.model!
        model.openVideo(video, startAt: 20)
        await eventually { show.playing }
        model.togglePlayback()
        let place = model.seconds, first = show.item
        show.library.removeWatchRecord(id: video.id)
        model.setQuality(720)
        await eventually { show.item !== first && show.ready && abs(model.seconds - place) < 0.2 }
        #expect(!model.wantsToPlay && model.player.rate == 0 && model.adaptiveVariantCount == 1)
        model.saveProgress()
        #expect(show.library.state.record(for: video.id) == nil, "taken out of History, it stays out")
        model.captions.select("en")
        await eventually { model.captions.text != nil }
        let fixed = show.item
        model.setAudio("140-es")
        await eventually { show.item !== fixed && show.ready }
        #expect(!model.wantsToPlay && model.captions.selected == "en")
        let spanish = show.item
        model.setQuality(nil)
        await eventually { show.item !== spanish && show.ready }
        #expect(model.adaptiveVariantCount == 2 && !model.wantsToPlay && model.audioOverride == "140-es" && show.asked == 1)
        model.stop()
    }

    // MARK: Captions and the end

    /// Back a little with captions on, off again where you were. Then the end, where the sound stops a little before the picture and
    /// the last caption leaves with it.
    @Test func whatWasThatAndTheEnd() async throws {
        let server = try await DistantServer.made(["captions.vtt": Data("WEBVTT\n\n00:00:00.000 --> 00:02:00.000\nMade here\n".utf8)])
        let show = Show(server), model = show.model!
        model.openVideo(video, startAt: 1.5)
        await eventually { show.playing }
        model.togglePlayback()
        model.captions.select(nil)
        await withCheckedContinuation { done in model.seek(to: 1.5) { _ in done.resume() } }
        #expect(abs(model.seconds - 1.5) < 0.16)
        model.rewindWithCaptions()
        await eventually { model.seconds < 0.2 && model.seekTarget == nil }
        #expect(!model.wantsToPlay && model.captions.selected == "en")
        model.togglePlayback()
        await eventually { model.captions.selected == nil }
        #expect(model.seconds >= 1.4)
        model.captions.select("en")
        model.seek(to: MadeMedia.duration - 0.5)
        await eventually({ model.phase == .ended }, "it ends though its tracks end apart")
        #expect(model.player.rate == 0 && !model.wantsToPlay && model.captions.text == nil)
        model.seek(to: 0)
        await eventually { model.captions.text != nil }
        model.stop()
    }

    /// A loop to the very end isn't an end. Then it stops once, with the queue as it was; the next end goes on; and a stop set
    /// on a video in Up Next holds for that one.
    @Test func whatHappensAtTheEnd() async throws {
        let show = Show(try await DistantServer.made()), model = show.model!, queue = show.library, next = FeedVideo.sample(2, duration: MadeMedia.duration), end = MadeMedia.duration - 0.3
        model.continuesQueue = true
        queue.enqueue(next)
        model.openVideo(video)
        await eventually { show.playing }
        let item = show.item, length = try #require(item?.duration.seconds)
        model.stopsAfterThisVideo = true
        model.setLoopEnd(length); model.setLoopStart(length - 3)
        model.seek(to: end)
        await eventually({ (length - 3.5..<length - 0.5).contains(model.seconds) && model.seekTarget == nil }, "the loop goes round")
        #expect(model.stopsAfterThisVideo && model.phase != .ended && show.item === item)
        model.clearLoop()
        model.seek(to: end)
        await eventually { model.phase == .ended }
        try await Task.sleep(for: .milliseconds(100))
        #expect(show.item === item && !model.loading && !model.wantsToPlay && queue.queue.map(\.id) == [next.id] && !model.stopsAfterThisVideo)
        model.togglePlayback()
        await eventually { show.playing }
        model.seek(to: end)
        await eventually({ model.currentVideo?.id == next.id && show.playing }, "Up Next goes on")
        #expect(queue.queue.isEmpty)
        queue.enqueue(video)
        model.stopAfterQueuedID = next.id
        model.seek(to: end)
        await eventually { model.phase == .ended }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.currentVideo?.id == next.id && queue.queue.map(\.id) == [video.id] && model.stopAfterQueuedID == nil && !model.wantsToPlay)
        // Opening another video keeps the one wish and drops the other, whose video isn't coming; closing drops both.
        queue.apply(.remove(id: video.id))
        model.stopsAfterThisVideo = true; model.stopAfterQueuedID = next.id
        model.openVideo(video)
        await eventually { model.currentVideo?.id == video.id && show.ready }
        #expect(model.stopsAfterThisVideo && model.stopAfterQueuedID == nil)
        model.stop()
        #expect(!model.stopsAfterThisVideo)
    }

    // MARK: What is said of it

    /// Real positions, one opening report however the quality changes, and the end counted once.
    @Test func whatIsReportedIsWhatWasPlayed() async throws {
        var sent: [URL] = [], finished: [String] = []
        let addresses = WatchTracking(playback: URL(string: "https://s.youtube.com/api/stats/playback?docid=x")!, watchtime: URL(string: "https://s.youtube.com/api/stats/watchtime?docid=x")!)!
        let show = Show(try await DistantServer.made(), reports: WatchReporter(tracking: { _ in addresses }, send: { sent.append($0) }, enabled: { true }, signedIn: { true },
                                                                       historyPaused: { false }, developmentSession: { false }))
        let model = show.model!
        // As Watch Later cleans itself: how far counts as finished is its rule.
        model.onWatchFinished = { video, reachedEnd, position in
            if WatchLaterCleanup.qualifies(enabled: true, signedIn: true, developmentSession: false, inWatchLater: true,
                                           reachedEnd: reachedEnd, position: position, duration: video.duration) { finished.append(video.id) }
        }
        model.openVideo(video)
        await eventually { show.playing && model.seconds > 6 }
        model.togglePlayback()
        let paused = model.seconds
        await eventually { sent.count == 2 }
        #expect(sent.map(\.lastPathComponent) == ["playback", "watchtime"])
        let reached = URLComponents(url: try #require(sent.last), resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "et" }?.value.flatMap(Double.init)
        #expect(abs((reached ?? -10) - paused) < 1)
        let item = show.item
        model.togglePlayback(); model.setQuality(720)
        await eventually { show.item !== item && show.playing && model.seconds > paused + 3 }
        #expect(sent.count == 2)
        model.seek(to: MadeMedia.duration - 0.3)
        await eventually { model.phase == .ended && sent.count == 3 }
        #expect(sent.last?.lastPathComponent == "watchtime", "one watch opens once")
        model.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent.count == 3 && finished == [video.id])
        // Left in the middle it isn't finished; left in the outro it is.
        for (place, count) in [(20.0, 1), (MadeMedia.duration - 5, 2)] {
            model.openVideo(video, startAt: place)
            await eventually { show.playing && abs(model.seconds - place) < 2 }
            model.stop()
            #expect(finished.count == count, "left at \(Int(place)) s")
        }
    }

    // MARK: Previews

    @Test func aPreviewIsMutedAloneAndHandsItsPlaceOver() async throws {
        let server = try await DistantServer.made(), stream = server.stream(), preview = HoverPreview(), owner = UUID()
        func seconds(_ preview: HoverPreview) -> Double { preview.player?.currentTime().seconds ?? 0 }
        preview.start(owner: owner, cachedStream: stream, cacheKey: "")
        await eventually { seconds(preview) > 0.1 }
        #expect(preview.player?.isMuted == true)
        preview.toggleMute(owner: owner)
        #expect(preview.player?.isMuted == false)
        await eventually { seconds(preview) > 1 }
        #expect(preview.handoff(owner: UUID()) == nil && (preview.handoff(owner: owner)?.seconds ?? 0) > 1)
        preview.stop(owner: UUID())
        #expect(preview.owner == owner)
        let next = UUID()
        preview.start(owner: next, cachedStream: stream, cacheKey: "")
        await eventually { preview.owner == next && seconds(preview) > 0.1 }
        #expect(preview.muted && preview.player?.isMuted == true, "each starts muted")
        preview.stop(owner: next)
        #expect(preview.owner == nil && preview.player == nil)

        let show = Show(server), app = AppModel.quiet(playback: show.model)
        app.hoverPreview.start(owner: owner, cachedStream: stream, cacheKey: "")
        await eventually { seconds(app.hoverPreview) >= 1 }
        let place = seconds(app.hoverPreview)
        app.play(video, previewOwner: owner)
        app.hoverPreview.stop(owner: owner)
        await eventually { show.model.currentVideo?.id == video.id && show.playing }
        #expect(abs(show.model.seconds - place) < 2)
        let handed = show.model.startup.details["hover_preview_position"] as? Double
        #expect(abs((handed ?? -1) - place) < 0.2)
        show.model.stop()
    }

    // MARK: Failures

    /// Clicks that fail over a video the Floating Player keeps: it has its quality and its sound back, however many there were.
    @Test func aFailedClickGivesTheChoicesBack() async throws {
        let show = Show(try await DistantServer.made(), .init(spanish: true)), model = show.model!
        model.openVideo(video)
        await eventually { show.playing }
        model.setQuality(720)
        await eventually { show.ready }
        model.setAudio("140-es")
        await eventually { show.ready && model.audioOverride == "140-es" }
        model.floatingPlayerChanged(open: true)
        show.answers = false
        model.openVideo(.sample(2))
        model.openVideo(.sample(3))
        await eventually { model.error != nil && !model.loading }
        #expect(model.currentVideo?.id == video.id && model.qualityOverride == 720 && model.audioOverride == "140-es")
        let fixed = show.item
        model.setQuality(nil)
        await eventually({ show.item !== fixed && show.ready }, "its menu works")
        #expect(show.asked == 3 && model.audioOverride == "140-es", "from the stream it had")
        model.stop()
    }

    /// While the next video opens there's nothing of this one to choose from.
    @Test func aVideoThatsLeavingTakesItsChoicesWithIt() async throws {
        let show = Show(try await DistantServer.made(), .init(spanish: true)), model = show.model!
        model.openVideo(video)
        await eventually { show.playing }
        #expect(model.audioChoices.count == 2)
        show.change.mark = "next=1"   // files not read yet: with those in hand it would be in within this turn
        model.openVideo(.sample(2))
        #expect(model.player.currentItem == nil && model.audioChoices.isEmpty)
        model.setAudio("140-es")
        #expect(model.audioOverride == nil && !model.switchingQuality)
        model.stop()
        #expect(model.videoAspectRatio == 16 / 9 && model.resumedAt == nil && model.qualityTiers.isEmpty && !model.hasSelection)
    }

    /// The addresses run out while it plays: with nothing to replace them it says so, and Try Again carries on; run out again,
    /// it recovers by itself where the seek was going.
    @Test func addressesThatRunOut() async throws {
        let server = try await DistantServer.made(), show = Show(server, recovery: PlaybackRecovery(waits: .init(window: 0))), model = show.model!
        model.openVideo(video)
        await eventually { show.playing }
        let expired = show.item
        show.answers = false
        server.set { $0.refusing = true; $0.allowed = "fresh" }
        model.seek(to: 80)
        await eventually({ model.phase == .failed }, "nothing can resolve", within: 60)
        #expect(model.playbackFailure != nil)
        show.answers = true; show.change.mark = "fresh=1"
        model.togglePlayback()
        await eventually { show.playing && show.item !== expired }
        let recovered = show.item, asked = show.asked
        server.set { $0.allowed = "newer" }
        show.change.mark = "newer=1"
        model.seek(to: 40)   // somewhere it hasn't loaded
        await eventually({ show.playing && show.item !== recovered }, "recovered by itself", within: 60)
        #expect(model.playbackFailure == nil && abs(model.seconds - 40) < 15 && show.asked == asked + 1)
        model.stop()
    }

    /// Refused before the other sizes were read: the player can only go to a size that can't be read either, and mustn't ask for
    /// that one for ever.
    @Test func addressesThatRunOutBeforeEverySizeIsRead() async throws {
        let server = try await DistantServer.made(), show = Show(server, recovery: PlaybackRecovery(waits: .init(window: 0))), model = show.model!
        server.every("high.mp4", .status(403))
        model.openVideo(video)
        await eventually({ show.playing }, "it plays without the size that can't be read")
        let expired = show.item
        server.set { $0.refusing = true; $0.allowed = "fresh" }
        server.every("high.mp4", nil)
        show.change.mark = "fresh=1"
        model.seek(to: 80)
        await eventually({ show.playing && show.item !== expired }, "recovered by itself", within: 30)
        #expect(abs(model.seconds - 80) < 15 && show.asked == 2)
        model.stop()
    }

    /// The connection goes while it plays, the server resetting everything: it fails, waits, and plays on where it was.
    @Test func aConnectionThatGoesAndComesBack() async throws {
        let server = try await DistantServer.made(), network = FakeNetwork()
        let show = Show(server, recovery: PlaybackRecovery(waits: .init(window: 0, settle: 0), network: network.source)), model = show.model!
        model.openVideo(video)
        await eventually { show.playing }
        server.set { $0.gone = true }; network.report(false)
        model.seek(to: 80)
        await eventually({ model.phase == .failed }, within: 60)
        #expect(network.listening == 1 && show.asked == 1 && model.playbackFailure == FailureMessage.unreachable && !model.wantsToPlay)
        server.set { $0.gone = false }; show.change.mark = "again=1"; network.report(true)
        await eventually { show.playing }
        #expect(abs(model.seconds - 80) < 15 && show.asked == 2 && network.listening == 0)
        model.stop()
    }

    /// A connection gone quiet, with no error: left to AVPlayer until the network has been away and back.
    @Test func aStallThatOutlastsTheConnectionsReturnReopens() async throws {
        let server = try await DistantServer.made(), network = FakeNetwork()
        let show = Show(server, recovery: PlaybackRecovery(waits: .init(window: 0, patience: 0.2, settle: 0, stallSettle: 1), network: network.source)), model = show.model!
        model.openVideo(video)
        await eventually { show.playing }
        server.set { $0.hanging = true }
        model.seek(to: 80)
        await eventually({ network.listening == 1 }, "it stalls")
        try await Task.sleep(for: .milliseconds(500))
        #expect(show.asked == 1, "a slow connection that never went away")
        network.report(false); network.report(true)
        await eventually { show.asked == 2 }
        server.set { $0.hanging = false }
        await eventually { show.playing }
        #expect(network.listening == 0)

        // One that ends by itself reopens nothing.
        server.set { $0.hanging = true }
        model.seek(to: 30)
        await eventually { network.listening == 1 }
        network.report(false); network.report(true)
        server.set { $0.hanging = false }
        await eventually { show.playing && network.listening == 0 }
        try await Task.sleep(for: .milliseconds(1200))
        #expect(show.asked == 2)

        // Paused meanwhile, it stops listening, and the connection's return doesn't start it.
        server.set { $0.hanging = true }
        model.seek(to: 100)
        await eventually { network.listening == 1 }
        network.report(false)
        model.togglePlayback()
        await eventually { network.listening == 0 }
        network.report(true)
        server.set { $0.hanging = false }
        try await Task.sleep(for: .milliseconds(1200))
        #expect(!model.wantsToPlay && model.player.rate == 0 && show.asked == 2)
        model.stop()
    }
}
