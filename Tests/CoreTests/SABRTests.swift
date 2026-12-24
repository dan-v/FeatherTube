import Foundation
import Testing
import TubeCore

@Suite struct SABRTests {
    /// A SABR-only answer (formats with no URL, a `serverAbrStreamingUrl` to stream from) is a clean miss labelled `sabr`, so the
    /// resolve moves to the next client; a SABR URL next to plain ones (visionOS today) is not.
    @Test func answersWithoutAddresses() {
        let id = "8jPQjjsBbIc"
        let sabrURL = "https://rr1---sn-test.googlevideo.com/videoplayback?source=youtube&sabr=1"
        func root() -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(innerTubePlayerFixture.utf8)) as! [String: Any] }
        func data(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
        func editingStreaming(_ change: (inout [String: Any]) -> Void) -> [String: Any] {
            var object = root(), streaming = object["streamingData"] as! [String: Any]
            change(&streaming)
            object["streamingData"] = streaming
            return object
        }
        func miss(_ object: [String: Any], solutions: PlayerChallenge.Solutions? = nil) -> InnerTubePlayer.Miss? {
            if case .miss(let miss) = InnerTubePlayer.parse(data(object), videoID: id, solutions: solutions) { return miss }
            return nil
        }
        func stripped(_ streaming: inout [String: Any], keepFirst: Int = 0) {
            var formats = streaming["adaptiveFormats"] as! [[String: Any]]
            for index in formats.indices.dropFirst(keepFirst) { formats[index]["url"] = nil }
            streaming["adaptiveFormats"] = formats
            streaming["serverAbrStreamingUrl"] = sabrURL
        }

        // A SABR URL next to plain URLs (the visionOS answer lists both): plays from the plain ones.
        let both = editingStreaming { $0["serverAbrStreamingUrl"] = sabrURL }
        #expect(SABR.isSABROnly(playerResponse: data(both)) == false)
        if case .video = InnerTubePlayer.parse(data(both), videoID: id) {} else { Issue.record("A SABR URL alone isn't SABR-only"); return }

        // The synthetic SABR-only answer: every format without a URL or cipher, as the web client answers now (probed 2026-11-15).
        let sabrOnly = editingStreaming { stripped(&$0) }
        #expect(SABR.isSABROnly(playerResponse: data(sabrOnly)) == true)
        #expect(miss(sabrOnly) == .sabr && InnerTubePlayer.Miss.sabr.label == "sabr", "A clean miss the chain moves on from")
        #expect(miss(sabrOnly, solutions: PlayerChallenge.Solutions(n: ["x": "y"])) == .sabr, "Solutions don't help: there's nothing to sign")
        // yt-dlp skips each format missing a URL and plays the rest: one or two of them don't make the answer SABR-only.
        let partly = editingStreaming { stripped(&$0, keepFirst: 3) }
        #expect(SABR.isSABROnly(playerResponse: data(partly)) == false, "Some formats with URLs: not SABR-only")
        if case .video(let video) = InnerTubePlayer.parse(data(partly), videoID: id) {
            #expect(video.formats.count <= 3, "The URL-less formats are skipped")
        } else { #expect(miss(partly) == .incomplete, "Skipped, not a SABR miss: what's left decides") }
        var oneMissing = root(), formats = (oneMissing["streamingData"] as! [String: Any])["adaptiveFormats"] as! [[String: Any]]
        formats[formats.count - 1]["url"] = nil
        oneMissing["streamingData"] = (oneMissing["streamingData"] as! [String: Any]).merging(["adaptiveFormats": formats]) { _, new in new }
        #expect(SABR.isSABROnly(playerResponse: data(oneMissing)) == false)
        if case .video = InnerTubePlayer.parse(data(oneMissing), videoID: id) {} else { Issue.record("One URL-less format: the rest play"); return }
        // Without the SABR URL, formats with no URL are still SABR-shaped (yt-dlp's rule is the missing URL).
        #expect(miss(editingStreaming { stripped(&$0); $0["serverAbrStreamingUrl"] = nil }) == .sabr)
        // No adaptive formats at all, only the SABR URL: SABR; with neither, the muxed-only miss as before.
        #expect(miss(editingStreaming { $0["adaptiveFormats"] = []; $0["serverAbrStreamingUrl"] = sabrURL }) == .sabr)
        #expect(miss(editingStreaming { $0["adaptiveFormats"] = [] }) == .incomplete)
        // A cipher is not SABR: the TV path's solver signs it.
        let ciphered = editingStreaming { streaming in
            var formats = streaming["adaptiveFormats"] as! [[String: Any]]
            formats[0]["signatureCipher"] = "s=AAA&sp=sig&url=" + (formats[0]["url"] as! String); formats[0]["url"] = nil
            streaming["adaptiveFormats"] = formats
            streaming["serverAbrStreamingUrl"] = sabrURL
        }
        #expect(SABR.isSABROnly(playerResponse: data(ciphered)) == false && miss(ciphered) == .protected)
        // A status other than OK decides first: a bot check on a SABR answer is still a bot check (the retry with a visitor ID).
        var bot = sabrOnly
        bot["playabilityStatus"] = ["status": "LOGIN_REQUIRED", "reason": "Sign in to confirm you’re not a bot"]
        #expect(miss(bot) == .botCheck(visitorData: nil))
        var live = sabrOnly
        live["videoDetails"] = (live["videoDetails"] as! [String: Any]).merging(["isLive": true]) { _, new in new }
        #expect(miss(live) == .live, "Live goes to the helper, as before")
        // The TV path asks this before the SABR rule (`PlayerSource`): a live, upcoming or DVR answer is a live miss, never SABR,
        // so live clicks can't turn the account's path off. Paid isn't live here: `parse` says paid first.
        #expect(InnerTubePlayer.isLiveAnswer(data(live)) && SABR.isSABROnly(playerResponse: data(live)) == true)
        for flag in ["isUpcoming", "isPostLiveDvr"] {
            var other = sabrOnly
            other["videoDetails"] = (other["videoDetails"] as! [String: Any]).merging([flag: true]) { _, new in new }
            #expect(InnerTubePlayer.isLiveAnswer(data(other)), Comment(rawValue: flag))
        }
        var streamable = sabrOnly
        streamable["playabilityStatus"] = ["status": "OK", "liveStreamability": [:] as [String: Any]]
        #expect(InnerTubePlayer.isLiveAnswer(data(streamable)))
        var paidLive = live
        paidLive["playabilityStatus"] = ["status": "UNPLAYABLE", "reason": "This video requires payment to watch"]
        #expect(!InnerTubePlayer.isLiveAnswer(data(paidLive)), "A paid live game is paid")
        #expect(!InnerTubePlayer.isLiveAnswer(data(sabrOnly)) && !InnerTubePlayer.isLiveAnswer(Data("<html>".utf8)))
        #expect(SABR.isSABROnly(playerResponse: Data("{}".utf8)) == nil && SABR.isSABROnly(playerResponse: Data("<html>".utf8)) == nil)
    }
}
