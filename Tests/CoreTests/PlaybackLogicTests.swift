import Foundation
import Testing
import TubeCore

@Suite struct PlaybackLogicTests {
    @Test func playbackLogic() {
        #expect(VideoQuality.tier(for: 0) == nil && VideoQuality.tier(for: 800) == 1080 && VideoQuality.tier(for: 1080) == 1080 && VideoQuality.tier(for: 9000) == nil)
        #expect(VideoQuality.label(720) == "720p" && VideoQuality.label(2160) == "4K" && VideoQuality.label(4320) == "8K")

        let json = """
        [{"ext":"mp4","vcodec":"avc1.4d","width":1920,"height":800},
         {"ext":"mp4","vcodec":"av01.0","width":2560,"height":1440},
         {"ext":"mp4","vcodec":"avc1.4d","height":720},
         {"ext":"webm","vcodec":"vp9","width":3840,"height":2160},
         {"ext":"m4a","vcodec":"none"}]
        """
        let formats = try! JSONDecoder().decode([AdaptiveVideoFormat].self, from: Data(json.utf8))
        #expect(VideoQuality.available(in: formats, allowAV1: false) == [1080, 720], "AV1 and VP9 excluded; a wide 800 counts as 1080")
        #expect(VideoQuality.available(in: formats, allowAV1: true) == [1440, 1080, 720])
        #expect(VideoQuality.available(in: [], allowAV1: true).isEmpty)

        #expect(VideoQuality.ceiling(width: 3840, height: 2160, constrained: false) == (3840, 2160))
        #expect(VideoQuality.ceiling(width: 3840, height: 2160, constrained: true) == (1920, 1080))
        #expect(VideoQuality.ceiling(width: 1920, height: 1080, constrained: true) == (1920, 1080), "already at or below the cap")

        #expect(HelperFormat.selector(av1: false, lowPower: false, audioLanguage: nil)
            == "bestvideo[ext=mp4][vcodec^=avc1]+(bestaudio[ext=m4a][format_id!*=drc][language_preference>=10]/bestaudio[ext=m4a][format_id!*=drc])/best[ext=mp4][vcodec^=avc1][acodec!=none]")
        #expect(HelperFormat.selector(av1: true, lowPower: false, audioLanguage: "fr")
            == "bestvideo[ext=mp4][vcodec~='^(av01|avc1)']+(bestaudio[ext=m4a][format_id!*=drc][language^=fr]/bestaudio[ext=m4a][format_id!*=drc])/best[ext=mp4][vcodec^=avc1][acodec!=none]")
        // Even out volume: the language first, Stable Volume AAC within it, and normal audio where the language has none.
        #expect(HelperFormat.selector(av1: false, lowPower: false, audioLanguage: "fr", evenVolume: true)
            == "bestvideo[ext=mp4][vcodec^=avc1]+(bestaudio[ext=m4a][format_id*=drc][acodec=mp4a.40.2][language^=fr]/bestaudio[ext=m4a][format_id!*=drc][language^=fr]/bestaudio[ext=m4a][format_id*=drc][acodec=mp4a.40.2]/bestaudio[ext=m4a][format_id!*=drc])/best[ext=mp4][vcodec^=avc1][acodec!=none]")
        #expect(HelperFormat.selector(av1: false, lowPower: false, audioLanguage: nil, evenVolume: true).contains("(bestaudio[ext=m4a][format_id*=drc][acodec=mp4a.40.2][language_preference>=10]/"))
        func audio(_ id: String, _ tbr: Double, codec: String = "mp4a.40.2", preference: Double = -1) -> AdaptiveVideoFormat {
            let json = #"{"format_id":"\#(id)","tbr":\#(tbr),"acodec":"\#(codec)","vcodec":"none","ext":"m4a","url":"https://example.com/\#(id)","language_preference":\#(preference)}"#
            return try! JSONDecoder().decode(AdaptiveVideoFormat.self, from: Data(json.utf8))
        }
        // Real numbers: this video's 140-drc is the larger, which must not make it the normal choice.
        let versions = [audio("139", 48.8, codec: "mp4a.40.5"), audio("139-drc", 48.8, codec: "mp4a.40.5"), audio("140", 129.478), audio("140-drc", 129.482)]
        #expect(AdaptiveVideoFormat.bestAudio(in: versions, evenVolume: false)?.format_id == "140")
        #expect(AdaptiveVideoFormat.bestAudio(in: versions, evenVolume: true)?.format_id == "140-drc")
        #expect(AdaptiveVideoFormat.bestAudio(in: [audio("140", 129), audio("139-drc", 48, codec: "mp4a.40.5")], evenVolume: true)?.format_id == "140", "48 kbit/s HE-AAC isn't worth it")
        #expect(AdaptiveVideoFormat.bestAudio(in: [audio("140", 129)], evenVolume: true)?.format_id == "140", "no DRC here: normal audio")
        #expect(AdaptiveVideoFormat.bestAudio(in: [audio("140-drc", 129)], evenVolume: false) == nil, "off never picks DRC")
        #expect(AdaptiveVideoFormat.bestAudio(in: [audio("140-1", 129), audio("140-2", 129)], evenVolume: false)?.format_id == "140-2", "a tie has one answer")
        #expect(AdaptiveVideoFormat.bestAudio(in: [], evenVolume: true) == nil)
        #expect(AdaptiveVideoFormat.bestListeningAudio(in: versions)?.format_id == "140")
        #expect(AdaptiveVideoFormat.bestListeningAudio(in: versions, evenVolume: true)?.format_id == "140-drc")
        // A dubbed video marks both the plain and the DRC original: listening stays with the original either way.
        let dubbed = [audio("140-0", 130), audio("140-1", 129, preference: 10), audio("140-drc", 129, preference: 10)]
        #expect(AdaptiveVideoFormat.bestListeningAudio(in: dubbed)?.format_id == "140-1")
        #expect(AdaptiveVideoFormat.bestListeningAudio(in: dubbed, evenVolume: true)?.format_id == "140-drc")
        let lowPower = HelperFormat.selector(av1: false, lowPower: true, audioLanguage: "original")
        #expect(lowPower.hasPrefix("bestvideo[ext=mp4][vcodec^=avc1][fps<=30][dynamic_range=SDR]+") && lowPower.contains("/bestvideo[ext=mp4][vcodec^=avc1][fps<=30]+"))
        #expect(HelperFormat.selector(av1: true, forceAV1: true, lowPower: false, audioLanguage: nil).hasPrefix("bestvideo[ext=mp4][vcodec^=av01]+"))
        #expect(HelperFormat.selector(av1: false, lowPower: false, audioLanguage: "x] --exec").contains("[language_preference>=10]"), "a saved language can't reach the selector unchecked")
        // The helper's player clients: yt-dlp's own unless a read has a measured reason (HelperClients).
        #expect(HelperClients.full(signedOut: true, live: false) == "youtube:player_skip=configs;player_client=default,-tv_samsung",
                     "signed out, yt-dlp's own clients less the one whose files 403 (no android_vr)")
        #expect(HelperClients.full(signedOut: false, live: false) == HelperClients.full && HelperClients.full(signedOut: false, live: true) == HelperClients.full)
        #expect(HelperClients.full(signedOut: true, live: true).hasSuffix("player_client=android_vr"), "a signed-out live stream needs the muxed HLS")
        #expect(HelperClients.signedInLean.contains("player_client=web,tv_samsung") && HelperClients.signedInLean.contains("skip=hls"))
        #expect(!HelperClients.full.contains("player_client"), "signed in, the full read is yt-dlp's choice")
        #expect(HelperClients.missedFormat("ERROR: [youtube] rFZHOHl-L8A: Requested format is not available. Use --list-formats for a list of available formats"))
        #expect(!HelperClients.missedFormat("ERROR: [youtube] x: Private video"))

        #expect(VideoLink.isShortsShaped(width: 1080, height: 1920, duration: 60))
        #expect(VideoLink.isShortsShaped(width: 1080, height: 1080, duration: 180))
        #expect(!VideoLink.isShortsShaped(width: 1080, height: 1920, duration: 181))
        #expect(!VideoLink.isShortsShaped(width: 1920, height: 1080, duration: 60))

        func links(_ text: String, _ duration: Double?) -> [String] {
            LinkedText.attributed(text, duration: duration).runs.compactMap { $0.link?.absoluteString }
        }
        #expect(links("see https://example.com/a and ftp://example.com/b", nil) == ["https://example.com/a"])
        #expect(links("0:16: intro\n1:02:03 end", nil) == ["feathertube-seek:16", "feathertube-seek:3723"])
        #expect(links("0:30 and 2:00", 60) == ["feathertube-seek:30"], "past the end isn't a timestamp")
        #expect(links("1:2:3 or 12:345 or 9:75", nil).isEmpty)
    }
}
