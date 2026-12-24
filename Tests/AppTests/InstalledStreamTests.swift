import AVFoundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// What comes with a stream, and that it goes with it.
@MainActor @Suite struct InstalledStreamTests {
    /// 1440p, Premium's 1080p and 360p, with English and Spanish sound. It plays the minute of silence.
    func stream() throws -> FeatherTube.Stream {
        func address(_ id: String) -> String { "https://rr1---sn-test.googlevideo.com/videoplayback?itag=" + id }
        func picture(_ id: String, _ width: Int, _ height: Int, _ note: String) -> [String: Any] {
            ["format_id": id, "url": address(id), "width": width, "height": height, "fps": 30, "vcodec": "avc1.64", "acodec": "none", "ext": "mp4", "protocol": "https", "tbr": 1000, "format_note": note]
        }
        func sound(_ id: String, _ language: String) -> [String: Any] {
            ["format_id": id, "url": address(id), "vcodec": "none", "acodec": "mp4a.40.2", "ext": "m4a", "protocol": "https", "tbr": 128, "language": language]
        }
        let formats = [picture("271", 2560, 1440, "1440p"), picture("721", 1920, 1080, "1080p Premium"), picture("134", 640, 360, "360p"), sound("140-en", "en"), sound("140-es", "es")]
        let answer: [String: Any] = ["title": "A minute", "url": TestMedia.minute.absoluteString, "duration": 60, "width": 1920, "height": 1080, "vcodec": "avc1.64", "acodec": "mp4a.40.2"]
        var stream = try Resolver.decodeStream(Data([answer, [], formats].map { try JSONSerialization.data(withJSONObject: $0) }.joined(separator: Data("\n".utf8))))
        stream.requested_formats = ["721", "140-es"].map { id in
            MediaFormat(url: URL(string: address(id))!, vcodec: id == "721" ? "avc1.64" : "none", acodec: id == "721" ? "none" : "mp4a.40.2", format_id: id)
        }
        return stream
    }
    func prepared(_ path: String = "native_indexed_hls") -> PreparedMedia {
        PreparedMedia(item: AVPlayerItem(url: TestMedia.minute), resources: nil, path: path, variantCount: 2)
    }

    @Test func whatTheMenusOffer() throws {
        let installed = InstalledStream(try stream(), prepared(), av1: false)
        #expect(installed.qualityTiers == [1440, 1080, 360] && installed.openingTier == 1080 && installed.variantCount == 2)
        #expect(installed.premiumTiers == [1080] && installed.playingPremium && installed.premiumSummary?.contains("1080p Premium video") == true)
        #expect(Set(installed.audioChoices.map(\.id)) == ["140-en", "140-es"] && installed.requestedAudioID == "140-es")
        #expect(installed.ceiling == CGSize(width: 1920, height: 1080) && installed.codec == "avc1.64")
    }

    @Test func soundAloneHasNoCodecToBlame() throws {
        #expect(InstalledStream(try stream(), prepared(NativeMedia.audioOnlyPath), av1: false).codec == "")
    }

    /// A file opened over a video used to keep that one's sizes, languages and suggestions in the menus.
    @Test func aFileHasNothingOfTheVideoBeforeIt() async throws {
        var answer = try stream()
        answer.requested_formats = nil   // nothing indexed: it plays the file
        let model = PlayerModel.quiet { [answer] _ in answer }
        model.openVideo(.sample(1))
        await until({ model.player.currentItem != nil && !model.loading })
        #expect(model.qualityTiers == [1440, 1080, 360] && model.audioChoices.count == 2 && model.playingTier == 1080)
        model.openFile(TestMedia.minute)
        #expect(model.installed == nil && model.qualityTiers.isEmpty && model.audioChoices.isEmpty && model.playingTier == nil && model.info == nil)
        model.stop()
    }

    /// What a frame step moves by. A video that doesn't say its rate used to be stepped by the rate of the one before.
    @Test func aFrameIsAFrameOfThisVideo() throws {
        var answer = try stream()
        for (said, rate) in [(25, 25), (nil, 30), (0, 30)] as [(Double?, Double)] {
            answer.fps = said
            #expect(InstalledStream(answer, prepared(), av1: false).frameRate == rate)
        }
    }

    /// The Floating Player keeps a video up while another opens: what's playing hasn't changed.
    @Test func aVideoKeepsItsStreamWhileTheNextOpens() async {
        let next = Answer<FeatherTube.Stream>(), first = FeedVideo.sample(1)
        let model = PlayerModel.quiet { url in url == first.url ? .minute("First") : try await next() }
        model.openVideo(first)
        await until({ model.player.currentItem != nil && !model.loading })
        model.floatingPlayerChanged(open: true)
        model.openVideo(.sample(2))
        await until({ next.isWaiting })
        #expect(model.installed?.stream.title == "First")
        next.give(.minute("Second"))
        await until({ model.installed?.stream.title == "Second" })
        model.stop()
        #expect(model.installed == nil)
    }
}
