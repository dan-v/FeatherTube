import AVFoundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Captions from files made here, on a player with no window. Preferences are each test's own.
@MainActor @Suite struct CaptionTests {
    let player = AVPlayer()
    let defaults = FakePreferences()
    let captions: CaptionPlayback

    init() {
        player.isMuted = true
        let settings = SystemCaptionSettings(display: { .forcedOnly }, languages: { [] }, appearance: { .standard })
        captions = CaptionPlayback(player: player, settings: settings, defaults: defaults)
    }

    /// A track whose file says `text` from 1 s to 2 s and "then" from 2.2 s to 3 s.
    func track(_ id: String = "en", saying text: String) throws -> CaptionTrack {
        let file = TestMedia.folder.appendingPathComponent(UUID().uuidString + ".vtt")
        try Data("WEBVTT\n\n00:01.000 --> 00:02.000\n\(text)\n\n00:02.200 --> 00:03.000\nthen\n".utf8).write(to: file)
        return CaptionTrack(id: id, label: id, url: file)
    }

    func gone(_ id: String = "en") -> CaptionTrack { CaptionTrack(id: id, label: id, url: TestMedia.folder.appendingPathComponent("expired-\(UUID().uuidString).vtt")) }

    func seek(_ seconds: Double) async { _ = await player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }

    func openMinute(at seconds: Double = 0) async {
        player.replaceCurrentItem(with: AVPlayerItem(url: TestMedia.minute))
        await until({ player.currentItem?.status == .readyToPlay }, "the file is ready")
        await seek(seconds)
    }

    @Test func eachCueComesAndGoesAsItPlays() async throws {
        let file = TestMedia.folder.appendingPathComponent(UUID().uuidString + ".vtt")
        try Data("WEBVTT\n\n00:10.000 --> 00:20.000\nfirst\n\n00:30.000 --> 00:40.000\nthen\n".utf8).write(to: file)
        await openMinute()
        captions.setTracks([CaptionTrack(id: "en", label: "en", url: file)])
        captions.select("en")
        // Played over each change from just before it, with ten seconds until the next: a Mac too busy to look sooner still sees it.
        var showing: String?
        for (change, next) in [(10.0, "first"), (20, nil), (30, "then"), (40, nil)] as [(Double, String?)] {
            await seek(change - 0.2)
            await until({ captions.text == showing }, "\(showing ?? "nothing") before \(change) s")
            player.rate = 1
            await until({ captions.text == next }, "\(next ?? "nothing") from \(change) s")
            #expect(player.currentTime().seconds > change - 0.05)
            player.pause()
            showing = next
        }
    }

    @Test func aSeekShowsTheCueThere() async throws {
        await openMinute()
        captions.setTracks([try track(saying: "first")])
        captions.select("en")
        await seek(2.5)
        await until({ captions.text == "then" })
        await seek(1.5)
        await until({ captions.text == "first" })
        await seek(10)
        await until({ captions.text == nil })
    }

    /// The player reports a jump as it ends, and that mustn't bring back the cue it just took away.
    @Test func theLastCaptionStaysGoneAtTheEnd() async throws {
        await openMinute(at: 2.5)
        captions.setTracks([try track(saying: "first")])
        captions.select("en")
        await until({ captions.text == "then" })
        captions.videoEnded()
        NotificationCenter.default.post(name: AVPlayerItem.timeJumpedNotification, object: player.currentItem)
        #expect(captions.text == nil)
        await seek(1.5)
        await until({ captions.text == "first" }, "back a little, captions go on")
    }

    /// Paused overnight: the addresses have expired and playing again brings a new stream.
    @Test func captionsTurnOnAfterARecovery() async throws {
        await openMinute(at: 1.5)
        captions.setTracks([gone()])
        captions.renewTracks([try track(saying: "renewed")])
        captions.select("en")
        await until({ captions.text == "renewed" })
        #expect(captions.error == nil)
    }

