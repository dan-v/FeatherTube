import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Signing in, over made-up browser folders and without Google's page. No browser's own files are opened, and nothing is saved.
@MainActor @Suite final class SignInFlowTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "sign-in-\(UUID())")
    var saved: [String] = [], opened: [String] = [], blocked: [BrowserKind] = [], remembered: URL?, pauses = 0
    var identity: @MainActor (Data) async throws -> AccountIdentity = { _ in AccountIdentity(name: "Someone") }
    var answer: @MainActor (BrowserProfile, SignInReport.Reading) async throws -> SignInFlow.Session = SignInFlowTests.signedIn
    static let signedIn: @MainActor (BrowserProfile, SignInReport.Reading) async throws -> SignInFlow.Session = { .init(cookies: Data(), identity: AccountIdentity(name: $0.name), reader: $1.reader) }
    var saving: () throws -> Void = {}
    var flow: SignInFlow!
    init() { flow = SignInFlow(.init(
        google: { GooglePage(loads: false) },
        identity: { [unowned self] in try await identity($0) },
        find: { [unowned self] first in
            var found = SignInBrowsers.look(in: folder, first: first)
            found.blocked = blocked
            return found
        },
        remembered: { [unowned self] in remembered },
        read: { [unowned self] in try await answer($0, $1) },
        save: { [unowned self] session, profile in try saving(); saved.append(profile?.label ?? session.identity.name) },
        openYouTube: { [unowned self] in opened.append($0.label) },
        pause: { [unowned self] in pauses += 1; try await Task.sleep(for: .milliseconds(5)) })) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A profile signed in to YouTube or not, last used this many hours ago.
    @discardableResult
    func add(_ path: String, signedIn: Bool = true, hoursAgo: Double = 0) throws -> URL {
        let file = folder.appending(path: path), chromium = file.lastPathComponent == "Cookies"
        try? FileManager.default.removeItem(at: file)
        let database = try Database(file)
        database.run(chromium ? "CREATE TABLE cookies(host_key TEXT, name TEXT)" : "CREATE TABLE moz_cookies(host TEXT, name TEXT)")
        database.run("INSERT INTO \(chromium ? "cookies" : "moz_cookies") VALUES ('.youtube.com', '\(signedIn ? "SAPISID" : "PREF")')")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -hoursAgo * 3600)], ofItemAtPath: file.path)
        return file.deletingLastPathComponent()
    }
    func several() throws {
        try add("Google/Chrome/Default/Cookies", hoursAgo: 5)
        try add("BraveSoftware/Brave-Browser/Default/Cookies", hoursAgo: 1)
        try add("Firefox/Profiles/a.home/cookies.sqlite", hoursAgo: 9)
        try add("Vivaldi/Default/Cookies", signedIn: false)
    }
    var shown: [String]? { if case .choose(let choices) = flow.step { choices.map(\.profile.label) } else { nil } }
    func begin(expired: Bool = false) async { flow.begin(expired: expired); flow.useBrowser(); await until({ self.flow.step != .looking }) }

    @Test func thePickedBrowserSignsInWithNoSecondQuestion() async throws {
        try several()
        await begin()
        #expect(shown == ["Brave", "Chrome", "Firefox · home", "Vivaldi"], "signed in first, last used first, and none left out")
        #expect(flow.move(by: 1) && flow.chosen == 1 && flow.move(by: 2) && !flow.move(by: 1) && flow.move(by: -2))
        flow.pickChosen()
        await until({ self.flow.step == .idle })
        #expect(saved == ["Chrome"])
    }

    @Test func afterASessionEndedItsBrowserComesFirst() async throws {
        try several()
        remembered = folder.appending(path: "Firefox/Profiles/a.home")
        await begin(expired: true)
        #expect(shown?.first == "Firefox · home" && flow.expired)
        flow.dismiss()
        await begin()
        #expect(shown?.first == "Brave" && !flow.expired)
    }

    @Test func aProfileThatIsntSignedInHasYouTubeOpenedInIt() async throws {
        try several()
        await begin()
        flow.move(by: 3); flow.pickChosen()
        #expect(opened == ["Vivaldi"] && flow.isBusy)
        guard case .waiting(let profile) = flow.step else { Issue.record("\(flow.step)"); return }
        // The browser hasn't written it down yet.
        await until({ self.pauses > 1 })
        #expect(flow.step == .waiting(profile) && saved.isEmpty)
        try add("Vivaldi/Default/Cookies")
        await until({ self.flow.step == .idle })
        #expect(saved == ["Vivaldi"])
    }

    @Test func waitingForABrowserEndsWithGoingBack() async throws {
        try add("Vivaldi/Default/Cookies", signedIn: false)
        await begin()
        flow.pickChosen()
        await until({ self.pauses > 1 })
        flow.back()
        try add("Vivaldi/Default/Cookies")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(flow.step == .start && saved.isEmpty)
    }

    /// What macOS 27 does until it's allowed: it's said, never taken for a browser nobody has signed in to.
    @Test func browsersThatMacOSKeepsAreNamed() async throws {
        blocked = [.chrome, .brave]
        await begin()
        #expect(flow.step == .blocked([.chrome, .brave]))
        #expect(SignInText.unblock([.chrome, .brave]).contains("turn on Chrome or Brave"))
        // Back from System Settings with one of them allowed.
        blocked = [.brave]
        try add("Google/Chrome/Default/Cookies")
        flow.cameBack()
        await until({ self.shown != nil })
        #expect(shown == ["Chrome"] && flow.blocked == [.brave])
    }

    @Test func aFolderThatCantBeOpenedIsBlockedAndOneThatIsntThereIsnt() throws {
        let chrome = try add("Google/Chrome/Default/Cookies").deletingLastPathComponent()
        #expect(BrowserProfiles.blocked(in: folder).isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: chrome.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: chrome.path) }
        let found = SignInBrowsers.look(in: folder)
        #expect(found.choices.isEmpty && found.blocked == [.chrome])
    }

    @Test func noBrowserIsSaidAndTheWindowIsStillAWayIn() async {
        await begin()
        #expect(flow.step == .noBrowser)
        flow.signInWithGoogle()
        #expect(flow.step == .onGoogle && flow.google != nil)
    }

    /// Unreadable isn't signed out: it's listed, after the ones that are signed in, and picking it reads it.
    @Test func aProfileThatCantBeToldIsOfferedAnyway() async throws {
        try several()
        let odd = folder.appending(path: "Microsoft Edge/Default/Cookies")
        try FileManager.default.createDirectory(at: odd.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a database, long enough to look like a header".utf8).write(to: odd)
        await begin()
        #expect(shown == ["Brave", "Chrome", "Firefox · home", "Edge", "Vivaldi"] && flow.found[3].signedIn == nil)
        flow.pick(flow.found[3])
        await until({ self.flow.step == .idle })
        #expect(saved == ["Edge"] && opened.isEmpty)
    }

    @Test func aBrowserSignedInMeanwhileJoinsTheList() async throws {
        try several()
        await begin()
        flow.move(by: 1)
        try add("Arc/User Data/Default/Cookies", hoursAgo: 0)
        flow.cameBack()
        await until({ self.shown?.count == 5 })
        #expect(shown == ["Arc", "Brave", "Chrome", "Firefox · home", "Vivaldi"] && flow.chosen == 2, "still on Chrome")
    }

    @Test func eachProfileIsOpenedByItsFolder() throws {
        let url = try #require(URL(string: "https://www.youtube.com"))
        func arguments(_ browser: BrowserKind) -> [String]? { SignInBrowsers.arguments(BrowserProfile(browser: browser, name: "youtube", directory: URL(filePath: "/b/Profile 3")), opening: url) }
        #expect(arguments(.chrome) == ["--profile-directory=Profile 3", "https://www.youtube.com"])
        #expect(arguments(.firefox) == ["--profile", "/b/Profile 3", "https://www.youtube.com"] && arguments(.arc) == nil)
    }

    // MARK: On Google's page

    @Test func googlesPageSignsInAndIsGone() async throws {
        flow.begin()
        #expect(flow.step == .start && flow.google == nil)
        flow.signInWithGoogle()
        let page = try #require(flow.google)
        #expect(flow.isBusy)
        page.ended?(.signedIn(Self.jar(SignInReport.Cookies.expected)))
        #expect(flow.google == nil && flow.step == .checking)
        await until({ self.flow.step == .idle })
        #expect(saved == ["Someone"] && flow.report?.text.contains("The sign-in window: worked") == true)
    }

    @Test func whatGoesWrongOnGooglesPageIsSaid() async throws {
        let whole = Self.jar(SignInReport.Cookies.expected)
        let ends: [(GooglePage.End, (any Error)?, SignInFlow.Failure)] = [
            (.notSignedIn, nil, .signedOut), (.failed(URLError(.notConnectedToInternet)), nil, .offline),
            (.signedIn(whole), SessionRejected(), .rejected), (.signedIn(whole), HTTPFailure(status: 503), .unanswered),
        ]
        for (end, error, failure) in ends {
            identity = { _ in if let error { throw error }; return AccountIdentity(name: "Someone") }
            flow.signInWithGoogle()
            flow.google?.ended?(end)
            await until({ !self.flow.isBusy })
            #expect(flow.step == .failed(failure, nil) && flow.others.isEmpty && saved.isEmpty)
            #expect(!SignInText.failure(failure, nil).title.isEmpty && flow.report?.text.contains("Google’s page: opening") == true)
            flow.tryAgain()
            #expect(flow.step == .onGoogle)
        }
    }

    @Test func goingBackFromGoogleSavesNothing() async throws {
        flow.signInWithGoogle()
        let page = try #require(flow.google)
        flow.back()
        #expect(flow.step == .start && flow.google == nil && page.ended == nil)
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

    @Test func whatWentWrongIsSaidAndTriedAgain() async throws {
        try several()
        await begin()
        let whole = Self.jar(SignInReport.Cookies.expected), signedOut = Self.jar(["PREF"])
        // What was read before it failed, the error, what's said, and whether the helper had a go too.
        let errors: [(Data?, any Error, SignInFlow.Failure, Int)] = [
            (nil, BrowserKeyFailure(status: errSecUserCanceled), .refused, 1), (nil, BrowserKeyFailure(status: errSecAuthFailed), .refused, 1),
            (nil, BrowserKeyFailure(status: errSecItemNotFound), .unreadable, 2), (nil, AppFailure(message: "ERROR: odd"), .unreadable, 2),
            (whole, URLError(.notConnectedToInternet), .offline, 1), (signedOut, SessionRejected(), .signedOut, 2),
            (whole, SessionRejected(), .rejected, 2), (whole, HTTPFailure(status: 401), .rejected, 2), (whole, HTTPFailure(status: 503), .unanswered, 2),
        ]
        for (jar, error, failure, readers) in errors {
            answer = { _, notes in if let jar { notes.read(jar) }; throw error }
            flow.pickChosen()
            await until({ !self.flow.isBusy })
            guard case .failed(failure, let profile?) = flow.step else { Issue.record("\(flow.step)"); continue }
            #expect(flow.report?.readings.count == readers, "\(error)")
            #expect(profile.browser == .brave && flow.others.map(\.profile.browser) == [.chrome, .firefox, .vivaldi])
            #expect(!SignInText.failure(failure, profile).detail.contains("odd"))
            flow.chooseAnother()
            #expect(shown?.count == 4)
        }
        answer = Self.signedIn
        saving = { throw AppFailure(message: "The Keychain is locked.") }
        flow.pickChosen()
        await until({ !self.flow.isBusy })
        guard case .failed(.notSaved("The Keychain is locked."), _) = flow.step else { Issue.record("\(flow.step)"); return }
    }

    static func jar(_ names: [String]) -> Data {
        Data(names.map { ".youtube.com\tTRUE\t/\tTRUE\t0\t\($0)\tmade-up\n" }.joined().utf8)
    }

    @Test func whatTheAppCantReadTheHelperTriesOnce() async throws {
        try several()
        await begin()
        let second = Answer<SignInFlow.Session>()
        answer = { _, notes in
            if notes.reader == .app { throw BrowserCookies.Failure.wrongKey }
            return try await second()
        }
        flow.pickChosen()
        await until({ second.isWaiting })
        guard case .reading(let profile, again: true) = flow.step else { Issue.record("\(flow.step)"); return }
        #expect(SignInText.keychainAgain(profile.browser)?.contains("security") == true && SignInText.keychainAgain(.firefox) == nil)
        second.give(.init(cookies: Data(), identity: AccountIdentity(name: "Someone"), reader: .helper))
        await until({ self.flow.step == .idle })
        #expect(saved == ["Brave"])
        let text = try #require(flow.report?.text)
        #expect(text.contains("The app’s own reader: failed") && text.contains("the key doesn’t open the cookies") && text.contains("The helper: worked"))
    }

    @Test func whatYouTubeSaidIsToldOverWhatTheHelperCouldnt() async throws {
        try several()
        await begin()
        answer = { _, notes in
            if notes.reader == .helper { throw BrowserKeyFailure(status: nil) }
            notes.read(Self.jar(SignInReport.Cookies.expected))
            throw HTTPFailure(status: 403)
        }
        flow.pickChosen()
        await until({ !self.flow.isBusy })
        guard case .failed(.rejected, _) = flow.step else { Issue.record("\(flow.step)"); return }
    }

    /// Both readers' own steps, over a made-up Firefox file.
    @Test func aProfileIsReadStepByStep() async throws {
        let file = folder.appending(path: "Firefox/Profiles/a.home/cookies.sqlite"), database = try Database(file)
        database.run("CREATE TABLE moz_cookies(host TEXT, name TEXT, value TEXT, path TEXT, expiry INTEGER, isSecure INTEGER, isHttpOnly INTEGER)")
        database.run("INSERT INTO moz_cookies VALUES ('.youtube.com', 'SAPISID', 'made-up', '/', 4000000000, 1, 0), ('.youtube.com', 'SID', 'made-up', '/', 1000, 1, 0)")
        let profile = BrowserProfile(browser: .firefox, name: "home", directory: file.deletingLastPathComponent())
        let reading = SessionReading(password: { _ in Issue.record("Firefox has no key"); return "" }, helper: { _ in Self.jar(["SAPISID"]) },
                                     identity: { AccountIdentity(name: "\(YouTubeCookie.parse($0).count)") })
        let own = SignInReport.Reading(.app), session = try await reading(profile, own)
        #expect(session.reader == .app && session.identity.name == "1" && own.times.map(\.step) == [.copy, .decode, .check])
        #expect(own.cookies?.found == 2 && own.cookies?.usable == 1 && own.cookies?.missing.contains("SID") == true && own.cookies?.missing.contains("SAPISID") == false)
        let helper = SignInReport.Reading(.helper), other = try await reading(profile, helper)
        #expect(other.reader == .helper && helper.times.map(\.step) == [.copy, .helper, .check])
        // A file that's no database: said by SQLite's number.
        try Data("not a database, long enough to look like a header".utf8).write(to: file)
        let broken = SignInReport.Reading(.app)
        do { _ = try await reading(profile, broken); Issue.record("it was read") } catch { broken.failed(error) }
        #expect(broken.failedStep == .copy && broken.fault == "SQLite 26")
    }

    /// Whatever an error, a profile or a cookie holds, none of it is in the details: not even its first four characters.
    @Test func theDetailsGiveNothingAway() async throws {
        let secrets = ["Vq7xCookieValue", "Kz3wSafeStorageKey", "Jm9pAccountName", "Wd5tAddress@example.com", "Xg2rProfileName", "/Users/Hb8nHomeFolder/Library", "Nf6sCookieName", "Ty4kHost.example"]
        let every = secrets.joined(separator: " ")
        let profile = BrowserProfile(browser: .brave, name: every, directory: URL(filePath: every), address: every)
        let jar = Data((String(decoding: Self.jar(["SAPISID"]), as: UTF8.self) + ".youtube.com\tTRUE\t/\tTRUE\t0\t\(secrets[6])\t\(secrets[0])\n\(every)\n").utf8)
        let errors: [any Error] = [
            AppFailure(message: every), AppFailure(message: every, causes: Resolver.causes(status: 1, said: "ERROR: \(every) HTTP Error 403: \(every) login required")),
            NSError(domain: every, code: 7, userInfo: [NSLocalizedDescriptionKey: every, NSFilePathErrorKey: every]),
            URLError(.badServerResponse, userInfo: [NSURLErrorFailingURLErrorKey: URL(filePath: every)]), CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: every]),
            BrowserKeyFailure(status: errSecItemNotFound), HTTPFailure(status: 500), SessionRejected(), BrowserCookies.Failure.unreadable,
        ]
        for error in errors {
            answer = { _, notes in
                try await notes.timed(.check) { notes.read(jar); throw error }
            }
            flow.read(profile)
            await until({ !self.flow.isBusy })
            let text = try #require(flow.report?.text)
            for secret in secrets { #expect(!text.localizedCaseInsensitiveContains(secret.prefix(4) == "/Use" ? "Hb8n" : secret.prefix(4)), "\(error)") }
            #expect(!text.contains(NSHomeDirectory()) && !text.contains(NSUserName()) && text.contains("Brave") && text.contains("missing APISID"))
        }
        #expect(SignInReport.describe(errors[1]) == "helper exit 1, HTTP 403, login required")
        #expect(SignInReport.describe(errors[2]) == "NSError 7" && SignInReport.describe(errors[4]) == "NSCocoaErrorDomain 257")
    }

    @Test func cancelledWhileReadingNothingIsSaved() async throws {
        try several()
        await begin()
        let reading = Answer<SignInFlow.Session>()
        answer = { _, _ in try await reading() }
        flow.pickChosen()
        await until({ reading.isWaiting })
        #expect(flow.isBusy)
        flow.dismiss()
        reading.give(.init(cookies: Data(), identity: AccountIdentity(name: "Late"), reader: .app))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(flow.step == .idle && saved.isEmpty)
    }

    /// Only the browsers whose cookies the Keychain guards. A build signed ad hoc is a new app to it each time.
    @Test func whatMacOSWillAskIsSaidBeforehand() throws {
        #expect(SignInText.keychain([.firefox]) == nil)
        let text = try #require(SignInText.keychain([.firefox, .brave, .chrome, .chrome], adHoc: false))
        #expect(text.contains("Chrome or Brave") && !text.contains("Firefox") && text.contains("Always Allow") && !text.contains("update"))
        #expect(SignInText.keychain([.brave], adHoc: true)?.contains("after each update") == true)
    }

    @Test func aRefusalIsKnownFromTheHelpersWords() {
        #expect(BrowserKeyFailure.isSaid(in: "WARNING: find-generic-password failed\nERROR: [youtube:tab] login required"))
        #expect(BrowserKeyFailure.isSaid(in: "WARNING: cannot decrypt v10 cookies: no key found"))
        #expect(!BrowserKeyFailure.isSaid(in: "ERROR: [youtube:tab] login required"))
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

    @Test func aTestNeverFindsTheRealBrowsers() {
        #expect(AppFolders.browsersAreMadeUp && !BrowserProfiles.applicationSupport.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support"))
    }
}
