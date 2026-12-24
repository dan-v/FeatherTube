import AppKit
import TubeCore

/// How a sign-in went, to paste into a report: versions, steps, times, error codes and cookies' names. What it's made of can't hold
/// anything else: texts written here or in the code (`StaticString`), numbers, and names from `expected`. Never a cookie's value, an
/// account, an address, or an error's own words, which may quote any of those.
@MainActor final class SignInReport {
    enum Step: String { case check = "ask YouTube whose session it is", save = "save the session" }

    /// Which cookies Google's page left for YouTube.
    struct Cookies: Equatable {
        /// What a signed-in browser has for YouTube.
        static let expected = ["SAPISID", "APISID", "__Secure-1PAPISID", "__Secure-3PAPISID", "SID", "__Secure-1PSID", "__Secure-3PSID", "HSID", "SSID", "LOGIN_INFO"]
        let count: Int, missing: [String]
        /// Without one of these no request can speak for an account.
        var canSign: Bool { !missing.contains("SAPISID") || !missing.contains("__Secure-3PAPISID") }

        init(_ jar: Data) {
            let usable = YouTubeCookie.parse(jar), names = Set(usable.map(\.name))
            count = usable.count
            missing = Self.expected.filter { !names.contains($0) }
        }
    }

    /// The steps of Google's page it went through.
    let places: [GooglePage.Place]
    private(set) var times: [(step: Step, seconds: Double)] = []
    private(set) var cookies: Cookies?
    private(set) var fault: String?

    init(_ places: [GooglePage.Place]) { self.places = places }

    func timed<Value>(_ step: Step, _ body: () async throws -> Value) async throws -> Value {
        let start = ContinuousClock.now
        defer { times.append((step, (ContinuousClock.now - start) / .seconds(1))) }
        return try await body()
    }
    func read(_ jar: Data) { cookies = Cookies(jar) }
    func failed(_ error: any Error) { fault = Self.describe(error) }

    var text: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = ["CFBundleShortVersionString", "CFBundleVersion"].compactMap { info[$0] as? String }.joined(separator: ", build ")
        var lines = [
            "\(AppFolders.name) sign-in",
            "App: \(version.isEmpty ? "development" : version)",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Google’s page: " + places.map(\.rawValue).joined(separator: ", "),
        ]
        if let cookies { lines.append("YouTube cookies: \(cookies.count), " + (cookies.missing.isEmpty ? "none missing" : "missing \(cookies.missing.joined(separator: ", "))")) }
        if !times.isEmpty { lines.append("Times: " + times.map { "\($0.step.rawValue) \(String(format: "%.1f", $0.seconds)) s" }.joined(separator: ", ")) }
        lines.append(fault.map { "Error: \($0)" } ?? (times.last?.step == .save ? "Worked" : "Not finished"))
        return lines.joined(separator: "\n") + "\n"
    }

    func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// An error by kind and number. Its message stays out.
    static func describe(_ error: any Error) -> String {
        switch error {
        case let error as HTTPFailure: return "HTTP \(error.status)"
        case is SessionRejected: return "YouTube says nobody is signed in"
        case let error as AppFailure where !error.causes.isEmpty:
            return error.causes.map { cause in "\(cause.what)" + (cause.code.map { " \($0)" } ?? "") }.joined(separator: ", ")
        default:
            let error = error as NSError
            let domain = [NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain].first { $0 == error.domain }
            return "\(domain ?? String(describing: type(of: error))) \(error.code)"
        }
    }
}
