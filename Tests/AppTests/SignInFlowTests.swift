import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Signing in, over made-up browser folders. No browser's own files are opened, and nothing is saved.
@MainActor @Suite final class SignInFlowTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "sign-in-\(UUID())")
    var saved: [String] = [], opened: [BrowserKind] = [], installed: BrowserKind? = .brave, remembered: URL?, pauses = 0
    var answer: @MainActor (BrowserProfile, SignInReport.Reading) async throws -> SignInFlow.Session = SignInFlowTests.signedIn
    static let signedIn: @MainActor (BrowserProfile, SignInReport.Reading) async throws -> SignInFlow.Session = { .init(cookies: Data(), identity: AccountIdentity(name: $0.name), reader: $1.reader) }
    var saving: () throws -> Void = {}
    var flow: SignInFlow!
    init() { flow = SignInFlow(.init(
        find: { [folder] first in SignInBrowsers.profiles(in: folder, browsers: BrowserKind.helperReads, first: first) },
        remembered: { [unowned self] in remembered },
        read: { [unowned self] in try await answer($0, $1) },
        save: { [unowned self] session, profile in try saving(); saved.append(profile.label) },
        browserToOpen: { [unowned self] in installed }, openYouTube: { [unowned self] in opened.append($0) },
        pause: { [unowned self] in pauses += 1; try await Task.sleep(for: .milliseconds(5)) })) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A profile signed in to YouTube or not, last used this many hours ago.
    @discardableResult
    func add(_ path: String, signedIn: Bool = true, hoursAgo: Double = 0) throws -> URL {
        let file = folder.appending(path: path), chromium = file.lastPathComponent == "Cookies"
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
    var shown: [String]? { if case .choose(let profiles) = flow.step { profiles.map(\.label) } else { nil } }
    func begin(expired: Bool = false) async { flow.begin(expired: expired); await until({ self.flow.step != .looking }) }

    @Test func thePickedBrowserSignsInWithNoSecondQuestion() async throws {
        try several()
        await begin()
        #expect(shown == ["Brave", "Chrome", "Firefox · home"], "last used first, and only the ones signed in")
        #expect(flow.move(by: 1) && flow.chosen == 1 && flow.move(by: 1) && !flow.move(by: 1) && flow.move(by: -1))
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

    @Test func withNoneItOpensABrowserAndNoticesWhenYouComeBack() async throws {
        try add("BraveSoftware/Brave-Browser/Default/Cookies", signedIn: false)
        await begin()
        #expect(flow.step == .noneFound(open: .brave))
        flow.openYouTube()
        #expect(opened == [.brave])
        flow.cameBack()
        // The browser hasn't written it down yet.
        await until({ self.pauses > 1 })
        #expect(flow.lookingAgain && flow.step == .noneFound(open: .brave))
        try add("Google/Chrome/Default/Cookies")
        await until({ self.shown != nil })
        #expect(shown == ["Chrome"] && !flow.lookingAgain && saved.isEmpty)
    }

    @Test func aBrowserSignedInMeanwhileJoinsTheList() async throws {
        try several()
        await begin()
        flow.move(by: 1)
        try add("Arc/User Data/Default/Cookies", hoursAgo: 0)
        flow.cameBack()
        await until({ self.shown?.count == 4 })
        #expect(shown == ["Arc", "Brave", "Chrome", "Firefox · home"] && flow.chosen == 2, "still on Chrome")
    }

    @Test func lookingAgainEndsByItselfAndWhenDismissed() async {
        installed = nil
        await begin()
        #expect(flow.step == .noneFound(open: nil))
        flow.openYouTube()
        #expect(opened.isEmpty)
        flow.cameBack()
        await until({ !self.flow.lookingAgain })
        #expect(pauses == 20 && flow.step == .noneFound(open: nil))
        flow.cameBack(); flow.dismiss()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(flow.step == .idle && !flow.lookingAgain)
        flow.cameBack()
        #expect(flow.step == .idle, "nothing's showing")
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
            guard case .failed(failure, let profile) = flow.step else { Issue.record("\(flow.step)"); continue }
            #expect(flow.report?.readings.count == readers, "\(error)")
            #expect(profile.browser == .brave && flow.others.map(\.browser) == [.chrome, .firefox])
            #expect(!SignInText.failure(failure, profile).detail.contains("odd"))
            flow.chooseAnother()
            #expect(shown?.count == 3)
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
            flow.pick(profile)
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

    @Test func itOpensTheDefaultBrowserIfThatCanBeRead() {
        #expect(SignInBrowsers.toOpen(default: "org.mozilla.firefox") { $0 == .chrome } == .firefox)
        #expect(SignInBrowsers.toOpen(default: "com.apple.Safari") { $0 == .edge || $0 == .firefox } == .edge)
        #expect(SignInBrowsers.toOpen(default: "com.apple.Safari") { _ in false } == nil)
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
