import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The private copy of a browser's YouTube cookies, from databases made here. No browser's profile is read.
@Suite struct BrowserSnapshotTests {
    let profile = TestMedia.folder.appending(path: "profile-\(UUID())", directoryHint: .isDirectory)
    let copies = TestMedia.folder.appending(path: "copies-\(UUID())", directoryHint: .isDirectory)

    var chromeFile: URL { profile.appending(path: "Network/Cookies") }
    /// Chrome's: YouTube's cookies among other sites', and a table that isn't cookies.
    func chrome() throws -> Database {
        let db = try Database(chromeFile)
        db.run("CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB, expires_utc INTEGER)")
        db.run("CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT); INSERT INTO meta VALUES ('version', '24')")
        for host in [".youtube.com", "www.youtube.com", ".YouTube.COM", "studio.youtube.com", "notyoutube.com", ".youtube.com.evil.invalid", "youtube.co", ".google.com"] {
            db.run("INSERT INTO cookies VALUES ('\(host)', 'n', X'00FF10', 13000000000000000)")
        }
        db.run("CREATE TABLE logins(secret TEXT); INSERT INTO logins VALUES ('unrelated-secret-marker')")
        return db
    }
    func copy(_ browser: BrowserKind = .chrome) throws -> URL { try BrowserCookieSnapshot.make(from: profile, browser: browser, in: copies) }
    func copiesLeft() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: copies.path))?.count ?? 0 }
    /// It fails, says `words`, and leaves no copy behind.
    func expectFailure(_ words: String, browser: BrowserKind = .chrome, sourceLocation: SourceLocation = #_sourceLocation) {
        let before = copiesLeft()
        #expect(sourceLocation: sourceLocation) { try copy(browser) } throws: { ($0 as? AppFailure)?.message.contains(words) == true }
        #expect(copiesLeft() == before, sourceLocation: sourceLocation)
    }
    func contains(_ file: URL, _ text: String) throws -> Bool { try Data(contentsOf: file).range(of: Data(text.utf8)) != nil }

    @Test func onlyYouTubesCookiesAreCopied() throws {
        _ = try chrome()
        let snapshot = try copy()
        let file = snapshot.appending(path: "Cookies"), copied = try Database(file)
        #expect(try copied.rows("SELECT host_key FROM cookies ORDER BY rowid") == [".youtube.com", "www.youtube.com", ".YouTube.COM", "studio.youtube.com"])
        #expect(try copied.rows("SELECT hex(encrypted_value) FROM cookies LIMIT 1") == ["00FF10"], "binary values intact")
        #expect(try copied.rows("SELECT value FROM meta") == ["24"], "the helper needs the schema's version")
        #expect(try copied.rows("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name") == ["cookies", "meta"])
        #expect(try !contains(file, "notyoutube") && !contains(file, "unrelated-secret-marker"), "not even in free pages")
        func mode(_ url: URL) throws -> Int? { (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue }
        #expect(try mode(snapshot) == 0o700 && mode(file) == 0o600)
    }

    @Test func aFolderWithoutAChromeDatabaseIsSaid() throws {
        expectFailure("not readable")
        let db = try Database(chromeFile)
        db.run("CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB)")
        expectFailure("Unrecognized")   // no meta table
    }

    @Test func aFileThatIsNoDatabaseIsSaid() throws {
        try FileManager.default.createDirectory(at: chromeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a database, long enough to look like a header".utf8).write(to: chromeFile)
        expectFailure("Unrecognized")
    }

    /// Chrome holds a write lock for a moment on each commit.
    @Test func aBriefLockIsWaitedOut() async throws {
        let db = try chrome()
        db.run("BEGIN EXCLUSIVE")
        let copying = Task.detached { try copy() }
        while copiesLeft() == 0 { try await Task.sleep(for: .milliseconds(2)) }   // it has begun, and met the lock or is about to
        try await Task.sleep(for: .milliseconds(100))
        #expect(copiesLeft() == 1, "waiting, not failed")
        db.run("COMMIT")
        #expect(try await copying.value.deletingLastPathComponent().path == copies.path)
    }

    @Test func aLockThatIsNeverReleasedFails() throws {
        let db = try chrome()
        db.run("BEGIN EXCLUSIVE")
        let began = ContinuousClock.now
        expectFailure("Unrecognized")
        #expect(ContinuousClock.now - began < .seconds(10))
        db.run("COMMIT")
    }

    @Test func signedInOrNotIsReadFromNamesAlone() throws {
        #expect(BrowserCookieSnapshot.hasYouTubeSession(profile, browser: .chrome) == false, "nothing there")
        let db = try Database(chromeFile)
        db.run("CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT); CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB)")
        db.run("INSERT INTO cookies VALUES ('.youtube.com', 'PREF', X'00'), ('.google.com', 'SAPISID', X'00'), ('.youtube.com.evil.invalid', 'SAPISID', X'00')")
        #expect(BrowserCookieSnapshot.hasYouTubeSession(profile, browser: .chrome) == false, "signed out, or signed in somewhere else")
        db.run("INSERT INTO cookies VALUES ('.youtube.com', '__Secure-3PAPISID', X'00')")
        #expect(BrowserCookieSnapshot.hasYouTubeSession(profile, browser: .arc) == true)
    }

    @Test func firefoxsDatabaseIsItsOwn() throws {
        do {
            let db = try Database(profile.appending(path: "cookies.sqlite"))
            db.run("CREATE TABLE moz_cookies(id INTEGER PRIMARY KEY, host TEXT, name TEXT, value TEXT, path TEXT, expiry INTEGER, isSecure INTEGER)")
            db.run("INSERT INTO moz_cookies(host, name, value, path, expiry, isSecure) VALUES ('.youtube.com', 'SAPISID', 'firefox-value', '/', 2000000000, 1), ('.example.com', 'SID', 'other-site-marker', '/', 2000000000, 1)")
            db.run("CREATE TABLE moz_perms(origin TEXT); INSERT INTO moz_perms VALUES ('unrelated-permission-marker')")
        }
        #expect(BrowserCookieSnapshot.hasYouTubeSession(profile, browser: .firefox) == true)
        let snapshot = try copy(.firefox)
        let file = snapshot.appending(path: "cookies.sqlite"), copied = try Database(file)
        #expect(try copied.rows("SELECT name FROM sqlite_master WHERE type='table'") == ["moz_cookies"])
        #expect(try copied.rows("SELECT value FROM moz_cookies") == ["firefox-value"])
        #expect(try !contains(file, "other-site-marker") && !contains(file, "unrelated-permission-marker"))
        expectFailure("not readable", browser: .chrome)
    }
}
