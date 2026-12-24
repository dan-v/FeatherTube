import Foundation
import Security
import TubeCore

/// A browser profile's YouTube cookies read by the app itself, with no helper: the files and the Keychain here, what's in them in
/// `TubeCore.BrowserCookies`.
enum BrowserCookieReader {
    /// Where the cookies come from: Google's page in the app's own window, or a browser's files, read by the app here or by yt-dlp's
    /// `--cookies-from-browser`. A browser's are tried in that order, and the session is refreshed by the one that worked
    /// (`PremiumSession.reader`), whose question at the Keychain has been answered.
    enum Way: String { case window = "The sign-in window", app = "The app’s own reader", helper = "The helper" }
    static func ways(_ browser: BrowserKind) -> [Way] { BrowserKind.helperReads.contains(browser) ? [.app, .helper] : [.app] }


    /// The profile's YouTube cookies, as the session file's text. Waits on the browser's commits, and on a person at the
    /// Keychain's question: off the main actor.
    static func jar(from profile: URL, browser: BrowserKind) throws -> Data {
        if browser == .safari { return BrowserCookies.jar(try BrowserCookies.safari(try safariFile(profile))) }
        // The same private copy the helper reads: YouTube's rows only, whatever the browser hasn't written back yet included.
        let copy = try BrowserCookieSnapshot.make(from: profile, browser: browser)
        defer { try? FileManager.default.removeItem(at: copy) }
        return try jar(inCopy: copy, browser: browser, password: browser.isChromium ? try password(of: browser) : "")
    }

    /// From a copy `BrowserCookieSnapshot` made.
    static func jar(inCopy copy: URL, browser: BrowserKind, password: String) throws -> Data {
        let database = try Data(contentsOf: copy.appendingPathComponent(browser.isChromium ? "Cookies" : "cookies.sqlite"))
        return BrowserCookies.jar(browser.isChromium ? try BrowserCookies.chromium(database, password: password) : try BrowserCookies.firefox(database))
    }

    /// Whether Safari is signed in to YouTube, by its cookies' names. Nil without Full Disk Access.
    static func hasSafariSession(_ profile: URL) -> Bool? {
        guard let file = try? safariFile(profile), let cookies = try? BrowserCookies.safari(file) else { return nil }
        return cookies.contains { ["SAPISID", "__Secure-3PAPISID"].contains($0.name) }
    }

    private static func safariFile(_ folder: URL) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(BrowserKind.safari.cookieFiles[0])) }

    static func password(of browser: BrowserKind) throws -> String {
        var item: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: browser.safeStorage + " Safe Storage",
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ] as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, let password = String(data: data, encoding: .utf8) else { throw BrowserKeyFailure(status: status) }
        return password
    }
}

/// The Keychain didn't hand over the key to a browser's cookies.
struct BrowserKeyFailure: LocalizedError {
    /// Its answer; nil when the helper asked, which doesn't say.
    let status: OSStatus?
    /// Its question was declined, or there was no one to answer it: not that there's no such key.
    var refused: Bool { status.map { [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed].contains($0) } ?? true }
    var errorDescription: String? { "The Keychain didn’t give the key to the browser’s cookies." }
    /// The helper's words for it. It goes on without the key, and then fails for want of an account.
    static func isSaid(in output: String) -> Bool { output.contains("find-generic-password failed") || output.contains("cookies: no key found") }
}
