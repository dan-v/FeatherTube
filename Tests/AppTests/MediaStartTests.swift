import AVFoundation
import MediaFixtures
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Starts against a media server on this Mac that stalls, refuses and answers when told to. No network, no account.
/// One at a time: the indexes and the server's address rules are the app's own, shared.
@MainActor @Suite(.serialized) struct MediaStartTests {
    /// Fifteen seconds in three sizes, made once.
    static let media = Task { @MainActor in
        async let high = FragmentedMedia.video(width: 640, height: 360, seconds: 15, bitRate: 900_000, frameRate: 10)
        async let middle = FragmentedMedia.video(width: 480, height: 270, seconds: 15, bitRate: 500_000, frameRate: 10)
        async let low = FragmentedMedia.video(width: 320, height: 180, seconds: 15, bitRate: 200_000, frameRate: 10)
        async let sound = FragmentedMedia.audio(seconds: 15)
        return try await ["high": high, "middle": middle, "low": low, "sound": sound]
    }

    func serve() async throws -> DistantServer {
        IndexedMedia.allowLocalFixtures = true
        IndexStore.shared.clear(); NetworkConditions.shared.forgetThroughput()
        let server = DistantServer()
        for (name, media) in try await Self.media.value { server.add(name, media.data) }
        return server
    }

    /// YouTube's answer for that video: `high` picked, the others listed. Nothing is known of the network, so a start opens on `high`
    /// unless its listed rate is over 2 Mbit/s.
    func stream(_ server: DistantServer, topRate: Double = 900) throws -> FeatherTube.Stream {
        func video(_ name: String, _ width: Int, _ height: Int, _ rate: Double) -> [String: Any] {
            ["format_id": name, "url": server.url(name).absoluteString, "width": width, "height": height, "fps": 10, "vcodec": "avc1.64001e", "acodec": "none", "ext": "mp4", "protocol": "http", "tbr": rate]
        }
        let sound: [String: Any] = ["format_id": "sound", "url": server.url("sound").absoluteString, "vcodec": "none", "acodec": "mp4a.40.2", "ext": "m4a", "protocol": "http", "tbr": 128]
        let formats = [video("high", 640, 360, topRate), video("middle", 480, 270, 500), video("low", 320, 180, 200), sound]
        let answer: [String: Any] = ["title": "Fifteen seconds", "width": 640, "height": 360, "fps": 10, "duration": 15, "vcodec": "avc1.64001e", "acodec": "mp4a.40.2", "requested_formats": [formats[0], sound]]
        var stream = try JSONDecoder().decode(FeatherTube.Stream.self, from: JSONSerialization.data(withJSONObject: answer))
        stream.formatSummaries = try JSONDecoder().decode([AdaptiveVideoFormat].self, from: JSONSerialization.data(withJSONObject: formats))
        return stream
    }

    func seconds(_ work: () async throws -> Void) async rethrows -> Double {
        let began = Date()
        try await work()
        return Date().timeIntervalSince(began)
    }

    // MARK: One index read

    @Test func aSilentServerIsAnsweredForByTheOther() async throws {
        let server = try await serve(), other = try await serve(), log = IndexReadLog()
        server.next("high", .silence)
        let took = try await seconds { _ = try await MediaIndexLoader.load([server.url("high"), other.url("high")], deadline: Date() + 5, log: log) }
        #expect(took >= 0.29 && other.count("high") == 1 && server.count("high") == 1)
        #expect(log.summary.map { $0["server"] as? String } == ["own", "other"] && log.summary.map { $0["won"] as? Int } == [nil, 1])
        #expect(log.summary[1]["first_byte"] as? Int != nil && log.summary[0]["first_byte"] == nil)
    }

    @Test func anAnswerInTimeAsksNobodyElse() async throws {
        // In time is 0.3 s, which a busy Mac can miss: it gets another go.
        var asked = 1, tries = 0
        while asked > 0, tries < 5 {
            tries += 1
            let server = try await serve(), other = try await serve()
            _ = try await MediaIndexLoader.load([server.url("high"), other.url("high")], deadline: Date() + 5)
            try await Task.sleep(for: .milliseconds(400))
            asked = other.count("high")
            #expect(server.count("high") == 1)
        }
        #expect(asked == 0)
    }

    @Test(arguments: [DistantServer.Trouble.reset, .status(503)])
    func aServerThatFailsIsAnsweredForAtOnce(trouble: DistantServer.Trouble) async throws {
        let server = try await serve(), other = try await serve()
        server.every("high", trouble)
        // Sooner than a silent one is. A busy Mac gets another go at that.
        var quickest = Double.infinity, tries = 0
        while quickest >= 0.29, tries < 5 {
            tries += 1
            quickest = min(quickest, try await seconds { _ = try await MediaIndexLoader.load([server.url("high"), other.url("high")], deadline: Date() + 5) })
            #expect(other.count("high") == tries)
        }
        #expect(quickest < 0.29)
    }

