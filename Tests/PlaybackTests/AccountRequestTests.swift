import CryptoKit
import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// What the account's requests carry, when one is tried again, and what becomes of one whose session goes.
extension SharedStateTests {
    /// The signed-in session's requests, answered by the test until `leaveYouTube`.
    func youTube(_ answer: @escaping (String, JSON) throws -> JSON = { _, _ in [:] }) -> FakeTransport {
        let transport = FakeTransport()
        transport.answer = answer
        YouTubeAccount.makeTransport = { transport }
        YouTubeAccount.invalidateSession()
        return transport
    }
    func leaveYouTube() {
        YouTubeAccount.makeTransport = { FakeTransport() }
        YouTubeAccount.invalidateSession()
    }
    static func http(_ status: Int) -> any Error { HTTPFailure(status: status) }
    private func subscribe() async throws { try await YouTubeAccount.changeSubscription(channelID: Channel.sample(1).id, subscribe: true) }

    // MARK: Signing

    @Test func aRequestIsSignedAsTheAccount() async throws {
        let youTube = youTube()
        youTube.home["DELEGATED_SESSION_ID"] = "made-up-brand"
        try session.save(Self.cookies("made-up-cookie") + Data(".youtube.com\tTRUE\t/\tTRUE\t0\tSID\tanother\n".utf8))
        try await subscribe()
        #expect(youTube.paths == ["home", "subscription/subscribe"])
        let home = youTube.sent[0], request = youTube.sent[1]
        #expect(home.url?.absoluteString == "https://www.youtube.com/?hl=en" && home.value(forHTTPHeaderField: "Cookie") == "SAPISID=made-up-cookie; SID=another")
        #expect(request.httpMethod == "POST" && request.url?.absoluteString == "https://www.youtube.com/youtubei/v1/subscription/subscribe?prettyPrint=false&key=made-up-key")
        var headers = request.allHTTPHeaderFields ?? [:]
        let authorization = try #require(headers["Authorization"])
        headers["Authorization"] = nil
        #expect(headers == ["Content-Type": "application/json", "Cookie": "SAPISID=made-up-cookie; SID=another", "Origin": "https://www.youtube.com",
                            "Referer": "https://www.youtube.com/", "X-Youtube-Client-Name": "1", "X-Youtube-Client-Version": "2.fake",
                            "X-Goog-AuthUser": "2", "X-Goog-PageId": "made-up-brand"])
        #expect(authorization == Self.authorization(authorization, secret: "made-up-cookie"))
        let body = request.json as NSDictionary
        #expect(body == ["channelIds": [Channel.sample(1).id], "params": "EgIIAhgA",
                         "context": ["client": ["clientName": "WEB", "clientVersion": "2.fake"], "user": ["onBehalfOfUser": "made-up-brand"]]])
        leaveYouTube()
    }
    @Test func unsubscribingAsksForThatChannelAlone() async throws {
        let youTube = youTube()
        try await YouTubeAccount.changeSubscription(channelID: Channel.sample(1).id, subscribe: false)
        await #expect(throws: AppFailure.self) { try await YouTubeAccount.changeSubscription(channelID: "no channel", subscribe: false) }
        #expect(youTube.paths == ["home", "subscription/unsubscribe"])
        var body = youTube.sent[1].json
        body["context"] = nil
        #expect(body as NSDictionary == ["channelIds": [Channel.sample(1).id], "params": "CgIIAhgA"])
        leaveYouTube()
    }

    /// YouTube counts a watch for whoever's cookies come with it, and no one else gets them.
    @Test func aWatchIsReportedAsTheAccountAndToYouTubeAlone() async throws {
        let youTube = youTube(), report = Self.addresses.watchtime
        try session.save(cookies + Data("www.youtube.com\tFALSE\t/\tTRUE\t0\tONLY_WWW\tone-host\n".utf8))
        await YouTubeAccount.client.report(report)
        #expect(youTube.sent.map(\.url) == [report] && youTube.sent[0].httpMethod == "GET")
        #expect(youTube.sent[0].allHTTPHeaderFields == ["Cookie": "SAPISID=made-up-cookie", "User-Agent": "Mozilla/5.0"])
        await YouTubeAccount.client.report(URL(string: "https://example.com/api/stats/watchtime?docid=x")!)
        session.disconnect()
        await YouTubeAccount.client.report(report)
        #expect(youTube.sent.count == 1)
        leaveYouTube()
    }

    /// The authorization YouTube expects at the second the given one names.
    static func authorization(_ given: String, secret: String) -> String {
        let second = given.dropFirst("SAPISIDHASH ".count).prefix { $0 != "_" }
        let hash = Insecure.SHA1.hash(data: Data("\(second) \(secret) https://www.youtube.com".utf8)).map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(second)_\(hash)"
    }

    @Test func whoseCookiesTheseAreIsAskedWithThemAlone() async throws {
        let youTube = youTube { _, _ in ["activeAccountHeaderRenderer": ["accountName": ["simpleText": "Somebody"], "channelHandle": ["simpleText": "@somebody"]]] }
        let copied = Data(".youtube.com\tTRUE\t/\tTRUE\t0\t__Secure-3PAPISID\tcopied\n".utf8)
        #expect(try await YouTubeAccount.identity(cookies: copied) == AccountIdentity(name: "Somebody", handle: "@somebody"))
        #expect(youTube.paths == ["account/account_menu"])
        var headers = youTube.sent[0].allHTTPHeaderFields ?? [:]
        let authorization = try #require(headers["Authorization"])
        headers["Authorization"] = nil
        #expect(authorization == Self.authorization(authorization, secret: "copied"))
        #expect(headers == ["Content-Type": "application/json", "Cookie": "__Secure-3PAPISID=copied", "Origin": "https://www.youtube.com",
                            "Referer": "https://www.youtube.com/", "X-Youtube-Client-Name": "1", "X-Youtube-Client-Version": "2.20251020.00.00",
                            "X-Goog-AuthUser": "0", "User-Agent": PublicChannel.userAgent])
        await #expect(throws: SessionRejected.self) { try await YouTubeAccount.identity(cookies: Data()) }
        youTube.answer = { _, _ in [:] }
        await #expect(throws: SessionRejected.self) { try await YouTubeAccount.identity(cookies: copied) }
        #expect(youTube.sent.count == 2)
        leaveYouTube()
    }

    @Test func signedOutReadsCarryNothingAndChangesAreRefused() async throws {
        let youTube = youTube { _, _ in ["responseContext": ["mainAppWebResponseContext": ["loggedOut": true]], "contents": ["twoColumnSearchResultsRenderer": JSON()]] }
        session.disconnect()
        #expect(try await YouTubeAccount.search("cats", limit: 20).videos.isEmpty)
        #expect(youTube.paths == ["search"] && youTube.sent[0].url?.query == "prettyPrint=false")
        #expect(youTube.sent[0].allHTTPHeaderFields == ["Content-Type": "application/json", "User-Agent": PublicChannel.userAgent])
        #expect(youTube.sent[0].json["context"] as? NSDictionary == PublicChannel.context as NSDictionary)
        await #expect(throws: AppFailure.self) { try await subscribe() }
        #expect(youTube.sent.count == 1)
        leaveYouTube()
    }

    // MARK: The home page's account context

    @Test func requestsShareOneReadOfTheHomePage() async throws {
        let youTube = youTube { _, _ in ["contents": ["twoColumnSearchResultsRenderer": JSON()]] }
        async let first = YouTubeAccount.search("one", limit: 20), second = YouTubeAccount.search("two", limit: 20)
        _ = try await (first, second)
        _ = try await YouTubeAccount.search("three", limit: 20)
        #expect(youTube.paths == ["home", "search", "search", "search"])
        let saved = String(decoding: try Data(contentsOf: AppFolders.caches.appending(path: "account-config.json")), as: UTF8.self)
        #expect(saved.contains("made-up-key") && !saved.contains("made-up-cookie"))
        _ = try await YouTubeClient(transport: youTube).ask("search", [:]) { $0.count }
        #expect(youTube.paths.count == 5, "nor does the next launch read it again")
        try session.save(Self.cookies("another-made-up-cookie"))
        _ = try await YouTubeAccount.search("four", limit: 20)
        #expect(youTube.paths.suffix(2) == ["home", "search"], "another account reads its own")
        leaveYouTube()
    }

    /// After a bot check a quiet refresh waits its turn, for minutes if need be. A page someone opens meanwhile doesn't.
    @Test func whoeverWaitsForTheHomePageHurriesIt() async throws {
        let youTube = youTube { _, _ in ["contents": ["twoColumnSearchResultsRenderer": JSON()]] }, gate = Answer<Void>()
        var home: RequestDemand?
        youTube.beforeAnswer = { if $0.isHomePage { home = RequestDemand.current; try await gate() } }
        let quiet = Task { try await RequestDemand.$current.withValue(RequestDemand(.background)) { try await YouTubeAccount.search("one", limit: 20) } }
        await until({ gate.isWaiting })
        #expect(home?.lane == .background)
        let opened = Task { try await YouTubeAccount.search("two", limit: 20) }
        await until({ home?.lane == .interactive })
        gate.give(())
        _ = try await (quiet.value, opened.value)
        #expect(youTube.paths.sorted() == ["home", "search", "search"])
        leaveYouTube()
    }

    @Test func aSignedOutHomePageIsNotKept() async throws {
        let youTube = youTube()
        youTube.home["LOGGED_IN"] = false
        await #expect(throws: SessionRejected.self) { try await subscribe() }
        youTube.home["LOGGED_IN"] = true
        try await subscribe()
        #expect(youTube.paths == ["home", "home", "subscription/subscribe"] && helper.runs == 0)
        youTube.answer = { _, _ in ["responseContext": ["mainAppWebResponseContext": ["loggedOut": true]]] }
        await #expect(throws: SessionRejected.self) { try await subscribe() }
        leaveYouTube()
    }

    /// The sign-in takes this copy when YouTube has set no other, so every request does.
    @Test func theCopyForOtherSitesSignsWhenItIsAllThereIs() async throws {
        let youTube = youTube()
        try session.save(Data(".youtube.com\tTRUE\t/\tTRUE\t0\t__Secure-3PAPISID\tcopied\n".utf8))
        try await subscribe()
        #expect(youTube.paths == ["home", "subscription/subscribe"] && YouTubeAccount.accountKey != nil)
        let authorization = try #require(youTube.sent[1].value(forHTTPHeaderField: "Authorization"))
        #expect(authorization == Self.authorization(authorization, secret: "copied"))
        leaveYouTube()
    }

    /// As one saved long ago can be by now.
    @Test func cookiesThatCantSignAreLeftToTheHelper() async throws {
        let youTube = youTube()
        session.disconnect()
        try Data("# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tTRUE\t0\tSID\tmade-up\n".utf8).write(to: PremiumSession.localSessionURL)
        preferences.set(false, forKey: PreferenceKey.sessionDisconnected)
        await #expect { try await self.subscribe() } throws: { ($0 as? SessionRejected)?.certain == false }
        #expect(youTube.sent.isEmpty)
        leaveYouTube()
    }

    // MARK: Trying again

    /// A change refreshes the session and the context, and goes once more; not a third time.
    @Test(arguments: [401, 403]) func aRefusedChangeIsTriedOnceMore(_ status: Int) async throws {
        var refusals = 1
        let youTube = youTube { _, _ in
            if refusals > 0 { refusals -= 1; throw Self.http(status) }
            return [:]
        }
        try await subscribe()
        #expect(youTube.paths == ["home", "subscription/subscribe", "home", "subscription/subscribe"] && helper.runs == 1)
        refusals = .max
        await #expect(throws: (any Error).self) { try await subscribe() }
        #expect(youTube.paths.count == 7 && helper.runs == 2)
        leaveYouTube()
        await finish()
    }

    /// The helper, which a failed read falls back to, refreshes the session itself.
    @Test func aRefusedReadIsTriedOnceMoreWithoutTheHelper() async throws {
        let youTube = youTube { _, _ in throw Self.http(403) }
        await #expect(throws: (any Error).self) { try await YouTubeAccount.search("cats", limit: 20) }
        #expect(youTube.paths == ["home", "search", "home", "search"] && helper.runs == 0)
        leaveYouTube()
    }

    /// The helper's word for it is as good as YouTube's: a page offers to sign in again, and a video isn't taken out another way.
    @Test func aSessionTheHelperFindsOverIsOver() async throws {
        let youTube = youTube { _, _ in throw Self.http(401) }
        helper.signedOut = true
        await #expect(throws: SessionRejected.self) { _ = try await Resolver().watchLaterPage() }
        #expect(youTube.calls.map(\.apiPath) == ["browse", "browse"] && helper.runs == 1)
        await #expect(throws: SessionRejected.self) { try await YouTubeAccount.setWatchLater(videoID: FeedVideo.sample(1).id, saved: false) }
        #expect(youTube.calls.dropFirst(2).map(\.apiPath) == ["browse/edit_playlist"] && helper.runs == 2)
        helper.signedOut = false
        leaveYouTube()
        await finish()
    }

    /// Any other error status asks for the context again next time; a lost connection says nothing about it, nor does "slow down".
    @Test func otherFailuresAreNotTriedAgain() async throws {
        let youTube = youTube { _, _ in throw URLError(.networkConnectionLost) }
        await #expect(throws: URLError.self) { try await subscribe() }
        for status in [429, 500] {
            youTube.answer = { _, _ in throw Self.http(status) }
            await #expect(throws: (any Error).self) { try await subscribe() }
        }
        #expect(youTube.paths == ["home", "subscription/subscribe", "subscription/subscribe", "subscription/subscribe"])
        youTube.answer = { _, _ in [:] }
        try await subscribe()
        #expect(youTube.paths.suffix(2) == ["home", "subscription/subscribe"] && helper.runs == 0)
        leaveYouTube()
    }

    /// What YouTube's home page said is kept for the next launch: for the account it was said of, and for a day.
    @Test func whatIsKnownOfAnAccountIsItsOwnAndLastsADay() throws {
        let file = AppFolders.caches.appending(path: "account-config.json")
        let home = Data(#"ytcfg.set({"LOGGED_IN":true,"INNERTUBE_CONTEXT":{"client":{"clientVersion":"2.fake"}}});"#.utf8)
        let context = try AccountContext(homePage: home, fingerprint: "mine")
        defer { AccountContext.forget() }
        context.save()
        #expect(AccountContext.saved(for: "mine")?.clientVersion == "2.fake" && context.isCurrent(for: "mine"))
        #expect(AccountContext.saved(for: "another") == nil && !context.isCurrent(for: "another"))
        for (hours, lasts) in [(23.0, true), (25, false)] {
            var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? JSON)
            saved["saved"] = Date().timeIntervalSince1970 - hours * 3600
            try JSONSerialization.data(withJSONObject: saved).write(to: file)
            #expect((AccountContext.saved(for: "mine") != nil) == lasts, "after \(hours) hours")
        }
    }

    // MARK: A session that goes meanwhile

    /// At the home page, at the request, and at the second try's home page.
    @Test(arguments: [1, 2, 3]) func anAnswerForAnotherSessionIsDropped(_ request: Int) async throws {
        let youTube = youTube { _, _ in
            if request == 3 { throw Self.http(403) }
            return ["contents": ["twoColumnSearchResultsRenderer": JSON()]]
        }
        youTube.beforeAnswer = { [unowned youTube] _ in if youTube.sent.count == request { try self.session.save(Self.cookies("another-made-up-cookie")) } }
        await #expect(throws: CancellationError.self) { try await YouTubeAccount.search("cats", limit: 20) }
        #expect(youTube.sent.count == request && youTube.cancelled == 1, "nothing goes out for the new session")
        #expect(youTube.sent.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == "SAPISID=made-up-cookie" })
        #expect(!FileManager.default.fileExists(atPath: AppFolders.caches.appending(path: "account-config.json").path), "nor is the old account's context kept")
        leaveYouTube()
    }

    /// Its requests are stopped as it goes, which isn't a failure to work around.
    @Test(arguments: [1, 2]) func aStoppedRequestIsNoFailure(_ request: Int) async throws {
        let youTube = youTube()
        youTube.beforeAnswer = { [unowned youTube] _ in
            guard youTube.sent.count == request else { return }
            self.session.disconnect()
            throw URLError(.cancelled)
        }
        await #expect(throws: CancellationError.self) { _ = try await YouTubeAccount.related(videoID: FeedVideo.sample(1).id) }
        leaveYouTube()
    }

}

