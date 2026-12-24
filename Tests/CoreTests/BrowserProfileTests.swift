import Foundation
import Testing
@testable import TubeCore

/// Where each browser keeps its profiles, over a made-up Application Support folder.
@Suite final class BrowserProfileTests {
    private let support = URL.temporaryDirectory.appending(path: "browser-profiles-\(UUID())", directoryHint: .isDirectory)
    deinit { try? FileManager.default.removeItem(at: support) }

    private func make(_ path: String, _ contents: String = "") throws {
        let url = support.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    @Test func chromeNamesItsProfilesAndKeepsCookiesInEitherPlace() throws {
        try make("Google/Chrome/Local State", #"{"profile":{"info_cache":{"Default":{"name":"Personal","user_name":"me@example.com"},"Profile 3":{"name":" Work ","user_name":""},"Guest Profile":{"name":""}}}}"#)
        try make("Google/Chrome/Default/Network/Cookies")
        try make("Google/Chrome/Profile 3/Cookies")
        try make("Google/Chrome/Profile 4/Preferences")      // never opened a site
        try make("Google/Chrome/System Profile/Cookies")     // not one Local State knows
        let found = BrowserProfiles.discover(in: support)
        #expect(found.map(\.label) == ["Chrome · Personal", "Chrome · Work"])
        #expect(found.map(\.address) == ["me@example.com", nil])
        #expect(found.first?.cookieDatabase()?.path.hasSuffix("Default/Network/Cookies") == true)
        #expect(found.last?.directory.lastPathComponent == "Profile 3" && found.last?.cookieDatabase()?.lastPathComponent == "Cookies")
    }

    @Test func theOthersGoByTheirFolders() throws {
        try make("Arc/User Data/Default/Network/Cookies")
        try make("BraveSoftware/Brave-Browser/Profile 1/Network/Cookies")
        try make("Microsoft Edge/Default/Cookies")
        try make("Vivaldi/Default/Network/Cookies")
        try make("Chromium/Default/Network/Cookies")
        let found = BrowserProfiles.discover(in: support)
        #expect(found.map(\.label) == ["Arc", "Brave · Profile 1", "Edge", "Vivaldi", "Chromium"])
        #expect(try BrowserProfiles.browser(for: #require(found.first).directory, in: support) == .arc)
        #expect(BrowserProfiles.browser(for: support.appending(path: "Google/ChromeCanary/Default"), in: support) == nil)
    }

    @Test func firefoxListsItsProfilesInAFile() throws {
        let elsewhere = support.appending(path: "Elsewhere/abc.dev")
        try make("Elsewhere/abc.dev/cookies.sqlite")
        try make("Firefox/Profiles/x1y2.default-release/cookies.sqlite")
        try make("Firefox/Profiles/empty.default/times.json")
        try make("Firefox/profiles.ini", """
        [General]
        StartWithLastProfile=1

        [Profile1]
        Name=default
        IsRelative=1
        Path=Profiles/empty.default

        [Profile0]
        Name=default-release
        IsRelative=1
        Path=Profiles/x1y2.default-release
        Default=1

        [Profile2]
        Name=Dev
        IsRelative=0
        Path=\(elsewhere.path)

        [Install4F96D1932A9F858E]
        Default=Profiles/x1y2.default-release
        """)
        let found = BrowserProfiles.discover(in: support, browsers: [.firefox])
        #expect(found.map(\.label) == ["Firefox", "Firefox · Dev"], "one without cookies is left out")
        #expect(found.last?.directory.standardizedFileURL == elsewhere.standardizedFileURL)
        try FileManager.default.removeItem(at: support.appending(path: "Firefox/profiles.ini"))
        #expect(BrowserProfiles.discover(in: support, browsers: [.firefox]).map(\.name) == ["default-release"], "without the file, the folder is read")
    }

    @Test func nothingInstalled() { #expect(BrowserProfiles.discover(in: support).isEmpty) }

    @Test func damagedFilesNameNobody() {
        #expect(BrowserProfiles.localState(Data("{".utf8)).isEmpty)
        #expect(BrowserProfiles.localState(Data(#"{"profile":[]}"#.utf8)).isEmpty)
        #expect(BrowserProfiles.profilesINI("[Profile0]\nPath=../../etc\n[Profile1]\nName=\n").isEmpty, "nothing outside the folder")
    }

    @Test func theHelperKnowsEachBrowser() {
        #expect(BrowserKind.helperReads.map(\.helperBrowser) == ["chrome", "chrome", "brave", "edge", "vivaldi", "chromium", "firefox"])
        #expect(BrowserKind.allCases.compactMap(\.helperKeyring) == ["Arc"], "the one keyring it can't guess")
    }
}

@Suite struct AccountIdentityTests {
    private func header(_ fields: [String: Any]) -> [String: Any] {
        ["actions": [["openPopupAction": ["popup": ["multiPageMenuRenderer": ["header": ["activeAccountHeaderRenderer": fields]]]]]]]
    }

    @Test func nameHandleAndTheLargestPicture() {
        let answer = header(["accountName": ["simpleText": " Sam "], "channelHandle": ["runs": [["text": "@sam"]]],
                             "accountPhoto": ["thumbnails": [["url": "//yt3.ggpht.com/small"], ["url": "https://yt3.ggpht.com/large"]]]])
        #expect(AccountIdentity.parse(answer) == AccountIdentity(name: "Sam", handle: "@sam", avatar: URL(string: "https://yt3.ggpht.com/large")))
    }

    @Test func aPictureOnlyOverHTTPS() {
        let answer = header(["accountName": ["simpleText": "A"], "accountPhoto": ["thumbnails": [["url": "http://x.invalid/a"]]]])
        #expect(AccountIdentity.parse(answer) == AccountIdentity(name: "A"))
    }

    @Test func nobodySignedIn() {
        #expect(AccountIdentity.parse(["responseContext": ["mainAppWebResponseContext": ["loggedOut": true]]]) == nil)
        #expect(AccountIdentity.parse(header(["accountName": ["simpleText": "  "]])) == nil)
    }
}