    @Test func aRecoveryLeavesWhatIsShowingAlone() async throws {
        await openMinute(at: 1.5)
        captions.setTracks([try track(saying: "kept"), gone("fr")])
        captions.select("en")
        await until({ captions.text == "kept" })
        captions.renewTracks([gone()])
        #expect(captions.selected == "en" && captions.text == "kept")
        // Read once: off and on needs no address.
        captions.select(nil); captions.select("en")
        await until({ captions.text == "kept" })
        // An answer without captions doesn't take them away.
        captions.renewTracks([])
        #expect(captions.tracks.map(\.id) == ["en"])
    }

    @Test func aReadOvertakenByARecoveryUsesTheNewAddress() async throws {
        await openMinute(at: 1.5)
        captions.setTracks([gone()])
        captions.select("en")
        captions.renewTracks([try track(saying: "renewed")])
        await until({ captions.text == "renewed" })
        #expect(captions.error == nil && captions.selected == "en")
    }

    @Test func anotherVideosTrackIsReadAgain() async throws {
        await openMinute(at: 1.5)
        captions.setTracks([try track(saying: "this video")])
        captions.select("en")
        await until({ captions.text == "this video" })
        captions.setTracks([try track(saying: "the next")])   // captions were on, so they come on by themselves
        await until({ captions.text == "the next" })
    }

    @Test func aTrackThatCantBeReadSaysSoAndTurnsOff() async throws {
        captions.setTracks([gone()])
        captions.select("en")
        await until({ captions.error != nil })
        #expect(captions.selected == nil)
        captions.renewTracks([try track(saying: "renewed")])
        #expect(captions.error == nil)
    }

    @Test func rewindingWithCaptionsEndsWhereItBegan() async throws {
        await openMinute(at: 2.5)
        captions.setTracks([try track(saying: "first")])
        let rewind = try #require(captions.beginRewindCaptions(until: 2.5))
        await seek(1.5)
        captions.finishRewindSeek(id: rewind, succeeded: true)
        await until({ captions.text == "first" })
        #expect(defaults.object(forKey: "captionsOn") == nil)
        player.rate = 1
        await until({ captions.selected == nil })
        #expect(captions.text == nil && player.currentTime().seconds >= 2.4)
        player.pause()
    }

    /// It goes back past the segment, as the ±10 buttons do, and the captions last until where it began.
    @Test func rewindingWithCaptionsOverASkippedSegment() async throws {
        let video = FeedVideo.sample(9_016), model = PlayerModel.quiet(preferences: defaults) { _ in .minute() }
        SponsorBlock.cache[video.id] = [try JSONDecoder().decode(SponsorSegment.self, from: Data(#"{"category":"sponsor","actionType":"skip","segment":[15,28]}"#.utf8))]
        defer { SponsorBlock.cache[video.id] = nil }
        model.sponsorBlockEnabled = true
        defaults.set(10, forKey: CaptionPreference.rewindKey)
        model.openVideo(video, startAt: 30)
        await until({ model.phase == .playing && model.seekTarget == nil && model.sponsorSpans.contains { $0.skips } })
        model.togglePlayback()
        model.captions.setTracks([try track(saying: "first")])
        let began = model.seconds
        model.rewindWithCaptions()
        #expect(model.seekTarget.map { abs($0 - (began - 23)) < 0.1 } == true && model.captions.selected == "en")
        await until({ model.seekTarget == nil })
        model.togglePlayback()
        await until({ model.captions.selected == nil })
        #expect(model.seconds >= began - 0.1)
        model.stop()
    }

    @Test func theSystemsSettingTurnsThemOnOnceTheVideoPlays() async throws {
        await openMinute(at: 1.5)
        captions.settings = SystemCaptionSettings(display: { .alwaysOn }, languages: { ["en"] }, appearance: { .standard })
        captions.setTracks([try track(saying: "always")])
        #expect(captions.selected == nil)
        captions.playbackStarted()
        await until({ captions.text == "always" })
        #expect(defaults.object(forKey: "captionsOn") == nil)
    }
}
