import CommonCrypto
import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import TubeCore

/// Every file and key here is made up in the test: no browser's are opened.
@Suite struct BrowserCookieTests {
    // MARK: Made-up files

    /// A database's bytes, from the statements that make it. `x'…'` for data.
    func database(_ statements: [String]) throws -> Data {
        let file = FileManager.default.temporaryDirectory.appending(path: "made-up-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        var db: OpaquePointer?
        try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
        for statement in statements { try #require(sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK, Comment(rawValue: statement)) }
        sqlite3_close(db)
        return try Data(contentsOf: file)
    }

    func hex(_ data: some Sequence<UInt8>) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// What Chromium writes, `host` hashed in front of the value from version 24.
    func encrypted(_ value: String, password: String, host: String?) -> Data {
        let key = BrowserCookies.key(password), iv = [UInt8](repeating: 0x20, count: 16)
        let plain = (host.map { Array(SHA256.hash(data: Data($0.utf8))) } ?? []) + Array(value.utf8)
        var out = [UInt8](repeating: 0, count: plain.count + 16), length = 0
        CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), key, key.count, iv, plain, plain.count, &out, out.count, &length)
        return Data("v10".utf8) + out[..<length]
    }

    func chromium(version: Int, secure: String = "is_secure", httpOnly: String = "is_httponly", _ rows: [(host: String, name: String, plain: String, encrypted: Data, expires: Int)]) throws -> Data {
        try database(["CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)", "INSERT INTO meta VALUES('version','\(version)')",
                      "CREATE TABLE cookies(host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB, path TEXT, expires_utc INTEGER, \(secure) INTEGER, \(httpOnly) INTEGER)"]
                     + rows.map { "INSERT INTO cookies VALUES('\($0.host)','\($0.name)','\($0.plain)',x'\(hex($0.encrypted))','/',\($0.expires),1,1)" })
    }

    /// 2030-01-01, as Chromium counts: microseconds since 1601.
    let year2030 = 1_893_456_000, chromium2030 = (1_893_456_000 + 11_644_473_600) * 1_000_000

    // MARK: Chromium

    /// Worked out with OpenSSL and Python, not with this code: PBKDF2-SHA1 of "made-up-password", then AES-128-CBC.
    @Test func chromiumsCipherIsTheirs() throws {
        let key = BrowserCookies.key("made-up-password")
        #expect(BrowserCookies.decrypt(try #require(Data(hex: "763130d22110fe5c71447466ae000ea3b20923")), key: key, host: nil) == "made-up-value")
        let bound = try #require(Data(hex: "7631309c6d1978cdef8bd0ac0bca37279960665c4865be590601630bf96e67ff5360a254413fabd4e40193d0467be79757868f"))
        #expect(BrowserCookies.decrypt(bound, key: key, host: ".youtube.com") == "made-up-value")
        #expect(BrowserCookies.decrypt(bound, key: key, host: ".example.com") == nil, "moved from another site")
        #expect(BrowserCookies.decrypt(Data("v11".utf8) + bound.dropFirst(3), key: key, host: nil) == nil)
    }

