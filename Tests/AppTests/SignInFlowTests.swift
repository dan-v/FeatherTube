import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Signing in without Google's page: nothing is loaded, and nothing is saved.
@MainActor @Suite final class SignInFlowTests {
    var saved: [String] = []
    var identity: @MainActor (Data) async throws -> AccountIdentity = { _ in AccountIdentity(name: "Someone") }
    var saving: () throws -> Void = {}
    var flow: SignInFlow!
    init() { flow = SignInFlow(page: { GooglePage(loads: false) }, identity: { [unowned self] in try await identity($0) },
                               save: { [unowned self] _, account in try saving(); saved.append(account.name) }) }

    static func jar(_ names: [String]) -> Data {
        Data(names.map { ".youtube.com\tTRUE\t/\tTRUE\t0\t\($0)\tmade-up\n" }.joined().utf8)
    }
    let whole = SignInFlowTests.jar(SignInReport.Cookies.expected)

    @Test func googlesPageSignsInAndIsGone() async throws {
        flow.begin()
        #expect(flow.step == .start && flow.google == nil)
        flow.signInWithGoogle()
        let page = try #require(flow.google)
        #expect(flow.step == .onGoogle && flow.isBusy)
        page.ended?(.signedIn(whole))
        #expect(flow.google == nil && flow.step == .checking && page.ended == nil)
        await until({ self.flow.step == .idle })
        #expect(saved == ["Someone"] && flow.report?.text.hasSuffix("Worked\n") == true)
    }

    @Test func whatWentWrongIsSaidAndTriedAgain() async throws {
        let ends: [(GooglePage.End, (any Error)?, SignInFlow.Failure)] = [
            (.notSignedIn, nil, .signedOut), (.failed(URLError(.notConnectedToInternet)), nil, .offline),
            (.signedIn(whole), URLError(.notConnectedToInternet), .offline), (.signedIn(whole), SessionRejected(), .signedOut),
            (.signedIn(whole), HTTPFailure(status: 401), .signedOut), (.signedIn(whole), HTTPFailure(status: 503), .unanswered),
        ]
        flow.signInWithGoogle()
        for (end, error, failure) in ends {
            identity = { _ in if let error { throw error }; return AccountIdentity(name: "Someone") }
            flow.google?.ended?(end)
            await until({ !self.flow.isBusy })
            #expect(flow.step == .failed(failure) && saved.isEmpty && !SignInText.failure(failure).title.isEmpty)
            flow.signInWithGoogle()
            #expect(flow.step == .onGoogle)
        }
        identity = { _ in AccountIdentity(name: "Someone") }
        saving = { throw AppFailure(message: "The Keychain is locked.") }
        flow.google?.ended?(.signedIn(whole))
        await until({ !self.flow.isBusy })
        #expect(flow.step == .failed(.notSaved("The Keychain is locked.")))
    }

    /// A session that has ended: one press to Google's page, and Cancel is back in the app.
    @Test func signingInAgainGoesStraightToGoogle() async {
        flow.beginAgain()
        #expect(flow.step == .onGoogle)
        flow.back()
        #expect(flow.step == .idle && flow.google == nil)
        flow.beginAgain()
        flow.google?.ended?(.notSignedIn)
        #expect(flow.step == .failed(.signedOut))
        flow.back()
        #expect(flow.step == .idle && saved.isEmpty)
        flow.beginAgain()
        flow.google?.ended?(.signedIn(whole))
        await until({ self.flow.step == .idle })
        #expect(saved == ["Someone"])
        flow.begin()
        #expect(flow.step == .start, "signed out later, it starts at the first step again")
    }

    @Test func leavingSavesNothing() async throws {
        flow.signInWithGoogle()
        let page = try #require(flow.google)
        flow.back()
        #expect(flow.step == .start && flow.google == nil && page.ended == nil)
        // Left while YouTube was being asked: its answer comes too late.
        let asking = Answer<AccountIdentity>()
        identity = { _ in try await asking() }
        flow.signInWithGoogle()
        flow.google?.ended?(.signedIn(whole))
        await until({ asking.isWaiting })
        flow.dismiss()
        asking.give(AccountIdentity(name: "Late"))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(saved.isEmpty && flow.step == .idle)
    }

