import AppKit
import Observation
import os
import TubeCore

/// A browser profile to sign in from, and whether it's signed in to YouTube; nil when its files wouldn't tell.
struct SignInChoice: Hashable {
    let profile: BrowserProfile, signedIn: Bool?
}

/// Signing in, one step at a time: on Google's page in the app's own window, or with a browser that's already signed in.
/// Browsers are only looked at when asked for, since macOS keeps their files from other apps and says so each time one tries.
/// Looking reads cookie names only. A profile's cookies are read once it's picked, and kept only when YouTube has said whose they are.
@MainActor @Observable
final class SignInFlow {
    enum Step: Equatable {
        case idle, start
        /// Google's page is showing (`google`).
        case onGoogle
        /// It's done there: YouTube is asked whose session it is.
        case checking
        case looking
        /// Never empty; the one Return takes is `chosen`.
        case choose([SignInChoice])
        /// YouTube was opened in this profile to sign in there, and it's read as soon as that's done.
        case waiting(BrowserProfile)
        /// `again`: the app's own reader couldn't, and the helper is trying, which may bring a second question from macOS.
        case reading(BrowserProfile, again: Bool)
        /// There are browsers here, and macOS keeps all of them from the app.
        case blocked([BrowserKind])
        case noBrowser
        /// Nil: on Google's page.
        case failed(Failure, BrowserProfile?)
    }
    enum Failure: Equatable {
        /// macOS wasn't let to hand over the key to the browser's cookies.
        case refused
        /// The browser has no sign-in to YouTube left, or has one that YouTube turned down.
        case signedOut, rejected
        case offline
        /// YouTube answered, with an error or something unknown.
        case unanswered
        case unreadable, notSaved(String)
    }
    struct Session { let cookies: Data, identity: AccountIdentity, reader: BrowserCookieReader.Way }
    struct Browsers { var choices: [SignInChoice], blocked: [BrowserKind] = [] }