/// The network itself, with a stand-in for the wire.
@Suite(.serialized) struct YouTubeTransportTests {
    /// Answers by path, and says which hosts were reached.
    final class Wire: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var hosts: [String] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let url = request.url!
            Self.hosts.append(url.host!)
            func respond(_ status: Int, _ body: Data = Data("ok".utf8), _ headers: [String: String] = [:]) {
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            }
            switch url.path {
            case "/to":
                let next = String(url.query!), response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": next])!
                var request = request
                request.url = URL(string: next)
                client?.urlProtocol(self, wasRedirectedTo: request, redirectResponse: response)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
            case "/held": break
            case "/missing": respond(404)
            case "/huge": respond(200, Data(count: 8_000_000))
            default: respond(200)
            }
        }
    }
    private func get(_ url: String) async throws -> String {
        Wire.hosts = []
        let transport = YouTubeTransport(protocols: [Wire.self])
        defer { transport.cancel() }
        var request = URLRequest(url: URL(string: url)!)
        request.setValue("SAPISID=made-up-cookie", forHTTPHeaderField: "Cookie")
        return String(decoding: try await transport.data(for: request), as: UTF8.self)
    }

    @Test func cookiesFollowNoRedirectOffYouTube() async throws {
        #expect(try await get("https://www.youtube.com/to?https://www.youtube.com/elsewhere") == "ok")
        for elsewhere in ["https://consent.youtube.com/", "https://example.com/", "http://www.youtube.com/"] {
            await #expect { try await get("https://www.youtube.com/to?" + elsewhere) } throws: { ($0 as? HTTPFailure)?.status == 302 }
            #expect(Wire.hosts == ["www.youtube.com"])
        }
    }

    @Test func nothingGoesToAnotherHost() async {
        for url in ["https://example.com/", "http://www.youtube.com/", "https://music.youtube.com/"] {
            await #expect(throws: AppFailure.self) { try await get(url) }
            #expect(Wire.hosts.isEmpty)
        }
    }

    /// The session goes while one request is out and another waits for its turn, which a 429 has put off. Had it been invalidated, the one
    /// waiting would end the app by asking it for a task.
    @Test func whatIsOutStopsAndWhatWaitsIsNeverSent() async throws {
        Wire.hosts = []
        let pacer = RequestPacer(settings: .init(firstPause: 60)), turn = RequestDemand(.background)
        let transport = YouTubeTransport(protocols: [Wire.self], pacer: pacer)
        func ask(_ path: String) async throws { _ = try await transport.data(for: URLRequest(url: URL(string: "https://www.youtube.com/" + path)!)) }
        let out = Task { try await ask("held") }
        while Wire.hosts.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        await pacer.throttled()
        let waiting = Task { try await RequestDemand.$current.withValue(turn) { try await ask("next") } }
        while await pacer.snapshot.waiting == 0 { try await Task.sleep(for: .milliseconds(1)) }
        transport.cancel()
        await #expect { try await out.value } throws: { ($0 as? URLError)?.code == .cancelled }
        await pacer.promote(turn)
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(Wire.hosts.count == 1)
    }

    @Test func errorsAndEndlessAnswersAreFailures() async throws {
        await #expect { try await get("https://www.youtube.com/missing") } throws: { ($0 as? HTTPFailure)?.status == 404 }
        await #expect(throws: AppFailure.self) { try await get("https://s.youtube.com/huge") }
    }
}
