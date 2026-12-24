import Foundation
import MediaFixtures
import Synchronization
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// YouTube, as `MediaEngine` asks it: an answer a client, and the end of a media file.
private final class FakeMedia: Sendable {
    enum Reply { case json([String: Any]), status(Int), offline, silence }
    private let replies = Mutex<[String: Data]>([:]), statuses = Mutex<[String: Int]>([:]), log = Mutex<[URLRequest]>([])
    private let gone = Mutex<Set<String>>([]), silent = Mutex<Set<String>>([])
    let ends = Mutex<Int>(206)
    /// The end reads that answer 403 before the rest say `ends`.
    let refusals = Mutex<Int>(0)
    /// The requests to YouTube that find their connection closed.
    let drops = Mutex<Int>(0)
    /// The oldest player file it still takes, by its timestamp.
    let oldest = Mutex<Int>(0)

    func give(_ client: String, _ reply: Reply) {
        switch reply {
        case .json(let object): let data = try! JSONSerialization.data(withJSONObject: object); replies.withLock { $0[client] = data }
        case .status(let status): statuses.withLock { $0[client] = status }
        case .offline: gone.withLock { _ = $0.insert(client) }
        case .silence: silent.withLock { _ = $0.insert(client) }
        }
    }

    /// Who was asked, in order, by the name each client goes by here.
    var asked: [String] { log.withLock { $0.map(Self.client) } }
    func requests(of client: String) -> [URLRequest] { log.withLock { $0.filter { Self.client($0) == client } } }

    static func client(_ request: URLRequest) -> String {
        guard let body = request.httpBody, let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let client = (root["context"] as? [String: Any])?["client"] as? [String: Any], let name = client["clientName"] as? String else { return "media" }
        return name == "TVHTML5" ? (client["deviceMake"] == nil ? "tv_downgraded" : "tv_samsung") : name
    }

    private static func timestamp(_ request: URLRequest) -> Int? {
        let body = request.httpBody.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        let playback = (body?["playbackContext"] as? [String: Any])?["contentPlaybackContext"] as? [String: Any]
        return playback?["signatureTimestamp"] as? Int
    }

