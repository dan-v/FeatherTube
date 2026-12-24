import AppKit
import Observation
import os
import TubeCore

/// Signing in, one step at a time: the browser profiles on this Mac that are signed in to YouTube, then the one that's picked.
/// Finding them reads cookie names only. A profile's cookies are read once it's picked, and kept only when YouTube has said whose
/// they are.
@MainActor @Observable
final class SignInFlow {
    enum Step: Equatable {
        case idle, looking
        /// Never empty; the one Return takes is `chosen`.
        case choose([BrowserProfile])
        /// `again`: the app's own reader couldn't, and the helper is trying, which may bring a second question from macOS.
        case reading(BrowserProfile, again: Bool)
        /// No browser here is signed in to YouTube. The one to do it in, or nil with none installed that can be read.
        case noneFound(open: BrowserKind?)
        case failed(Failure, BrowserProfile)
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

    /// What the steps ask of the Mac, of YouTube and of the app.
    struct Ways {
        /// The signed-in profiles, best first; this folder's ahead of the rest.
        var find: @MainActor (_ first: URL?) async -> [BrowserProfile]
        var remembered: @MainActor () -> URL? = { nil }
        var read: @MainActor (BrowserProfile, SignInReport.Reading) async throws -> Session
        var save: @MainActor (Session, BrowserProfile) throws -> Void
        var browserToOpen: @MainActor () -> BrowserKind? = { nil }
        var openYouTube: @MainActor (BrowserKind) -> Void = { _ in }
        var browserVersion: @MainActor (BrowserKind) -> String? = { _ in nil }
        /// Between two looks for a sign-in that's just been made.
        var pause: @MainActor () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }
    }

    private(set) var step = Step.idle
    /// The session YouTube stopped taking: the sheet says so, and its browser profile comes first.
    private(set) var expired = false
    private(set) var chosen = 0
    /// Looking again behind `noneFound`, after coming back from a browser.
    private(set) var lookingAgain = false
    /// The last list, to go back to from a failure.
    private(set) var found: [BrowserProfile] = []
    /// How the last one went, for Copy Details. Kept until the app quits.
    private(set) var report: SignInReport?
    @ObservationIgnored private let ways: Ways
    @ObservationIgnored private var work: Task<Void, Never>?
    private static let log = Logger(subsystem: "personal.FeatherTube", category: "SignIn")

    init(_ ways: Ways) { self.ways = ways }

    var isBusy: Bool { switch step { case .looking, .reading: true; default: false } }
    var isReading: Bool { if case .reading = step { true } else { false } }
    var others: [BrowserProfile] { if case .failed(_, let profile) = step { found.filter { $0 != profile } } else { [] } }

    func begin(expired: Bool = false) {
        guard !isBusy else { return }
        self.expired = expired
        found = []; lookingAgain = false
        step = .looking
        start { [self] in
            let profiles = await ways.find(expired ? ways.remembered() : nil)
            guard !Task.isCancelled else { return }
            if profiles.isEmpty { step = .noneFound(open: ways.browserToOpen()) } else { show(profiles) }
        }
    }