    /// What the steps ask of the Mac, of YouTube and of the app.
    struct Ways {
        var google: @MainActor () -> GooglePage = { GooglePage() }
        var identity: @MainActor (Data) async throws -> AccountIdentity
        /// Every profile, the signed-in ones first; this folder's ahead of the rest.
        var find: @MainActor (_ first: URL?) async -> Browsers
        var remembered: @MainActor () -> URL? = { nil }
        var read: @MainActor (BrowserProfile, SignInReport.Reading) async throws -> Session
        /// The profile it's from; nil from Google's page.
        var save: @MainActor (Session, BrowserProfile?) throws -> Void
        var openYouTube: @MainActor (BrowserProfile) -> Void = { _ in }
        var browserVersion: @MainActor (BrowserKind) -> String? = { _ in nil }
        /// Between two looks for a sign-in that's just been made.
        var pause: @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }
    }

    private(set) var step = Step.idle
    /// The session YouTube stopped taking: the first step says so, and its browser profile comes first.
    private(set) var expired = false
    private(set) var chosen = 0
    /// Google's page, only while it shows.
    private(set) var google: GooglePage?
    /// The last list, to go back to from a failure, and the browsers missing from it because macOS keeps them.
    private(set) var found: [SignInChoice] = []
    private(set) var blocked: [BrowserKind] = []
    /// How the last one went, for Copy Details. Kept until the app quits.
    private(set) var report: SignInReport?
    @ObservationIgnored private let ways: Ways
    @ObservationIgnored private var work: Task<Void, Never>?
    private static let log = Logger(subsystem: "personal.FeatherTube", category: "SignIn")

    init(_ ways: Ways) { self.ways = ways }

    var isBusy: Bool { switch step { case .onGoogle, .checking, .looking, .waiting, .reading: true; default: false } }
    var others: [SignInChoice] { if case .failed(_, let profile?) = step { found.filter { $0.profile != profile } } else { [] } }

    func begin(expired: Bool = false) {
        guard !isBusy else { return }
        self.expired = expired
        back()
    }

    /// To the first step, from any other.
    func back() { stop(); step = .start }
    func dismiss() { stop(); step = .idle; expired = false; found = []; blocked = [] }
    private func stop() {
        work?.cancel(); work = nil
        google?.close(); google = nil
    }

    // MARK: On Google's page

    func signInWithGoogle() {
        stop()
        report = nil
        let page = ways.google()
        page.ended = { [weak self] in self?.googleEnded($0, page.places) }
        google = page
        step = .onGoogle
        page.open()
    }

    private func googleEnded(_ end: GooglePage.End, _ places: [GooglePage.Place]) {
        stop()
        let notes = SignInReport.Reading(.window, places: places)
        func failed(_ error: any Error, _ failure: Failure) {
            notes.failed(error)
            Self.log.error("Window: \(SignInReport.describe(error), privacy: .public)")
            step = .failed(failure, nil)
        }
        report = SignInReport(readings: [notes])
        switch end {
        case .failed(let error): failed(error, FailureMessage.isConnectionFailure(error) ? .offline : .unanswered)
        case .notSignedIn: failed(SessionRejected(), .signedOut)
        case .signedIn(let cookies):
            step = .checking
            notes.read(cookies)
            start { [self] in
                let identity: AccountIdentity
                do { identity = try await notes.timed(.check) { try await ways.identity(cookies) } } catch {
                    if !Task.isCancelled { failed(error, Self.failure(error, notes)) }
                    return
                }
                guard !Task.isCancelled else { return }
                do { try await finish(.init(cookies: cookies, identity: identity, reader: .window), nil, notes) } catch { failed(error, .notSaved(error.localizedDescription)) }
            }
        }
    }

    /// What Copy Details has while Google's page is still showing: how far it got.
    func reportOnGoogle() -> SignInReport? { google.map { SignInReport(readings: [.init(.window, places: $0.places)]) } }

    private func finish(_ session: Session, _ profile: BrowserProfile?, _ notes: SignInReport.Reading) async throws {
        try await notes.timed(.save) { try ways.save(session, profile) }
        step = .idle; expired = false; found = []; blocked = []
    }

    // MARK: With a browser

    func useBrowser() {
        stop()
        step = .looking
        start { [self] in
            let browsers = await ways.find(expired ? ways.remembered() : nil)
            if !Task.isCancelled { show(browsers) }
        }
    }

    private func show(_ browsers: Browsers) {
        found = browsers.choices; blocked = browsers.blocked; chosen = 0
        step = !found.isEmpty ? .choose(found) : blocked.isEmpty ? .noBrowser : .blocked(blocked)
    }

    /// One that's signed in is read; one that isn't has YouTube opened in it first.
    func pick(_ choice: SignInChoice) {
        if choice.signedIn == false { signIn(in: choice.profile) } else { read(choice.profile) }
    }

    func signIn(in profile: BrowserProfile) {
        ways.openYouTube(profile)
        step = .waiting(profile)
        start { [self] in
            // A browser can take half a minute to write down that you signed in.
            while true {
                do { try await ways.pause() } catch { return }
                let browsers = await ways.find(nil)
                guard !Task.isCancelled else { return }
                if browsers.choices.contains(where: { $0.profile.directory == profile.directory && $0.signedIn == true }) { read(profile); return }
            }
        }
    }

    /// Reads this profile, and it's signed in: picking it was the answer. What the app's own reader can't read, the helper tries once.
    func read(_ profile: BrowserProfile) {
        let readers = BrowserCookieReader.ways(profile.browser)
        step = .reading(profile, again: false)
        report = nil
        start { [self] in
            var report = SignInReport(browser: profile.browser, browserVersion: ways.browserVersion(profile.browser)), failures: [Failure] = []
            defer { if !Task.isCancelled { self.report = report } }
            for reader in readers {
                let notes = SignInReport.Reading(reader)
                report.readings.append(notes)
                if reader != readers.first { step = .reading(profile, again: true) }
                let session: Session
                do { session = try await ways.read(profile, notes) } catch {
                    guard !Task.isCancelled else { return }
                    notes.failed(error)
                    Self.log.error("\(profile.browser.rawValue, privacy: .public), \(reader.rawValue, privacy: .public): \(SignInReport.describe(error), privacy: .public)")
                    failures.append(Self.failure(error, notes))
                    // Asking again after a no, or with no connection, gets the same answer.
                    if [.refused, .offline].contains(failures.last) { break } else { continue }
                }
                guard !Task.isCancelled else { return }
                do { try await finish(session, profile, notes) } catch {
                    notes.failed(error)
                    step = .failed(.notSaved(error.localizedDescription), profile)
                }
                return
            }
            step = .failed(Self.told(failures), profile)
        }
    }

    /// The one to say, of what each reader ran into: what YouTube answered says more than what the helper then couldn't do.
    private static func told(_ failures: [Failure]) -> Failure {
        if failures.last == .offline { return .offline }
        return failures.first { [.signedOut, .rejected, .unanswered].contains($0) } ?? failures.last ?? .unreadable
    }

    func pickChosen() { if case .choose(let choices) = step, choices.indices.contains(chosen) { pick(choices[chosen]) } }

    /// The arrows and Tab. False at either end.
    @discardableResult
    func move(by offset: Int) -> Bool {
        guard case .choose(let choices) = step, choices.indices.contains(chosen + offset) else { return false }
        chosen += offset
        return true
    }

    func chooseAnother() { if !others.isEmpty { show(Browsers(choices: found, blocked: blocked)) } }

    /// The same way again: Google's page, or the profile, which is signed in to first if it no longer is.
    func tryAgain() {
        guard case .failed(let failure, let profile) = step else { return }
        guard let profile else { signInWithGoogle(); return }
        if failure == .signedOut { signIn(in: profile) } else { read(profile) }
    }

    /// Back in the app, perhaps from signing in somewhere or from System Settings: the browsers are looked at again, staying on the same row.
    func cameBack() {
        var row: SignInChoice?
        switch step {
        case .choose(let before): row = before[chosen]
        case .blocked: break
        default: return
        }
        start { [self] in
            let browsers = await ways.find(expired ? ways.remembered() : nil), before = step
            guard !Task.isCancelled, browsers.choices != found || browsers.blocked != blocked else { return }
            switch before { case .choose, .blocked: show(browsers); default: return }
            chosen = found.firstIndex { $0.profile.directory == row?.profile.directory } ?? 0
        }
    }

    private func start(_ body: @escaping @MainActor () async -> Void) {
        work?.cancel()
        work = Task { await body() }
    }

    static func failure(_ error: any Error, _ notes: SignInReport.Reading) -> Failure {
        if let key = error as? BrowserKeyFailure { return key.refused ? .refused : .unreadable }
        if FailureMessage.isConnectionFailure(error) { return .offline }
        guard let cookies = notes.cookies else { return .unreadable }
        if !cookies.canSign { return .signedOut }
        return error is SessionRejected || [401, 403].contains((error as? HTTPFailure)?.status) ? .rejected : .unanswered
    }
}

