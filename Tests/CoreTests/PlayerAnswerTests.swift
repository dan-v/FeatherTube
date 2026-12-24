import Foundation
import Testing
import TubeCore

/// What YouTube's player answer says about a video, before anything plays.
@Suite struct PlayerAnswerTests {
    func answer(_ details: [String: Any], status: String = "OK") -> Data {
        let all = details.merging(["videoId": "aaaaaaaaaaa", "title": "Title", "lengthSeconds": "60"]) { mine, _ in mine }
        return try! JSONSerialization.data(withJSONObject: ["playabilityStatus": ["status": status], "videoDetails": all, "streamingData": [:] as [String: Any]])
    }
    func miss(_ data: Data) -> InnerTubePlayer.Miss? {
        if case .miss(let miss) = InnerTubePlayer.parse(data, videoID: "aaaaaaaaaaa") { miss } else { nil }
    }

    @Test func aStreamThatJustEndedSaysSoAndAsksNobodyElse() {
        let ended = miss(answer(["isPostLiveDvr": true]))
        #expect(ended == .justEnded)
        let message = ended?.finalMessage ?? ""
        #expect(FailureMessage.Kind(message: message) == .justEnded)
        #expect(!FailureMessage.Kind.justEnded.retryable && FailureMessage.Kind.justEnded.videoSpecific)
    }

    @Test func aStreamStillOnOrNotStartedIsLive() {
        #expect(miss(answer(["isLive": true])) == .live && miss(answer(["isUpcoming": true])) == .live)
        #expect(InnerTubePlayer.Miss.live.finalMessage == nil)
    }

    func refused(_ playability: String, _ rest: String = "", whoeverAsks: Bool = false) -> FailureMessage.Kind? {
        InnerTubePlayer.refusal(Data(#"{"playabilityStatus": \#(playability)\#(rest)}"#.utf8), whoeverAsks: whoeverAsks).map(FailureMessage.Kind.init(message:))
    }

    /// YouTube's words, shown at once instead of asking the next client. Recorded signed out on 2026-12-23, except the two marked.
    @Test func aReasonNoClientChangesIsFinal() {
        #expect(refused(#"{"status": "LOGIN_REQUIRED", "reason": "Please sign in", "messages": ["This is a private video. Please sign in to verify that you may see it."]}"#) == .privateVideo)
        #expect(refused(#"{"status": "LOGIN_REQUIRED", "reason": "Sign in to confirm your age", "desktopLegacyAgeGateReason": 1}"#) == .ageRestricted)
        #expect(refused(#"{"status": "UNPLAYABLE", "reason": "The uploader has not made this video available in your country"}"#) == .regionBlocked)
        #expect(refused(#"{"status": "ERROR", "reason": "This video is unavailable"}"#) == .removed)
        #expect(refused(#"{"status": "ERROR", "reason": "This video has been removed for violating YouTube's policy on hate speech. Learn more about combating hate speech in your country."}"#) == .removed)
        // By hand: members only, and a premiere.
        #expect(refused(#"{"status": "UNPLAYABLE", "reason": "Join this channel to get access to members-only content like this video, and other exclusive perks."}"#) == .membersOnly)
        #expect(refused(#"{"status": "LIVE_STREAM_OFFLINE", "reason": "Premieres in 3 hours", "liveStreamability": {}}"#) == .upcoming)
        #expect(refused(#"{"status": "LIVE_STREAM_OFFLINE", "reason": "Starting soon"}"#, #", "videoDetails": {"isUpcoming": true}"#) == .upcoming)
        #expect(refused(#"{"status": "ERROR", "reason": "Video unavailable", "errorScreen": {"playerErrorMessageRenderer": {"subreason": {"simpleText": "This video has been removed by the uploader"}}}}"#) == .removed)
    }

    /// What the next client, or the next try, may answer differently.
    @Test func aPassingOrOneClientsRefusalIsNot() {
        #expect(refused(#"{"status": "UNPLAYABLE", "reason": "The page needs to be reloaded."}"#) == nil, "a timestamp of the wrong kind")
        #expect(refused(#"{"status": "UNPLAYABLE", "reason": "This video is not available"}"#) == nil, "visionOS, of one made for kids")
        #expect(refused(#"{"status": "UNPLAYABLE", "reason": "Video unavailable"}"#) == nil, "YouTube Music, of one that isn't music")
        #expect(refused(#"{"status": "ERROR", "reason": "Video unavailable"}"#) == nil)
        #expect(refused(#"{"status": "LOGIN_REQUIRED", "reason": "Sign in to confirm you’re not a bot"}"#) == nil)
        #expect(refused(#"{"status": "UNPLAYABLE", "reason": "This content isn’t available, try again later."}"#) == nil)
        #expect(FailureMessage.summary("This content isn’t available, try again later.") == FailureMessage.rateLimited)
        #expect(refused(#"{"status": "ERROR"}"#) == nil && refused(#"{"status": "OK", "reason": "This is a private video"}"#) == nil)
    }

    /// Asked without the account there is: it may be on the guest list, a member, or of age.
    @Test func anAnswerWithoutTheAccountDoesntSpeakForIt() {
        #expect(refused(#"{"status": "LOGIN_REQUIRED", "reason": "This is a private video"}"#, whoeverAsks: true) == nil)
        #expect(refused(#"{"status": "LOGIN_REQUIRED", "reason": "Sign in to confirm your age"}"#, whoeverAsks: true) == nil)
        #expect(refused(#"{"status": "ERROR", "reason": "This video is unavailable"}"#, whoeverAsks: true) == .removed)
        #expect(refused(#"{"status": "UNPLAYABLE", "reason": "The uploader has not made this video available in your country"}"#, whoeverAsks: true) == .regionBlocked)
    }

    @Test func anAnswerPlaysWithoutATitle() throws {
        let tv = try JSONSerialization.data(withJSONObject: ["videoDetails": ["videoId": "aaaaaaaaaaa", "lengthSeconds": "60"]])
        let untitled = try #require(PlayerChallenge.untitled(tv, videoID: "aaaaaaaaaaa"))
        #expect(((try JSONSerialization.jsonObject(with: untitled) as? [String: Any])?["videoDetails"] as? [String: Any])?["title"] as? String == "")
        #expect(PlayerChallenge.untitled(tv, videoID: "bbbbbbbbbbb") == nil)
    }

    @Test func offlineIsNotABrokenPath() {
        #expect(FailureMessage.saysOffline(URLError(.notConnectedToInternet)) && FailureMessage.saysOffline(URLError(.cannotFindHost)))
        #expect(!FailureMessage.saysOffline(URLError(.timedOut)) && !FailureMessage.saysOffline(URLError(.badServerResponse)))
    }

    @Test func anAnswerForAnotherVideoIsNotUsed() {
        #expect(miss(answer(["videoId": "bbbbbbbbbbb"])) == .wrongVideo)
    }
}
