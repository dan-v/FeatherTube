import AppKit
import Security
import TubeCore

/// How a sign-in went, to paste into a report: versions, steps, times, error codes and cookies' names. What it's made of can't hold
/// anything else: texts written here or in the code (`StaticString`), numbers, and names from `expected`. Never a cookie's value, a
/// key, an account, a profile's name, a path, or an error's own words, which may quote any of those.
struct SignInReport {
    enum Step: String {
        case copy = "copy the cookie file", key = "ask the Keychain", decode = "read the cookies", helper = "run the helper"
        case check = "ask YouTube whose session it is", save = "save the session"
    }

    /// Which cookies a reading came back with.
    struct Cookies: Equatable {
        /// What a signed-in browser has for YouTube.
        static let expected = ["SAPISID", "APISID", "__Secure-1PAPISID", "__Secure-3PAPISID", "SID", "__Secure-1PSID", "__Secure-3PSID", "HSID", "SSID", "LOGIN_INFO"]
        let found: Int, usable: Int, missing: [String]
        /// Without one of these no request can speak for an account.
        var canSign: Bool { !missing.contains("SAPISID") || !missing.contains("__Secure-3PAPISID") }

        init(_ jar: Data) {
            let usable = YouTubeCookie.parse(jar), names = Set(usable.map(\.name))
            found = jar.split(separator: UInt8(ascii: "\n")).count { $0.count { $0 == UInt8(ascii: "\t") } == 6 }
            self.usable = usable.count
            missing = Self.expected.filter { !names.contains($0) }
        }
    }

    /// One reader's go at it.
    @MainActor final class Reading {
        let reader: BrowserCookieReader.Way
        /// The steps of Google's page it went through.
        let places: [GooglePage.Place]
        private(set) var times: [(step: Step, seconds: Double)] = []
        private(set) var cookies: Cookies?
        private(set) var fault: String?
        var failedStep: Step? { fault == nil ? nil : times.last?.step }

        init(_ reader: BrowserCookieReader.Way, places: [GooglePage.Place] = []) { self.reader = reader; self.places = places }

        func timed<Value>(_ step: Step, _ body: () async throws -> Value) async throws -> Value {
            let start = ContinuousClock.now
            defer { times.append((step, (ContinuousClock.now - start) / .seconds(1))) }
            return try await body()
        }
        func read(_ jar: Data) { cookies = Cookies(jar) }
        func failed(_ error: any Error) { fault = SignInReport.describe(error) }

        fileprivate var lines: [String] {
            var lines = ["\(reader.rawValue): " + (failedStep.map { "failed at “\($0.rawValue)”" } ?? (fault != nil ? "failed" : cookies == nil && times.isEmpty ? "not finished" : "worked"))]
            if !places.isEmpty { lines.append("  Google’s page: " + places.map(\.rawValue).joined(separator: ", ")) }
            if let fault { lines.append("  Error: \(fault)") }
            if let cookies {
                lines.append("  YouTube cookies: \(cookies.found) found, \(cookies.usable) usable, " + (cookies.missing.isEmpty ? "none missing" : "missing \(cookies.missing.joined(separator: ", "))"))
            }
            if !times.isEmpty { lines.append("  Times: " + times.map { "\($0.step.rawValue) \(String(format: "%.1f", $0.seconds)) s" }.joined(separator: ", ")) }
            return lines
        }
    }

    /// Nil for a sign-in on Google's page in the app.
    var browser: BrowserKind?, browserVersion: String?
    var readings: [Reading] = []