    @Test func whereGooglesPageIsComesFromItsAddress() throws {
        let places: [(String, GooglePage.Place)] = [
            (GooglePage.address.absoluteString, .opening), ("https://accounts.google.com/v3/signin/identifier?x=1", .email),
            ("https://accounts.google.com/v3/signin/challenge/pwd?x=1", .password), ("https://accounts.google.com/v3/signin/challenge/pk/presend", .passkey),
            ("https://accounts.google.com/v3/signin/challenge/totp", .twoStep), ("https://accounts.google.com/v3/signin/rejected?rrk=46", .refused),
            ("https://www.youtube.com/robots.txt", .youTube), ("https://accounts.youtube.com/accounts/SetSID", .other),
            ("https://accounts.google.co.uk/accounts/SetSID", .other), ("https://accounts.google.de/v3/signin/challenge/pwd", .password),
            ("https://accounts.google.com.example.org/v3/signin/identifier", .other), ("https://accounts.google.evil/v3/signin/identifier", .other), ("https://notyoutube.com/", .other),
        ]
        for (address, place) in places { #expect(GooglePage.place(of: try #require(URL(string: address))) == place, "\(address)") }
        #expect(SignInText.google(.refused) != nil && SignInText.google(.passkey) != nil && SignInText.google(.password) == nil)
    }

    @Test func theWindowOnlyOpensGoogleAndYouTube() throws {
        let opened = [GooglePage.address.absoluteString, "https://www.youtube.com/signin", "https://accounts.youtube.com/accounts/SetSID", "https://support.google.com/accounts",
                      "https://accounts.google.co.uk/accounts/SetSID", "https://accounts.google.com.au/accounts/SetSID"]
        let kept = ["http://accounts.google.com/", "https://accounts.google.com:8443/", "https://accounts.google.com@example.org/", "https://google.com@accounts.google.com/",
                    "https://accounts.google.com.example.org/", "https://notgoogle.com/", "https://youtube.com.evil.example/", "https://login.example.edu/", "https://maps.google.de/",
                    "about:blank", "file:///etc/hosts", "javascript:alert(1)", "data:text/html,x"]
        for address in opened { #expect(GooglePage.opens(try #require(URL(string: address))), "\(address)") }
        for address in kept { #expect(!GooglePage.opens(try #require(URL(string: address))), "\(address)") }
        #expect(SignInText.google(.elsewhere) != nil)
    }

    /// Google's own cookies stay in the web view, which is thrown away.
    @Test func onlyYouTubesCookiesAreTaken() throws {
        func cookie(_ name: String, _ domain: String) throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [.name: name, .value: "made-up", .domain: domain, .path: "/", .secure: "TRUE", .expires: Date(timeIntervalSinceNow: 9_000)]))
        }
        #expect(try GooglePage.session(in: [cookie("SAPISID", ".google.com"), cookie("VISITOR_INFO1_LIVE", ".youtube.com")]) == nil)
        let session = try #require(try GooglePage.session(in: [cookie("SAPISID", ".youtube.com"), cookie("LOGIN_INFO", ".youtube.com"), cookie("SID", ".google.com")]))
        #expect(YouTubeCookie.parse(session).map(\.name) == ["SAPISID", "LOGIN_INFO"])
        #expect(!String(decoding: session, as: UTF8.self).contains("google.com"))
    }

    /// Whatever an error or a cookie holds, none of it is in the details: not even its first four characters.
    @Test func theDetailsGiveNothingAway() throws {
        let secrets = ["Vq7xCookieValue", "Jm9pAccountName", "Wd5tAddress@example.com", "/Users/Hb8nHomeFolder/Library", "Nf6sCookieName", "Ty4kHost.example"]
        let every = secrets.joined(separator: " ")
        let jar = Data((String(decoding: Self.jar(["SAPISID"]), as: UTF8.self) + ".youtube.com\tTRUE\t/\tTRUE\t0\t\(secrets[4])\t\(secrets[0])\n\(every)\n").utf8)
        let errors: [any Error] = [
            AppFailure(message: every), AppFailure(message: every, causes: Resolver.causes(status: 1, said: "ERROR: \(every) HTTP Error 403: \(every) login required")),
            NSError(domain: every, code: 7, userInfo: [NSLocalizedDescriptionKey: every, NSFilePathErrorKey: every]),
            URLError(.badServerResponse, userInfo: [NSURLErrorFailingURLErrorKey: URL(filePath: every)]), CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: every]),
            HTTPFailure(status: 500), SessionRejected(), CookieJar.NotASession.signedOut,
        ]
        for error in errors {
            let report = SignInReport([.opening, .email, .password])
            report.read(jar); report.failed(error)
            let text = report.text
            for secret in secrets { #expect(!text.localizedCaseInsensitiveContains(secret.prefix(4) == "/Use" ? "Hb8n" : secret.prefix(4)), "\(error)") }
            #expect(!text.contains(NSHomeDirectory()) && !text.contains(NSUserName()) && text.contains("missing APISID"))
        }
        #expect(SignInReport.describe(errors[1]) == "helper exit 1, HTTP 403, login required")
        #expect(SignInReport.describe(errors[2]) == "NSError 7" && SignInReport.describe(errors[4]) == "NSCocoaErrorDomain 257")
    }

    /// Nobody opens links until someone has signed in; signed out again, they wait again.
    @Test func aLinkWaitsForTheSignIn() throws {
        let lifecycle = ApplicationLifecycle()
        func watch(_ n: Int) throws -> URL { try #require(URL(string: "https://www.youtube.com/watch?v=\(FeedVideo.sample(n).id)")) }
        var played: [URL] = [], pages: [Route] = []
        lifecycle.receive(try watch(1)); lifecycle.receive(try watch(2))
        lifecycle.receive(try #require(URL(string: "https://www.youtube.com/channel/\(Channel.sample(1).id)")))
        lifecycle.openVideoLink = { played.append($0) }; lifecycle.openPage = { pages.append($0) }
        #expect(played.map(\.query) == ["v=\(FeedVideo.sample(1).id)", "v=\(FeedVideo.sample(2).id)"] && pages.map(\.channelID) == [Channel.sample(1).id])
        lifecycle.openVideoLink = nil
        lifecycle.receive(try watch(3))
        #expect(played.count == 2)
        lifecycle.openVideoLink = { played.append($0) }
        #expect(played.count == 3)
    }
}