    @Test func aRefusalIsFinal() async throws {
        let server = try await serve(), other = try await serve()
        server.every("high", .status(403))
        await #expect(throws: FragmentIndex.Failure.refused) { try await MediaIndexLoader.load([server.url("high"), other.url("high")], deadline: Date() + 5) }
        #expect(other.count("high") == 0)
    }

    @Test func theOtherServersRefusalLeavesTheFirstItsTime() async throws {
        let server = try await serve(), other = try await serve()
        server.next("high", .delay(0.6)); other.every("high", .status(403))
        _ = try await MediaIndexLoader.load([server.url("high"), other.url("high")], deadline: Date() + 5)
        #expect(other.count("high") == 1)
    }

    // MARK: Waiting for one

    @Test func nobodyWaitsLongerThanTwoSeconds() async throws {
        let server = try await serve()
        server.every("high", .silence)
        let took = await seconds { await #expect(throws: URLError(.timedOut)) { try await IndexStore.shared.index(for: server.url("high")) } }
        #expect(took > 1.9 && took < 6)
        // Asked again, the stalled read isn't joined: a new one is made, and answered.
        server.every("high", nil)
        _ = try await IndexStore.shared.index(for: server.url("high"))
        #expect(IndexStore.shared.reading == 0)
    }

    /// AVPlayer never asks twice for a size's playlist, so a moment without a connection mustn't cost the video that size.
    @Test func aMomentsTroubleDoesntCostASize() async throws {
        let server = try await serve()
        server.every("high", .reset)
        let back = Task { try await Task.sleep(for: .seconds(0.8)); server.every("high", nil) }
        _ = try await IndexStore.shared.persistentIndex(for: server.url("high"), within: 8)
        try await back.value
        // Dead for good, or refused, it's given up on.
        server.every("middle", .reset); server.every("low", .status(403))
        let dead = await seconds { await #expect(throws: (any Error).self) { try await IndexStore.shared.persistentIndex(for: server.url("middle"), within: 1.2) } }
        let refused = await seconds { await #expect(throws: FragmentIndex.Failure.self) { try await IndexStore.shared.persistentIndex(for: server.url("low"), within: 5) } }
        #expect(dead < 6 && refused < 4 && server.count("low") == 1)
    }

    // MARK: Starts

    @Test func aStalledRungDoesNotHoldTheStart() async throws {
        let server = try await serve()
        server.every("high", .silence)
        let prepared = try await NativeMedia.item(for: stream(server))
        #expect(prepared.variantCount == 3, "the next rung down starts instead")
        #expect(server.count("middle") == 1 && server.count("low") == 0)
    }

    /// Having found the line fast, AVPlayer opened on the top rung whatever was listed first, and the start waited for its
    /// index. So this plays once on a quick server before the slow one.
    @Test func aSlowTopRungJoinsLate() async throws {
        func start(_ server: DistantServer) async throws -> (seconds: Double, height: Int?) {
            let prepared = try await NativeMedia.item(for: stream(server, topRate: 4000)), player = AVPlayer(), output = AVPlayerItemVideoOutput()
            player.isMuted = true
            prepared.item.add(output)
            player.replaceCurrentItem(with: prepared.item)
            player.play()
            defer { player.pause(); player.replaceCurrentItem(with: nil) }
            let took = await seconds { await until({ player.currentTime().seconds > 0.1 }, "it plays") }
            let height = output.pixelBufferAndDisplayTime(forItemTime: player.currentTime()).pixelBuffer?.withUnsafeBuffer { CVPixelBufferGetHeight($0) }
            withExtendedLifetime(prepared) {}
            return (took, height)
        }
        for _ in 0..<2 { _ = try await start(serve()) }
        let server = try await serve()
        server.every("high", .delay(20))
        let slow = try await start(server)
        #expect(slow.seconds < 15 && slow.height == 270, "it plays without the top rung")
    }

    @Test func aWarmStartIsInWithinTheClicksOwnTurn() async throws {
        let server = try await serve(), stream = try stream(server)
        await IndexedMedia.warm(stream)
        #expect(IndexedMedia.isCached(stream) == true)
        let model = PlayerModel.quiet(library: .empty(), stream: { _ in stream })
        model.open(FeedVideo.sample(1).url.absoluteString, video: .sample(1))
        #expect(model.player.currentItem != nil, "no turn of the main actor passed")
        await until({ model.player.currentItem?.status == .readyToPlay && model.seconds > 0 }, "and it plays")
        model.stop()
    }

    /// A pressed on the way in counts for the video that's coming, whatever has been made of it so far.
    @Test(arguments: [true, false]) func audioOnlySwitchedWhileAVideoOpensIsWhatPlays(on: Bool) async throws {
        let server = try await serve(), stream = try stream(server), model = PlayerModel.quiet { _ in stream }
        model.setAudioOnly(!on)
        server.set { $0.hanging = true }
        model.openVideo(.sample(1))
        await until({ server.count("sound") > 0 }, "it's being made")
        model.setAudioOnly(on)
        server.set { $0.hanging = false }
        await until({ model.phase == .playing }, "it plays")
        #expect(model.audioOnly == on && model.audioOnlyInstalled == on)
        model.stop()
    }

    /// Slow, but it answers: the first try gives up after two seconds, the second waits for it, and nothing is said.
    @Test func slowServersAreWaitedForTheSecondTime() async throws {
        let server = try await serve(), stream = try stream(server), network = FakeNetwork()
        for name in ["high", "middle", "low", "sound"] { server.every(name, .delay(5)) }
        var asked = 0, failed = false
        let model = PlayerModel.quiet(recovery: PlaybackRecovery(network: network.source)) { _ in asked += 1; return stream }
        model.openVideo(.sample(1))
        let began = Date()
        while model.player.currentItem == nil, !failed, Date().timeIntervalSince(began) < 40 {
            failed = model.phase == .failed
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.player.currentItem != nil && !failed && asked == 2)
        model.stop()
    }

    /// Over a picture that plays on nothing asks again, so the one try has as long as a read may take: a switch, and another video under
    /// the Floating Player.
    @Test func aSlowServerHasTimeWhileThePicturePlaysOn() async throws {
        let quick = try await serve(), slow = try await serve(), first = try stream(quick), second = try stream(slow), network = FakeNetwork()
        let model = PlayerModel.quiet(recovery: PlaybackRecovery(network: network.source)) { url in url == FeedVideo.sample(1).url ? first : second }
        model.openVideo(.sample(1))
        await until({ model.phase == .playing }, "it plays")
        IndexStore.shared.clear()   // the smaller sizes are read ahead
        quick.every("low", .delay(3))
        var before = model.player.currentItem
        model.setQuality(180)
        await until({ !model.loading })
        #expect(model.player.currentItem !== before && model.qualityOverride == 180 && model.error == nil)

        model.floatingPlayerChanged(open: true)
        for name in ["high", "middle", "low", "sound"] { slow.every(name, .delay(3)) }
        before = model.player.currentItem
        model.openVideo(.sample(2))
        await until({ !model.loading })
        #expect(model.player.currentItem !== before && model.currentVideo?.id == FeedVideo.sample(2).id && model.error == nil)
        model.stop()
    }

    @Test func aPictureAndSoundOfDifferentLengthsSaySo() async throws {
        let server = try await serve(), stream = try stream(server)
        server.add("sound", try await FragmentedMedia.audio(seconds: 10).data)
        let model = PlayerModel.quiet { _ in stream }
        model.openVideo(.sample(1))
        await until({ model.phase == .failed })
        let lengths = model.startup.details["mismatched_lengths"] as? [String: Double]
        #expect(model.playbackFailure?.contains("picture and sound") == true && abs((lengths?["picture"] ?? 0) - 15) < 0.5 && abs((lengths?["sound"] ?? 0) - 10) < 0.5)
        model.stop()
    }

    @Test func whatWasFetchedAheadIsUsedWhateverWasLearnedSince() async throws {
        let server = try await serve(), stream = try stream(server, topRate: 4000)
        await IndexedMedia.warm(stream)
        NetworkConditions.shared.note(throughput: 200_000_000)
        _ = try await NativeMedia.item(for: stream)
        #expect(server.count("middle") == 1 && server.count("high") == 0)
    }

    // MARK: A card's preview

    /// VoiceOver pressed one card while the pointer rested on another: it opened from where the other's preview was, with its picture.
    @Test(arguments: [3, 4]) func aPreviewGoesOnlyWithItsOwnCard(pressed: Int) async throws {
        let server = try await serve(), app = AppModel.quiet(), preview = app.hoverPreview
        let stage = GridStage(GridStage.content([30]), app: app), videos = stage.grid.videos, pointer = try #require(stage.grid.pointer)
        pointer.intent.enter(videos[3], plays: false)
        preview.start(owner: pointer.intent.owner, cachedStream: try stream(server), cacheKey: "")
        await until({ preview.revealed && preview.player?.currentTime().seconds ?? 0 > 0.3 }, "it plays")
        #expect(GridCardElement(id: videos[pressed].id, grid: stage.grid).accessibilityPerformPress())
        #expect(app.playback.currentVideo == videos[pressed])
        #expect((app.playback.startup.details["hover_preview_position"] != nil) == (pressed == 3))
        #expect(preview.owner == nil, "over either way")
        app.playback.stop()
    }
}
