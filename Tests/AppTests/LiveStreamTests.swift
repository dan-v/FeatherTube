import AVFoundation
import MediaFixtures
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// A live stream made and served on this Mac. Its playlist goes to AVPlayer as it is, so nothing here is shared with other tests.
@MainActor @Suite struct LiveStreamTests {
    /// Two minutes of sound as a live stream: the last 30 seconds that have been "sent", the time of day beside them.
    func live(_ server: DistantServer) async throws -> FeatherTube.Stream {
        let sound = try await FragmentedMedia.audio(seconds: 120, segment: 2), began = Date()
        server.add("live", sound.data)
        let index = try FragmentIndex.parse(sound.data.prefix(sound.indexEnd)), head = try #require(sound.data.range(of: Data("sidx".utf8))).lowerBound - 4
        server.page("live.m3u8") {
            let first = min(index.segments.count - 15, Int(Date().timeIntervalSince(began) / 2))
            let lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:3", "#EXT-X-MEDIA-SEQUENCE:\(first)", "#EXT-X-MAP:URI=\"live\",BYTERANGE=\"\(head)@0\"",
                         "#EXT-X-PROGRAM-DATE-TIME:" + (began + Double(first) * 2 - 30).ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))]
                + index.segments[first..<first + 15].flatMap { ["#EXTINF:\($0.duration),", "#EXT-X-BYTERANGE:\($0.length)@\($0.offset)", "live"] }
            return Data((lines.joined(separator: "\n") + "\n").utf8)
        }
        return try JSONDecoder().decode(FeatherTube.Stream.self, from: JSONSerialization.data(withJSONObject: ["title": "Live", "url": server.url("live.m3u8").absoluteString]))
    }

    /// Each item of a live stream counts from when it loaded: opened again it must find the moment, not the number.
    @Test(arguments: [true, false]) func aLiveStreamOpenedAgainKeepsItsMoment(playing: Bool) async throws {
        let server = DistantServer(), stream = try await live(server), model = PlayerModel.quiet { _ in stream }
        func eventually(_ condition: () -> Bool) async {
            for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
            #expect(condition())
        }
        model.openVideo(.sample(1, duration: nil))
        await eventually { model.phase == .playing && model.seconds > 0 }
        try await Task.sleep(for: .seconds(4))
        model.seek(to: model.seconds - 8)
        await eventually { model.seekTarget == nil }
        if !playing { model.togglePlayback() }
        let item = try #require(model.player.currentItem), left = try #require(item.currentDate()), at = Date()
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
        await eventually { model.player.currentItem !== item && !model.loading && model.seekTarget == nil && model.player.currentItem?.status == .readyToPlay
            && (model.player.timeControlStatus == .playing) == playing }
        let moved = try #require(model.player.currentItem?.currentDate()).timeIntervalSince(left)
        #expect(moved > -1 && moved < (playing ? Date().timeIntervalSince(at) : 0) + 1, "moved by \(moved) s")
        #expect(model.wantsToPlay == playing)
        model.stop()
        withExtendedLifetime(server) {}
    }

    /// Paused, and over by the time it's opened again. The moment it was at can't be found in the recording.
    @Test func aStreamThatBecameARecordingStartsAtItsBeginning() async throws {
        let server = DistantServer(), stream = try await live(server), library = PlaybackLibrary.empty()
        var video = FeedVideo.sample(1, duration: nil), asked = 0, ended = 0
        video.live = true
        let model = PlayerModel.quiet(library: library) { _ in asked += 1; return asked == 1 ? stream : .minute() }
        model.onWatchFinished = { _, reachedEnd, _ in if reachedEnd { ended += 1 } }
        model.openVideo(video)
        await until({ model.phase == .playing && model.seconds > 1 })
        #expect(model.isLiveStream)
        let item = try #require(model.player.currentItem), reopened = ContinuousClock.now
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
        await until({ model.player.currentItem !== item && model.phase == .playing && model.seconds > 0.2 }, "the recording plays")
        #expect(!model.isLiveStream && model.isOn(from: 0, since: reopened), "at \(model.seconds)")
        model.stop()
        #expect(asked == 2 && ended == 0 && !library.isWatched(video.id))
        withExtendedLifetime(server) {}
    }
}