    @MainActor var text: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = ["CFBundleShortVersionString", "CFBundleVersion"].compactMap { info[$0] as? String }.joined(separator: ", build ")
        return ([
            "\(AppFolders.name) sign-in",
            "App: \(version.isEmpty ? "development" : version)\(Self.signedAdHoc ? ", signed ad hoc" : "")",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)"
        ] + (browser.map { ["Browser: \($0.name) \(browserVersion ?? "(version unknown)")"] } ?? []) + readings.flatMap(\.lines)).joined(separator: "\n") + "\n"
    }

    @MainActor func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// An error by kind and number. Its message stays out.
    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as BrowserKeyFailure: return error.status.map { "Keychain, OSStatus \($0)" } ?? "Keychain, asked by the helper"
        case let error as HTTPFailure: return "HTTP \(error.status)"
        case is SessionRejected: return "YouTube says nobody is signed in"
        case BrowserCookies.Failure.wrongKey: return "the key doesn’t open the cookies"
        case BrowserCookies.Failure.unreadable: return "the cookie file isn’t in a known form"
        case let error as AppFailure where !error.causes.isEmpty:
            return error.causes.map { cause in "\(cause.what)" + (cause.code.map { " \($0)" } ?? "") }.joined(separator: ", ")
        default:
            let error = error as NSError
            let domain = [NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain].first { $0 == error.domain }
            return "\(domain ?? String(describing: type(of: error))) \(error.code)"
        }
    }

    /// Signed with no identity, as a build without a developer certificate is. The Keychain then knows the app by this very build:
    /// Always Allow lasts until the next one.
    static let signedAdHoc: Bool = {
        var code: SecCode?, still: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, [], &info) == errSecSuccess,
              let flags = (info as? [CFString: Any])?[kSecCodeInfoFlags] as? UInt32 else { return true }
        return SecCodeSignatureFlags(rawValue: flags).contains(.adhoc)
    }()
}

/// Reads one picked profile one way, a step at a time, and asks YouTube whose session it is. Nothing is saved.
struct SessionReading {
    var password: @Sendable (BrowserKind) throws -> String = BrowserCookieReader.password
    var helper: @MainActor (BrowserCopy) async throws -> Data = { copy in
        try await Resolver().run(["--flat-playlist", "--playlist-end", "1", "--skip-download", "--print", "%(id)s", "--",
                                  "https://www.youtube.com/feed/subscriptions"], browserCopy: copy)
    }
    var identity: @MainActor (Data) async throws -> AccountIdentity = { try await YouTubeAccount.identity(cookies: $0) }

    @MainActor func callAsFunction(_ profile: BrowserProfile, _ notes: SignInReport.Reading) async throws -> SignInFlow.Session {
        let folder = profile.directory, browser = profile.browser
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let cookies: Data
        if browser == .safari {
            cookies = try await notes.timed(.decode) { try await Task.detached { try BrowserCookieReader.jar(from: folder, browser: browser) }.value }
        } else {
            let copy = try await notes.timed(.copy) { try await Task.detached(priority: .userInitiated) { try BrowserCookieSnapshot.make(from: folder, browser: browser) }.value }
            defer { try? FileManager.default.removeItem(at: copy) }
            switch notes.reader {
            case .app, .window:
                let password = password
                let key = browser.isChromium ? try await notes.timed(.key) { try await Task.detached(priority: .userInitiated) { try password(browser) }.value } : ""
                cookies = try await notes.timed(.decode) { try await Task.detached(priority: .userInitiated) { try BrowserCookieReader.jar(inCopy: copy, browser: browser, password: key) }.value }
            case .helper:
                cookies = try await notes.timed(.helper) { try await helper(BrowserCopy(folder: copy, browser: browser)) }
            }
        }
        notes.read(cookies)
        return SignInFlow.Session(cookies: cookies, identity: try await notes.timed(.check) { try await identity(cookies) }, reader: notes.reader)
    }

    /// The real ways, or over made-up browsers ones that ask macOS and YouTube nothing: the first can't read, the second is refused.
    static var current: SessionReading {
        #if DEBUG || DEV_HARNESS
        if AppFolders.browsersAreMadeUp {
            return SessionReading(password: { _ in Thread.sleep(forTimeInterval: 2); return "" },
                                  helper: { copy in
                                      try await Task.sleep(for: .seconds(4))
                                      if copy.browser.isChromium { throw BrowserKeyFailure(status: nil) } else { throw AppFailure(message: "Made up", causes: [.init(what: "helper exit", code: 1)]) }
                                  }, identity: { _ in throw SessionRejected() })
        }
        #endif
        return SessionReading()
    }
}
