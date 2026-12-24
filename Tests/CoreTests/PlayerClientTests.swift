import Foundation
import Testing
@testable import TubeCore

@Suite struct PlayerClientTests {
    let jar = Data("""
    # Netscape HTTP Cookie File
    #HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t0\tSID\tmade-up-sid
    .youtube.com\tTRUE\t/\tTRUE\t0\tSAPISID\tmade-up
    .youtube.com\tTRUE\t/\tTRUE\t0\t__Secure-3PAPISID\tmade-up
    www.youtube.com\tFALSE\t/\tTRUE\t0\tONLY_WWW\tone-host

    """.utf8)
    let video = "aaaaaaaaaaa"

    func context(_ request: URLRequest?) -> (client: [String: Any], timestamp: Int?) {
        let body = request?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        return ((body["context"] as? [String: Any])?["client"] as? [String: Any] ?? [:],
                ((body["playbackContext"] as? [String: Any])?["contentPlaybackContext"] as? [String: Any])?["signatureTimestamp"] as? Int)
    }

    @Test func eachClientAsksAsItself() {
        let samsung = PlayerClient.tvSamsung.request(videoID: video, signatureTimestamp: 20802, cookies: nil)
        #expect(samsung?.url?.absoluteString == "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
        #expect(context(samsung).client["deviceModel"] as? String == "UKS9800" && context(samsung).timestamp == 20802)
        let downgraded = PlayerClient.tvDowngraded.request(videoID: video, signatureTimestamp: 20802001, cookies: nil)
        #expect(context(downgraded).client["clientName"] as? String == "TVHTML5" && context(downgraded).client["deviceModel"] == nil)
        #expect(context(downgraded).timestamp == 20802001 && PlayerClient.tvDowngraded.file == .tcl && PlayerClient.tvSimply.file == .tcl)
        #expect(PlayerClient.webMusic.request(videoID: video, signatureTimestamp: 20802, cookies: nil)?.url?.host == "music.youtube.com")
        #expect(PlayerClient.tvSamsung.request(videoID: "../nope", signatureTimestamp: 1, cookies: nil) == nil)
    }

    @Test func theAccountSignsForTheSiteItsSentTo() {
        let cookies = YouTubeCookie.parse(jar), now = Date(timeIntervalSince1970: 1_800_000_000)
        let www = PlayerClient.tvSamsung.request(videoID: video, signatureTimestamp: 1, cookies: cookies, visitorData: "anonymous-visitor", now: now)
        #expect(www?.value(forHTTPHeaderField: "Cookie") == "SID=made-up-sid; SAPISID=made-up; __Secure-3PAPISID=made-up; ONLY_WWW=one-host")
        // SHA-1 of "1800000000 made-up https://www.youtube.com", worked out apart.
        #expect(www?.value(forHTTPHeaderField: "Authorization") == "SAPISIDHASH 1800000000_e5f8d8d7a10af049398df7aff3596b6944a3dcca SAPISID3PHASH 1800000000_e5f8d8d7a10af049398df7aff3596b6944a3dcca")
        #expect(www?.value(forHTTPHeaderField: "X-Goog-Visitor-Id") == nil, "the anonymous ID never goes with the account")
        let music = PlayerClient.webMusic.request(videoID: video, signatureTimestamp: 1, cookies: cookies, now: now)
        #expect(music?.value(forHTTPHeaderField: "Cookie")?.contains("ONLY_WWW") == false)
        #expect(music?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("SAPISIDHASH 1800000000_1038adc32f937c49e46ae94d3a3d063574832eea") == true)
        #expect(music?.value(forHTTPHeaderField: "Origin") == "https://music.youtube.com")
        #expect(PlayerClient.tvSamsung.request(videoID: video, signatureTimestamp: 1, cookies: []) == nil, "nothing to sign with")
    }

    @Test func withoutTheAccountNothingOfItIsSent() {
        let request = PlayerClient.tvDowngraded.request(videoID: video, signatureTimestamp: 1, cookies: nil, visitorData: "anonymous-visitor")
        #expect(request?.value(forHTTPHeaderField: "Cookie") == nil && request?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request?.value(forHTTPHeaderField: "X-Goog-Visitor-Id") == "anonymous-visitor")
    }
}

