import Foundation
import Testing
import TubeCore

/// A SABR-only answer (formats with no URL, a `serverAbrStreamingUrl` to stream from) is a clean miss labelled `sabr`, so the resolve moves to
/// the next client; a SABR URL next to plain ones (visionOS today) is not.
@Suite struct SABRTests {
    let recorded: RecordedAnswer
    /// Every format without a URL or cipher, as the web client answers now (probed 2026-11-15).
    let sabrOnly: RecordedAnswer
    init() throws {
        recorded = try RecordedAnswer()
        sabrOnly = try Self.stripped(recorded)
    }
    /// All but the first few without their URLs, and one to stream from beside them.
    private static func stripped(_ answer: RecordedAnswer, keeping first: Int = 0) throws -> RecordedAnswer {
        try withStream(answer.withFormats { for index in $0.indices.dropFirst(first) { $0[index]["url"] = nil } })
    }
    private static func withStream(_ answer: RecordedAnswer) -> RecordedAnswer {
        answer.with("streamingData") { $0["serverAbrStreamingUrl"] = "https://rr1---sn-test.googlevideo.com/videoplayback?source=youtube&sabr=1" }
    }

    @Test func plainAddressesBesideAStreamPlay() throws {
        let both = Self.withStream(recorded)
        #expect(try SABR.isSABROnly(playerResponse: both.data) == false && both.video() != nil)
        // yt-dlp skips each format missing a URL and plays the rest: some of them don't make the answer SABR-only.
        let partly = try Self.stripped(recorded, keeping: 3)
        #expect(try SABR.isSABROnly(playerResponse: partly.data) == false)
        if let video = try partly.video() { #expect(video.formats.count <= 3, "the URL-less formats are skipped") }
        else { #expect(try partly.miss() == .incomplete, "skipped, not a SABR miss: what's left decides") }
        let oneMissing = try recorded.withFormats { $0[$0.count - 1]["url"] = nil }
        #expect(try SABR.isSABROnly(playerResponse: oneMissing.data) == false && oneMissing.video() != nil, "the rest play")
    }

    @Test func anAnswerWithNoAddressesIsAMissOfItsOwn() throws {
        #expect(try SABR.isSABROnly(playerResponse: sabrOnly.data) == true)
        #expect(try sabrOnly.miss() == .sabr && InnerTubePlayer.Miss.sabr.label == "sabr", "a clean miss the chain moves on from")
        #expect(try sabrOnly.miss(solutions: PlayerChallenge.Solutions(n: ["x": "y"])) == .sabr, "there's nothing to sign")
        #expect(try sabrOnly.with("streamingData") { $0["serverAbrStreamingUrl"] = nil }.miss() == .sabr, "yt-dlp's rule is the missing URL")
        // No adaptive formats at all, only the SABR URL: SABR; with neither, the muxed-only miss as before.
        #expect(try sabrOnly.withFormats { $0 = [] }.miss() == .sabr)
        #expect(try recorded.withFormats { $0 = [] }.miss() == .incomplete)
        // A cipher is not SABR: the TV path's solver signs it.
        let ciphered = try Self.withStream(recorded.withFormats { formats in
            formats[0]["signatureCipher"] = try "s=AAA&sp=sig&url=" + #require(formats[0]["url"] as? String)
            formats[0]["url"] = nil
        })
        #expect(try SABR.isSABROnly(playerResponse: ciphered.data) == false && ciphered.miss() == .protected)
        #expect(SABR.isSABROnly(playerResponse: Data("{}".utf8)) == nil && SABR.isSABROnly(playerResponse: Data("<html>".utf8)) == nil)
    }

    /// A bot check on a SABR answer is still a bot check (the retry with a visitor ID), and a live one goes to the helper.
    @Test func whatTheVideoIsDecidesFirst() throws {
        #expect(try sabrOnly.with("playabilityStatus") { $0 = ["status": "LOGIN_REQUIRED", "reason": "Sign in to confirm you’re not a bot"] }.miss()
                == .botCheck(visitorData: nil))
        #expect(try sabrOnly.with("videoDetails") { $0["isLive"] = true }.miss() == .live)
    }

    /// The TV path asks this before the SABR rule (`PlayerSource`): a live, upcoming or DVR answer is a live miss, never SABR, so live clicks
    /// can't turn the account's path off.
    @Test(arguments: ["isLive", "isUpcoming", "isPostLiveDvr"]) func aLiveAnswerIsToldApart(flag: String) throws {
        let live = try sabrOnly.with("videoDetails") { $0[flag] = true }.data
        #expect(InnerTubePlayer.isLiveAnswer(live) && SABR.isSABROnly(playerResponse: live) == true)
    }

    @Test func onlyALiveAnswerIsLive() throws {
        #expect(try InnerTubePlayer.isLiveAnswer(sabrOnly.with("playabilityStatus") { $0 = ["status": "OK", "liveStreamability": [:] as [String: Any]] }.data))
        let paid = sabrOnly.with("videoDetails") { $0["isLive"] = true }
            .with("playabilityStatus") { $0 = ["status": "UNPLAYABLE", "reason": "This video requires payment to watch"] }
        #expect(try !InnerTubePlayer.isLiveAnswer(paid.data), "a paid live game is paid: `parse` says so first")
        #expect(try !InnerTubePlayer.isLiveAnswer(sabrOnly.data) && !InnerTubePlayer.isLiveAnswer(Data("<html>".utf8)))
    }
}