    var transport: MediaEngine.Transport {
        { [self] request in
            let client = Self.client(request)
            log.withLock { $0.append(request) }
            if client == "media" { return (Data(), refusals.withLock { left in defer { left = max(0, left - 1) }; return left > 0 } ? 403 : ends.withLock { $0 }) }
            if drops.withLock({ left in defer { left = max(0, left - 1) }; return left > 0 }) { throw URLError(.networkConnectionLost) }
            if gone.withLock({ $0.contains(client) }) { throw URLError(.notConnectedToInternet) }
            if silent.withLock({ $0.contains(client) }) { throw URLError(.timedOut) }
            if let status = statuses.withLock({ $0[client] }) { return (Data(), status) }
            if let sent = Self.timestamp(request), sent < oldest.withLock({ $0 }) {
                return (Data(#"{"playabilityStatus": {"status": "UNPLAYABLE", "reason": "The page needs to be reloaded."}}"#.utf8), 200)
            }
            guard let data = replies.withLock({ $0[client] }) else { return (Data(), 500) }
            return (data, 200)
        }
    }
}

@MainActor @Suite(.serialized) struct MediaEngineTests {
    nonisolated static let video = "aaaaaaaaaaa"
    nonisolated static let folder = URL(fileURLWithPath: "/nonexistent")
    private let media = FakeMedia()
    private let log = Told()
    final class Told: Sendable { let failures = Mutex<[String?]>([]); let solvedWith = Mutex<[PlayerChallenge.PlayerFile]>([]) }

    nonisolated static func script(_ file: PlayerChallenge.PlayerFile) -> PlayerScripts.Current {
        .init(version: "e03ac44d", signatureTimestamp: file == .main ? 20802 : 20802001, folder: folder, file: file)
    }

    private func engine(ready: Set<PlayerChallenge.PlayerFile> = [.main, .tcl], renewed: PlayerScripts.Current? = nil, networkSince: Date = .distantPast) -> MediaEngine {
        let log = log, suite = "FeatherTube-engine-tests"
        UserDefaults().removePersistentDomain(forName: suite)
        let challenges = Challenges(
            available: { true }, ready: { ready.contains($0) ? Self.script($0) : nil }, prepared: { Self.script($0) }, renewed: { _ in renewed }, load: { _ in },
            solve: { script, n, sig in
                log.solvedWith.withLock { $0.append(script.file) }
                return .init(solutions: .init(n: Dictionary(uniqueKeysWithValues: n.map { ($0, "solved") }), sig: [:]), seconds: 0)
            }, stuck: { false })
        return MediaEngine(transport: media.transport, challenges: challenges, defaults: UserDefaults(suiteName: suite)!, networkSince: { networkSince }, accountHealth: { failure in log.failures.withLock { $0.append(failure) } })
    }

    private func ask(signedIn: Bool, waiting: Bool = false) -> MediaAsk {
        MediaAsk(videoID: Self.video, cookies: signedIn ? YouTubeCookie.parse(Data(".youtube.com\tTRUE\t/\tTRUE\t0\tSAPISID\tmade-up\n".utf8)) : nil,
                 choice: .init(height: 1080, av1: false, forceAV1: false, lowPower: false, audioLanguage: nil, evenVolume: false),
                 urgency: Urgency(waiting), cookielessWillDo: waiting, session: PremiumSession.generation)
    }

    /// The helper, last: it always has the video here.
    private struct Helper: MediaSource {
        let name = "helper", asksAccount = false
        func wanted(_ ask: MediaAsk, after failures: [SourceFailure]) -> Bool { true }
        func answer(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer {
            MediaAnswer(reply: Data(), stream: try Resolver.decodeStream(Data(#"{"title":"Helper's"}"#.utf8)))
        }
    }

    private func resolve(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer {
        try await engine.resolve(ask, from: MediaEngine.order(signedIn: ask.signedIn) + [Helper()])
    }

    /// A playable answer, of the shape recorded signed out on 2026-12-23.
    private func playable(_ c: String, n: Bool = true, title: String? = nil, loggedIn: Bool? = nil, drm: Bool = false, premium: Bool = false) -> [String: Any] {
        func format(_ itag: Int, _ mime: String, _ more: [String: Any]) -> [String: Any] {
            var format: [String: Any] = ["itag": itag, "mimeType": mime, "bitrate": 1000, "contentLength": "9000000",
                                         "url": "https://rr1---sn-test.googlevideo.com/videoplayback?c=\(c)&itag=\(itag)&clen=9000000" + (n ? "&n=challenge" : "")]
            if drm { format["drmFamilies"] = ["FAIRPLAY"] }
            return format.merging(more) { _, new in new }
        }
        var details: [String: Any] = ["videoId": Self.video, "lengthSeconds": "600"]
        details["title"] = title
        var answer: [String: Any] = ["playabilityStatus": ["status": "OK"], "videoDetails": details, "streamingData": ["adaptiveFormats": [
            format(137, #"video/mp4; codecs="avc1.640028""#, ["width": 1920, "height": 1080, "fps": 30, "quality": "hd1080", "qualityLabel": "1080p"]),
            format(140, #"audio/mp4; codecs="mp4a.40.2""#, ["quality": "tiny", "audioQuality": "AUDIO_QUALITY_MEDIUM", "audioChannels": 2])]
            + (premium ? [format(141, #"audio/mp4; codecs="mp4a.40.2""#, ["quality": "tiny", "audioQuality": "AUDIO_QUALITY_HIGH", "audioChannels": 2])] : [])]]
        if let loggedIn { answer["responseContext"] = ["serviceTrackingParams": [["service": "GFEEDBACK", "params": [["key": "logged_in", "value": loggedIn ? "1" : "0"]]]]] }
        return answer
    }
    private func refusal(_ status: String, _ reason: String) -> [String: Any] { ["playabilityStatus": ["status": status, "reason": reason]] }
    private let sabr: [String: Any] = ["playabilityStatus": ["status": "OK"], "videoDetails": ["videoId": MediaEngineTests.video, "lengthSeconds": "600"],
                                       "streamingData": ["serverAbrStreamingUrl": "https://rr1---sn-test.googlevideo.com/videoplayback?sabr=1", "adaptiveFormats": [["itag": 137]]]]

    @Test func signedInTheFirstSourceIsAskedFirstAndNobodyElse() async throws {
        media.give("tv_samsung", .json(playable("TVHTML5", loggedIn: true)))
        media.give("VISIONOS", .json(playable("VISIONOS", n: false, title: "A title")))
        let ask = ask(signedIn: true)
        let answer = try await resolve(ask, engine())
        #expect(answer.stream.title == "A title" && answer.stream.source == "native_premium" && answer.stream.answeredInProcess && !answer.stream.withoutAccount)
        #expect(answer.stream.requested_formats?.allSatisfy { $0.url.query()?.contains("n=solved") == true } == true)
        #expect(Set(media.asked) == ["tv_samsung", "VISIONOS"] && media.requests(of: "VISIONOS").first?.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(ask.log[\.timings]["native_premium"] == 1 && log.failures.withLock { $0 } == [nil])
    }

    @Test func aBackupOfTheAccountsAnswersWhenTheFirstCannot() async throws {
        media.give("tv_samsung", .json(sabr))
        media.give("tv_downgraded", .json(playable("TVHTML5", loggedIn: true)))
        media.give("VISIONOS", .json(playable("VISIONOS", n: false, title: "A title")))
        let ask = ask(signedIn: true)
        let answer = try await resolve(ask, engine())
        #expect(answer.stream.source == "tv_downgraded" && answer.stream.title == "A title" && !answer.stream.withoutAccount)
        #expect(log.solvedWith.withLock { $0 } == [.tcl], "with the file its timestamp names")
        #expect(ask.log[\.timings]["native_premium_miss_sabr"] == 1 && ask.log[\.timings]["tv_downgraded"] == 1)
        #expect(media.requests(of: "VISIONOS").count == 1, "one title for both")
    }

    /// Whoever answers, what's said is whether Premium's formats came.
    @Test func settingsHearsWhyPremiumsFormatsDidnt() async throws {
        media.give("tv_samsung", .json(playable("TVHTML5", loggedIn: true, drm: true)))
        media.give("tv_downgraded", .json(playable("TVHTML5", loggedIn: true)))
        media.give("VISIONOS", .json(playable("VISIONOS", n: false, title: "A title")))
        let engine = engine()
        for _ in 0..<3 { #expect(try await resolve(ask(signedIn: true), engine).stream.source == "tv_downgraded") }
        #expect(media.requests(of: "tv_samsung").count == 2 && log.failures.withLock { $0 } == ["drm", "drm", "drm"], "the last with the first source left alone")
        media.give("tv_downgraded", .json(playable("TVHTML5", loggedIn: true, premium: true)))
        #expect(try await resolve(ask(signedIn: true), engine).stream.source == "tv_downgraded" && log.failures.withLock { $0 }.last == .some(nil))
    }

    @Test func aSourceWhoseFilesWantATokenIsPassedOver() async throws {
        media.give("tv_samsung", .json(playable("TVHTML5", loggedIn: true, drm: true)))
        media.give("tv_downgraded", .status(400))
        media.give("WEB_REMIX", .json(playable("WEB_REMIX", title: "Song", loggedIn: true)))
        media.ends.withLock { $0 = 403 }
        let ask = ask(signedIn: true), engine = engine()
        #expect(try await resolve(ask, engine).stream.title == "Helper's")
        let timings = ask.log[\.timings]
        #expect(timings["native_premium_miss_drm"] == 1 && timings["tv_downgraded_miss_error"] == 1 && timings["web_music_miss_forbidden"] == 1)
        #expect(media.requests(of: "media").allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil && $0.value(forHTTPHeaderField: "Range") == "bytes=8997952-8999999" })
        #expect(engine.offReason("web_music") == "forbidden" && engine.offReason("native_premium") == nil)
        #expect(log.failures.withLock { $0 } == ["drm"], "the first source's reason")
        media.ends.withLock { $0 = 206 }
        #expect(try await resolve(self.ask(signedIn: true), engine).stream.title == "Helper's", "left alone for a while")
    }

    /// What YouTube says once it has dropped the player file whose timestamp it was sent.
    @Test func thePageToReloadIsThePlayerFile() async throws {
        media.oldest.withLock { $0 = 20803 }
        media.give("tv_samsung", .json(playable("TVHTML5", loggedIn: true)))
        media.give("tv_downgraded", .json(playable("TVHTML5", loggedIn: true)))
        media.give("VISIONOS", .json(playable("VISIONOS", n: false, title: "A title")))
        let newer = PlayerScripts.Current(version: "e03ac44e", signatureTimestamp: 20803, folder: Self.folder)
        #expect(try await resolve(ask(signedIn: true), engine(renewed: newer)).stream.source == "native_premium")
        // Without a newer one the app can read, it's this source's trouble, and Settings says so.
        let engine = engine()
        for _ in 0..<4 { #expect(try await resolve(ask(signedIn: true), engine).stream.source == "tv_downgraded") }
        #expect(engine.offReason("native_premium") == "solve" && log.failures.withLock { $0 } == [nil, "solve", "solve", "solve", "solve"])
    }

    @Test func aRefusalIsSaidAtOnceAndAPassingOneIsNot() async throws {
        media.give("tv_samsung", .json(refusal("UNPLAYABLE", "The page needs to be reloaded.")))
        media.give("tv_downgraded", .json(refusal("LOGIN_REQUIRED", "This is a private video. Please sign in to verify that you may see it.")))
        do {
            _ = try await resolve(ask(signedIn: true), engine())
            Issue.record("A private video played")
        } catch let failure as AppFailure { #expect(FailureMessage.Kind(message: failure.localizedDescription) == .privateVideo) }
        #expect(media.requests(of: "WEB_REMIX").isEmpty)
    }

    /// Nobody has its files yet, an account or the helper no more than the rest.
    @Test func aStreamThatJustEndedIsSaidToHave() async throws {
        var ended = playable("TVHTML5", title: "A stream", loggedIn: true)
        ended["videoDetails"] = ["videoId": Self.video, "title": "A stream", "lengthSeconds": "0", "isPostLiveDvr": true]
        media.give("tv_samsung", .json(ended)); media.give("VISIONOS", .json(ended))
        let error = await #expect(throws: AppFailure.self) { try await resolve(ask(signedIn: true), engine()) }
        #expect(error.map { FailureMessage.Kind(message: $0.localizedDescription) } == .justEnded)
    }

    @Test func aSessionYouTubeNoLongerTakesSkipsTheAccountsOthers() async throws {
        media.give("tv_samsung", .json(playable("TVHTML5", loggedIn: false)))
        media.give("VISIONOS", .json(playable("VISIONOS", n: false, title: "A title")))
        let engine = engine()
        let answer = try await resolve(ask(signedIn: true, waiting: true), engine)
        #expect(answer.stream.withoutAccount && answer.stream.source == "native" && !media.asked.contains("tv_downgraded"))
        #expect(engine.offReason("native_premium") == "logged_out" && log.failures.withLock { $0 } == ["logged_out"])
    }

    @Test func aClickDoesntWaitForAPlayerFile() async throws {
        media.give("VISIONOS", .json(playable("VISIONOS", n: false, title: "A title")))
        let click = ask(signedIn: true, waiting: true)
        #expect(try await resolve(click, engine(ready: [])).stream.withoutAccount)
        #expect(click.log[\.timings]["native_premium_miss_not_ready"] == 1 && click.log[\.timings]["tv_downgraded_miss_not_ready"] == 1)
        #expect(log.failures.withLock { $0 }.isEmpty, "says nothing of the path")
        // Look-ahead has the time.
        media.give("tv_samsung", .json(playable("TVHTML5", loggedIn: true)))
        #expect(try await resolve(ask(signedIn: true), engine(ready: [])).stream.source == "native_premium")
    }

    @Test func signedOutTheCookielessAnswerThenTheBackups() async throws {
        media.give("VISIONOS", .json(refusal("UNPLAYABLE", "This video is not available")))   // one made for kids
        media.give("tv_downgraded", .json(playable("TVHTML5")))
        let answer = try await resolve(ask(signedIn: false), engine())
        #expect(answer.stream.source == "tv_downgraded" && answer.stream.title.isEmpty && !answer.stream.withoutAccount)
        #expect(media.asked.first == "VISIONOS" && !media.asked.contains("tv_samsung"))
        #expect(media.requests(of: "tv_downgraded").first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aVisitorIDWhoseFilesStopPartwayIsGivenBack() async throws {
        media.give("VISIONOS", .json(playable("VISIONOS", n: false, title: "A title")))
        media.give("tv_downgraded", .json(playable("TVHTML5")))
        media.refusals.withLock { $0 = 1 }
        let engine = engine()
        #expect(try await resolve(ask(signedIn: false), engine).stream.source == "native")
        #expect(media.asked == ["VISIONOS", "media", "VISIONOS", "media"], "asked again as someone new")
        #expect(try await resolve(ask(signedIn: false), engine).stream.source == "native" && media.asked.count == 5, "proven: not read again")
        // Refused in playback later: the next start asks as someone new, and a backup plays when that's no better.
        engine.refused("native", fromAccount: false, answered: Date())
        media.refusals.withLock { $0 = 2 }
        #expect(try await resolve(ask(signedIn: false), engine).stream.source == "tv_downgraded")
    }

    /// Whether the visitor ID's files stop partway is worth a second of a click, not four.
    @Test(arguments: [true, false]) func aClickWaitsASecondAtMostForTheVisitorCheck(waiting: Bool) async throws {
        media.give("VISIONOS", .json(playable("VISIONOS", n: false, title: "A title")))
        #expect(try await resolve(ask(signedIn: false, waiting: waiting), engine()).stream.source == "native")
        #expect(media.requests(of: "media").map(\.timeoutInterval) == [waiting ? 1 : 4])
    }

    /// Addresses are signed for the network they were asked on, so another one's refusal isn't the client's.
    @Test func aRefusalOnAnotherNetworkBlamesNobody() {
        let changed = Date(), engine = engine(networkSince: changed)
        engine.refused("native_premium", fromAccount: false, answered: changed - 60)
        #expect(engine.offReason("native_premium") == nil)
        engine.refused("native_premium", fromAccount: false, answered: changed + 1)
        #expect(engine.offReason("native_premium") == "forbidden")
    }

    @Test func offlineEndsItThere() async throws {
        media.give("tv_samsung", .offline); media.give("VISIONOS", .offline)
        await #expect(throws: URLError(.notConnectedToInternet)) { try await resolve(ask(signedIn: true, waiting: true), engine()) }
        #expect(!media.asked.contains("tv_downgraded"))
    }

    /// A connection that takes every request and brings nothing back. The rest, and the helper, would only wait as long each.
    @Test func whenNobodyAnswersItEndsAfterTwoAndBlamesNeither() async {
        for client in ["tv_samsung", "tv_downgraded", "WEB_REMIX", "VISIONOS"] { media.give(client, .silence) }
        let engine = engine()
        for _ in 0..<3 { await #expect(throws: URLError(.timedOut)) { try await resolve(ask(signedIn: true, waiting: true), engine) } }
        #expect(!media.asked.contains("WEB_REMIX") && engine.offReason("native_premium") == nil && engine.offReason("tv_downgraded") == nil)
        #expect(log.failures.withLock { $0 }.isEmpty, "says nothing of the path")
    }

    /// The others answer, so it's this one's trouble: after three it isn't waited for.
    @Test func aSourceThatStaysSilentIsLeftAlone() async throws {
        media.give("tv_samsung", .silence)
        media.give("tv_downgraded", .json(playable("TVHTML5", loggedIn: true))); media.give("VISIONOS", .json(playable("VISIONOS", n: false, title: "A title")))
        let engine = engine()
        for _ in 0..<3 {
            #expect(engine.offReason("native_premium") == nil)
            #expect(try await resolve(ask(signedIn: true), engine).stream.source == "tv_downgraded")
        }
        #expect(engine.offReason("native_premium") == "timed_out")
    }

    @Test func whatsAskedAfterASilenceGoesOverAnotherConnection() async throws {
        let server = DistantServer(["page": Data("Hello".utf8)]), before = MediaEngine.session
        var request = URLRequest(url: server.url("page"))
        #expect(try await MediaEngine.send(request).1 == 200 && MediaEngine.session === before)
        server.next("page", .silence)
        request.timeoutInterval = 0.2
        let error = await #expect(throws: URLError.self) { try await MediaEngine.send(request) }
        #expect(error?.code == .timedOut && MediaEngine.session !== before)
        #expect(try await MediaEngine.send(URLRequest(url: server.url("page"))).1 == 200)
    }

    /// A connection kept from before sleep, which the server has closed since.
    @Test func aClosedConnectionIsAskedOnAgain() async throws {
        media.give("VISIONOS", .json(playable("VISIONOS", n: false, title: "A title")))
        media.drops.withLock { $0 = 1 }
        #expect(try await resolve(ask(signedIn: false), engine()).stream.source == "native")
        #expect(media.asked == ["VISIONOS", "VISIONOS", "media"])
    }

    @Test func nothingIsSentAnywhereElse() async {
        let engine = engine()
        for address in ["https://example.com/youtubei/v1/player", "http://www.youtube.com/youtubei/v1/player"] {
            await #expect(throws: URLError.self) { try await engine.youTube(URLRequest(url: URL(string: address)!)) }
        }
        #expect(await engine.endStatus(URL(string: "https://example.com/videoplayback?clen=9000000")!) == nil && media.asked.isEmpty)
    }

    // MARK: Waiting

    @Test func aWaitEndsOnceSomeoneIsWaiting() async throws {
        let urgency = Urgency(), began = Date()
        let waiting = Task { try await PlayerSource.value(until: urgency, poll: .milliseconds(10)) { try await Task.sleep(for: .seconds(3600)) } }
        try await Task.sleep(for: .milliseconds(50))
        urgency.raise()
        await #expect(throws: PlayerSource.WaitedOn.self) { try await waiting.value }
        #expect(Date().timeIntervalSince(began) < 60, "not the hour")
        #expect(try await PlayerSource.value(until: Urgency()) { 7 } == 7)
        await #expect(throws: URLError.self) { try await PlayerSource.value(until: Urgency()) { throw URLError(.badServerResponse) } }
    }

    @Test func aSolveThatNeverReturnsTimesOutAndIsTheLast() async throws {
        let hung = Solver(testJob: { _, _, _ in Thread.sleep(forTimeInterval: 3600); throw Solver.Failure(reason: "never") }), script = Self.script(.main)
        do { _ = try await hung.solve(script, n: ["x"], sig: [], timeout: 0.2); Issue.record("A hung solve answered") }
        catch let failure as Solver.Failure { #expect(failure.reason == "timeout") }
        #expect(hung.stuck)
        do { _ = try await hung.solve(script, n: ["x"], sig: []); Issue.record("A stuck solver answered") }
        catch let failure as Solver.Failure { #expect(failure.reason == "stuck") }
        let quick = Solver(testJob: { _, _, _ in Solver.Answer(solutions: .init(), seconds: 0.01) })
        #expect(try await quick.solve(script, n: ["x"], sig: [], timeout: 2).seconds == 0.01 && !quick.stuck)
    }
}