/// The browsers on this Mac, as signing in needs them.
enum SignInBrowsers {
    /// Every profile, and whether it's signed in to YouTube by its cookies' names alone (no values, no Keychain): `first`'s, then the
    /// signed-in ones, the ones that can't be told and the rest, each most recently used first.
    nonisolated static func look(in applicationSupport: URL = BrowserProfiles.applicationSupport, browsers: [BrowserKind] = BrowserKind.helperReads,
                                 first: URL? = nil) -> SignInFlow.Browsers {
        let first = first?.standardizedFileURL
        let rows = BrowserProfiles.discover(in: applicationSupport, browsers: browsers).map { profile in
            let signedIn = profile.browser == .safari ? BrowserCookieReader.hasSafariSession(profile.directory) : BrowserCookieSnapshot.hasYouTubeSession(profile.directory, browser: profile.browser)
            let used = profile.cookieDatabase().flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date } ?? .distantPast
            let rank = profile.directory.standardizedFileURL == first ? 0 : signedIn == true ? 1 : signedIn == nil ? 2 : 3
            return (choice: SignInChoice(profile: profile, signedIn: signedIn), rank: rank, used: used)
        }
        return .init(choices: rows.sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.used > $1.used }.map(\.choice),
                     blocked: BrowserProfiles.blocked(in: applicationSupport, browsers: browsers))
    }

    /// Opens YouTube in this very profile. Handed to the browser by a second copy of it, which passes it on to the one that's running.
    @MainActor static func openYouTube(in profile: BrowserProfile) {
        guard let application = application(profile.browser), let url = URL(string: "https://www.youtube.com") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        guard let arguments = arguments(profile, opening: url) else { NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration); return }
        configuration.createsNewApplicationInstance = true
        configuration.arguments = arguments
        NSWorkspace.shared.openApplication(at: application, configuration: configuration)
    }
    /// Nil for a browser that can't be told which profile to use.
    static func arguments(_ profile: BrowserProfile, opening url: URL) -> [String]? {
        switch profile.browser {
        case .arc, .safari: nil
        case .firefox: ["--profile", profile.directory.path, url.absoluteString]
        default: ["--profile-directory=\(profile.directory.lastPathComponent)", url.absoluteString]
        }
    }
    /// Where macOS lists what it kept from the app, with a switch for each browser.
    @MainActor static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") { NSWorkspace.shared.open(url) }
    }
    @MainActor static func icon(_ browser: BrowserKind) -> NSImage? { application(browser).map { NSWorkspace.shared.icon(forFile: $0.path) } }
    @MainActor static func version(_ browser: BrowserKind) -> String? {
        application(browser).flatMap(Bundle.init(url:))?.infoDictionary?["CFBundleShortVersionString"] as? String
    }
    @MainActor private static func application(_ browser: BrowserKind) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) }
}