    /// Reads this profile, and it's signed in: picking it was the answer. What the app's own reader can't read, the helper tries once.
    func pick(_ profile: BrowserProfile) {
        let readers = BrowserCookieReader.Way.allCases.filter { $0 == .app || BrowserKind.helperReads.contains(profile.browser) }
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
                do {
                    try await notes.timed(.save) { try ways.save(session, profile) }
                    step = .idle; expired = false; found = []
                } catch {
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

    func pickChosen() { if case .choose(let profiles) = step, profiles.indices.contains(chosen) { pick(profiles[chosen]) } }

    /// The arrows and Tab. False at either end.
    @discardableResult
    func move(by offset: Int) -> Bool {
        guard case .choose(let profiles) = step, profiles.indices.contains(chosen + offset) else { return false }
        chosen += offset
        return true
    }

    func chooseAnother() { if !others.isEmpty { show(found) } }

    func openYouTube() { if case .noneFound(let browser?) = step { ways.openYouTube(browser) } }

    /// Back in the app, perhaps from signing in somewhere: the list is looked up again, staying on the same row.
    /// With nothing found before, a browser can take half a minute to write down that you signed in, so it looks for longer than that.
    func cameBack() {
        if case .choose(let before) = step {
            start { [self] in
                let profiles = await ways.find(expired ? ways.remembered() : nil)
                guard !Task.isCancelled, case .choose = step, !profiles.isEmpty, Set(profiles) != Set(before) else { return }
                let row = before[chosen]
                show(profiles); chosen = profiles.firstIndex(of: row) ?? 0
            }
        }
        guard case .noneFound = step else { return }
        lookingAgain = true
        start { [self] in
            for _ in 0..<20 {
                let profiles = await ways.find(expired ? ways.remembered() : nil)
                guard !Task.isCancelled else { return }
                if !profiles.isEmpty { show(profiles); return }
                step = .noneFound(open: ways.browserToOpen())
                do { try await ways.pause() } catch { return }
            }
            lookingAgain = false
        }
    }

    func dismiss() {
        work?.cancel(); work = nil
        step = .idle; expired = false; lookingAgain = false; found = []
    }

    private func show(_ profiles: [BrowserProfile]) {
        found = profiles; chosen = 0; lookingAgain = false
        step = .choose(profiles)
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
    /// The profiles signed in to YouTube, by cookie names alone (no values, no Keychain): `first`'s, then the most recently used.
    nonisolated static func profiles(in applicationSupport: URL = BrowserProfiles.applicationSupport, browsers: [BrowserKind] = BrowserCookieReader.browsers,
                                     first: URL? = nil) -> [BrowserProfile] {
        func used(_ profile: BrowserProfile) -> Date {
            let file = profile.cookieDatabase().flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
            return file ?? .distantPast
        }
        let first = first?.standardizedFileURL
        return BrowserProfiles.discover(in: applicationSupport, browsers: browsers).filter {
            $0.browser == .safari ? BrowserCookieReader.hasSafariSession($0.directory) : BrowserCookieSnapshot.hasYouTubeSession($0.directory, browser: $0.browser)
        }.map { ($0, used($0)) }.sorted { a, b in
            let (aFirst, bFirst) = (a.0.directory.standardizedFileURL == first, b.0.directory.standardizedFileURL == first)
            return aFirst != bFirst ? aFirst : a.1 > b.1
        }.map(\.0)
    }

    /// Where to sign in to YouTube: the default browser if its sign-in can be read, or one that's installed and can.
    static func toOpen(default bundleID: String?, isInstalled: (BrowserKind) -> Bool) -> BrowserKind? {
        BrowserKind.helperReads.first { $0.bundleID == bundleID } ?? BrowserKind.helperReads.first(where: isInstalled)
    }
    @MainActor static func toOpen() -> BrowserKind? {
        let standard = URL(string: "https://www.youtube.com").flatMap(NSWorkspace.shared.urlForApplication(toOpen:)).flatMap(Bundle.init(url:))
        return toOpen(default: standard?.bundleIdentifier) { application($0) != nil }
    }
    @MainActor static func openYouTube(in browser: BrowserKind) {
        guard let application = application(browser), let url = URL(string: "https://www.youtube.com") else { return }
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
    }
    @MainActor static func icon(_ browser: BrowserKind) -> NSImage? { application(browser).map { NSWorkspace.shared.icon(forFile: $0.path) } }
    @MainActor static func version(_ browser: BrowserKind) -> String? {
        application(browser).flatMap(Bundle.init(url:))?.infoDictionary?["CFBundleShortVersionString"] as? String
    }
    @MainActor private static func application(_ browser: BrowserKind) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) }
}