@Suite struct SourceHealthTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func after(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    @Test func threeErrorsInARowRestIt() {
        var health = SourceHealth()
        for _ in 0..<2 { health.failed(SourceFailure(.broken("error")), now: start) }
        #expect(health.offReason(now: start) == nil)
        health.failed(SourceFailure(.video("status_unplayable")), now: start)   // an answer, about one video
        for _ in 0..<2 { health.failed(SourceFailure(.broken("error")), now: start) }
        #expect(health.offReason(now: start) == nil)
        health.failed(SourceFailure(.broken("error")), now: start)
        #expect(health.offReason(now: after(9)) == "error" && health.offReason(now: after(11)) == nil)
        health.failed(SourceFailure(.broken("error")), now: after(11))
        #expect(health.offReason(now: after(11)) == nil, "counted afresh")
    }

    @Test func aRequestThatFailedSaysWhoseTroubleItIs() {
        #expect(SourceFailure(request: URLError(.notConnectedToInternet)).reason == .offline)
        #expect(SourceFailure(request: URLError(.timedOut)).reason == .timedOut)
        #expect(SourceFailure(request: URLError(.badServerResponse)).reason == .broken("error"))
        #expect(SourceFailure(request: URLError(.cannotParseResponse), "script").reason == .broken("script"))
        var silent = SourceHealth()
        for _ in 0..<3 { silent.failed(SourceFailure(.timedOut), now: start) }
        #expect(silent.offReason(now: start) == "timed_out")
    }

    /// A bad network's errors aren't the source's: they don't outlive it.
    @Test func errorsAreForgottenWithTheNetworkTheyWereOn() {
        var health = SourceHealth()
        for _ in 0..<3 { health.failed(SourceFailure(.broken("error")), now: start) }
        #expect(health.offReason(now: after(2), networkSince: after(-5)) == "error" && health.offReason(now: after(2), networkSince: after(1)) == nil)
        health.failed(SourceFailure(.broken("error")), now: after(2), networkSince: after(1))
        #expect(health.offReason(now: after(2), networkSince: after(1)) == nil, "counted afresh")
        // Nor are files refused: their addresses are signed for a network. That it's encrypted now is so on any.
        var refused = SourceHealth(), encrypted = SourceHealth()
        refused.failed(SourceFailure(.forbidden), now: start)
        for _ in 0..<2 { encrypted.failed(SourceFailure(.drm), now: start) }
        #expect(refused.offReason(now: after(2)) == "forbidden" && refused.offReason(now: after(2), networkSince: after(1)) == nil)
        #expect(encrypted.offReason(now: after(2), networkSince: after(1)) == "drm")
        refused.failed(SourceFailure(.forbidden), now: after(3), networkSince: after(1))
        #expect(refused.offReason(now: after(32), networkSince: after(1)) == "forbidden", "refused on this one too")
    }

    @Test func whatTurnsItOffAndForHowLong() {
        var sabr = SourceHealth()
        sabr.failed(SourceFailure(.sabr), now: start); sabr.answered(); sabr.failed(SourceFailure(.sabr), now: start)
        #expect(sabr.offReason(now: start) == nil, "one video's")
        sabr.failed(SourceFailure(.drm), now: start)
        #expect(sabr.offReason(now: after(29)) == "drm" && sabr.offReason(now: after(31)) == nil)
        var out = SourceHealth()
        out.failed(SourceFailure(.signedOut), now: start)
        #expect(out.offReason(now: after(9)) == "logged_out" && out.offReason(now: after(11)) == nil)
        var refused = SourceHealth()
        refused.failed(SourceFailure(.forbidden), now: start); refused.failed(SourceFailure(.forbidden), now: after(20))
        #expect(refused.offReason(now: after(29)) == "forbidden" && refused.offReason(now: after(31)) == nil, "not made longer by a file from before")
        var idle = SourceHealth()
        for _ in 0..<5 { idle.failed(SourceFailure(.offline), now: start); idle.failed(SourceFailure(.notReady), now: start) }
        #expect(idle.offReason(now: start) == nil)
    }
}