    @Test(arguments: [23, 24]) func chromiumsYouTubeRows(version: Int) throws {
        let password = "made-up-\(UUID().uuidString)"
        func row(_ host: String, _ name: String, _ value: String, _ expires: Int) -> (host: String, name: String, plain: String, encrypted: Data, expires: Int) {
            (host, name, "", encrypted(value, password: password, host: version >= 24 ? host : nil), expires)
        }
        let file = try chromium(version: version, [
            row(".youtube.com", "SAPISID", "one/two", chromium2030), row("www.youtube.com", "PREF", "f1=5", 0),
            row(".google.com", "SID", "another site's", chromium2030), row("notyoutube.com", "SID", "another site's", 0), row(".youtube.com.example", "SID", "another site's", 0),
            (".youtube.com", "PLAIN", "as it is", Data(), 0),
        ])
        let cookies = try BrowserCookies.chromium(file, password: password)
        #expect(cookies == [
            BrowserCookie(host: ".youtube.com", path: "/", name: "SAPISID", value: "one/two", expires: year2030, secure: true, httpOnly: true),
            BrowserCookie(host: "www.youtube.com", path: "/", name: "PREF", value: "f1=5", expires: 0, secure: true, httpOnly: true),
            BrowserCookie(host: ".youtube.com", path: "/", name: "PLAIN", value: "as it is", expires: 0, secure: true, httpOnly: true),
        ])
    }

    @Test func anotherPasswordOrAnotherFileSaysSo() throws {
        let rows = [(host: ".youtube.com", name: "SAPISID", plain: "", encrypted: encrypted("value", password: "right", host: ".youtube.com"), expires: 0)]
        let file = try chromium(version: 24, rows)
        #expect(throws: BrowserCookies.Failure.wrongKey) { try BrowserCookies.chromium(file, password: "wrong") }
        #expect(try BrowserCookies.chromium(chromium(version: 24, secure: "secure", httpOnly: "httponly", rows), password: "right").count == 1, "the older columns")
        #expect(try BrowserCookies.chromium(chromium(version: 24, []), password: "right").isEmpty)
        for damaged in [Data(), Data("not a database at all, however long it goes on".utf8), file.prefix(5000), try database(["CREATE TABLE cookies(name TEXT)"])] {
            #expect(throws: BrowserCookies.Failure.unreadable) { try BrowserCookies.chromium(damaged, password: "right") }
            #expect(throws: BrowserCookies.Failure.unreadable) { try BrowserCookies.firefox(damaged) }
        }
    }

    // MARK: Firefox

    @Test func firefoxsYouTubeRows() throws {
        let file = try database([
            "CREATE TABLE moz_cookies(id INTEGER PRIMARY KEY, originAttributes TEXT NOT NULL DEFAULT '', name TEXT, value TEXT, host TEXT, path TEXT, expiry INTEGER, isSecure INTEGER, isHttpOnly INTEGER)",
            "INSERT INTO moz_cookies VALUES(1,'','SAPISID','one','.youtube.com','/',\(year2030),1,0)",
            "INSERT INTO moz_cookies VALUES(2,'','SID','in milliseconds','.youtube.com','/',\(year2030 * 1000),1,1)",
            "INSERT INTO moz_cookies VALUES(3,'^userContextId=2','SAPISID','a container''s','.youtube.com','/',0,1,1)",
            "INSERT INTO moz_cookies VALUES(4,'','SID','another site''s','.google.com','/',0,1,1)",
        ])
        #expect(try BrowserCookies.firefox(file) == [
            BrowserCookie(host: ".youtube.com", path: "/", name: "SAPISID", value: "one", expires: year2030, secure: true, httpOnly: false),
            BrowserCookie(host: ".youtube.com", path: "/", name: "SID", value: "in milliseconds", expires: year2030, secure: true, httpOnly: true),
        ])
    }

    // MARK: Safari

    func little(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(value >> (8 * $0) & 0xFF) } }
    func safari(_ pages: [[(host: String, name: String, value: String, flags: Int, expiry: Double)]]) -> Data {
        let built = pages.map { cookies -> [UInt8] in
            let records = cookies.map { cookie -> [UInt8] in
                var offset = 56, offsets: [UInt8] = [], strings: [UInt8] = []
                for text in [cookie.host, cookie.name, "/", cookie.value] { offsets += little(offset); strings += Array(text.utf8) + [0]; offset += text.utf8.count + 1 }
                let dates = [cookie.expiry, 0].flatMap { date in (0..<8).map { UInt8(date.bitPattern >> (8 * UInt64($0)) & 0xFF) } }
                return little(offset) + little(0) + little(cookie.flags) + little(0) + offsets + [UInt8](repeating: 0, count: 8) + dates + strings
            }
            var offset = 12 + records.count * 4, header: [UInt8] = [0, 0, 1, 0] + little(records.count)
            for record in records { header += little(offset); offset += record.count }
            return header + little(0) + records.joined()
        }
        return Data(Array("cook".utf8) + little(built.count).reversed() + built.flatMap { little($0.count).reversed() } + built.joined())
    }

    @Test func safarisYouTubeCookies() throws {
        let expiry = Double(year2030) - Date.timeIntervalBetween1970AndReferenceDate
        let file = safari([[(".youtube.com", "SAPISID", "one", 5, expiry), (".google.com", "SID", "another site's", 1, expiry)], [("www.youtube.com", "PREF", "f1=5", 0, 0)]])
        #expect(try BrowserCookies.safari(file) == [
            BrowserCookie(host: ".youtube.com", path: "/", name: "SAPISID", value: "one", expires: year2030, secure: true, httpOnly: true),
            BrowserCookie(host: "www.youtube.com", path: "/", name: "PREF", value: "f1=5", expires: 0, secure: false, httpOnly: false),
        ])
        #expect(try BrowserCookies.safari(safari([])).isEmpty)
    }

    @Test func aDamagedSafariFileIsUnreadableNeverACrash() {
        let file = safari([[(".youtube.com", "SAPISID", "one", 1, 1e9)], [(".youtube.com", "SID", "two", 1, 1e9)]])
        for length in 0..<file.count { #expect(throws: BrowserCookies.Failure.unreadable) { try BrowserCookies.safari(file.prefix(length)) } }
        for index in file.indices { for byte in [0x00, 0x7F, 0xFF] as [UInt8] { var changed = file; changed[index] = byte; _ = try? BrowserCookies.safari(changed) } }
    }

    // MARK: The session file

    @Test func theJarIsWhatTheSessionReads() {
        let cookies = [BrowserCookie(host: ".youtube.com", path: "/", name: "SAPISID", value: "one", expires: 0, secure: true, httpOnly: false),
                       BrowserCookie(host: ".youtube.com", path: "/", name: "SID", value: "two", expires: year2030, secure: true, httpOnly: true),
                       BrowserCookie(host: ".youtube.com", path: "/", name: "SPLIT", value: "a\nb", expires: 0, secure: true, httpOnly: false)]
        let jar = BrowserCookies.jar(cookies)
        #expect(String(decoding: jar, as: UTF8.self) == "# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tTRUE\t0\tSAPISID\tone\n#HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t\(year2030)\tSID\ttwo\n")
        #expect(YouTubeCookie.parse(jar).map(\.value) == ["one", "two"])
    }

    /// An export holds what the browser had for every site, some with hosts made to look like YouTube's.
    @Test func otherSitesCookiesAreNeverKept() throws {
        func row(_ host: String, _ name: String, _ value: String = "secret") -> String { [host, "TRUE", "/", "TRUE", "0", name, value].joined(separator: "\t") }
        let ours = [row(".youtube.com", "SAPISID", "one"), "#HttpOnly_" + row(".youtube.com", "SID", "two"), row("music.YouTube.com", "PREF", "three")]
        let theirs = [".google.com", "accounts.google.com", "bank.example", "notyoutube.com", "youtube.com.evil.example", "youtube.community", "", "youtube.com "].map { row($0, "SAPISID") }
            + ["#HttpOnly_" + row(".google.com", "SID"), "#HttpOnly_#" + row(".youtube.com", "SID"), "# " + row(".youtube.com", "SID"), row(".youtube.com", "SID") + "\textra", "youtube.com SID secret"]
        let export = (["# Netscape HTTP Cookie File", ""] + zip(theirs, theirs.indices.map { $0 < ours.count ? ours[$0] : "" }).flatMap { [$0, $1] }).joined(separator: "\r\n")
        let kept = String(decoding: try BrowserCookies.session(in: Data(export.utf8)), as: UTF8.self)
        #expect(kept == "# Netscape HTTP Cookie File\n" + ours.joined(separator: "\n") + "\n")
    }

    @Test func onlyASignedInJarIsASession() throws {
        func session(_ jar: Data) throws -> Data { try BrowserCookies.session(in: jar) }
        let host = ".youtube.com\tTRUE\t/\tTRUE\t0\t"
        #expect(throws: BrowserCookies.NotASession.signedOut) { try session(BrowserCookies.jar([])) }
        #expect(throws: BrowserCookies.NotASession.signedOut) { try session(Data((host + "PREF\tone").utf8)) }
        #expect(throws: BrowserCookies.NotASession.signedOut) { try session(Data((host + "SAPISID\t").utf8)) }
        #expect(throws: BrowserCookies.NotASession.signedOut) { try session(Data(".google.com\tTRUE\t/\tTRUE\t0\tSAPISID\tone".utf8)) }
        #expect(throws: BrowserCookies.NotASession.unreadable) { try session(Data([0xFF, 0xFE])) }
        #expect(throws: BrowserCookies.NotASession.unreadable) { try session(Data(repeating: 0x20, count: 2_000_000)) }
        let jar = Data("# Netscape HTTP Cookie File\n\(host)__Secure-3PAPISID\tone\n".utf8)
        #expect(try session(jar) == jar, "kept as it is, so an unchanged session isn't saved again")
    }

    @Test func safariIsOnlyTheAppsOwnReaders() {
        #expect(!BrowserKind.helperReads.contains(.safari) && !BrowserKind.safari.isChromium)
        #expect(BrowserKind.allCases.filter(\.isChromium).map(\.safeStorage) == ["Chrome", "Arc", "Brave", "Microsoft Edge", "Vivaldi", "Chromium"])
    }
}

private extension Data {
    init?(hex: String) {
        let digits = Array(hex)
        guard digits.count % 2 == 0 else { return nil }
        self.init(stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(digits[$0...($0 + 1)]), radix: 16) })
    }
}
