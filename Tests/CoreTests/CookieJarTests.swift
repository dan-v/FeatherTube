import Foundation
import Testing
@testable import TubeCore

@Suite struct CookieJarTests {
    let year2030 = 1_893_456_000

    @Test func theJarIsWhatTheSessionReads() {
        let cookies = [Cookie(host: ".youtube.com", path: "/", name: "SAPISID", value: "one", expires: 0, secure: true, httpOnly: false),
                       Cookie(host: ".youtube.com", path: "/", name: "SID", value: "two", expires: year2030, secure: true, httpOnly: true),
                       Cookie(host: ".youtube.com", path: "/", name: "SPLIT", value: "a\nb", expires: 0, secure: true, httpOnly: false)]
        let jar = CookieJar.file(cookies)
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
        let kept = String(decoding: try CookieJar.session(in: Data(export.utf8)), as: UTF8.self)
        #expect(kept == "# Netscape HTTP Cookie File\n" + ours.joined(separator: "\n") + "\n")
    }

    @Test func onlyASignedInJarIsASession() throws {
        func session(_ jar: Data) throws -> Data { try CookieJar.session(in: jar) }
        let host = ".youtube.com\tTRUE\t/\tTRUE\t0\t"
        #expect(throws: CookieJar.NotASession.signedOut) { try session(CookieJar.file([])) }
        #expect(throws: CookieJar.NotASession.signedOut) { try session(Data((host + "PREF\tone").utf8)) }
        #expect(throws: CookieJar.NotASession.signedOut) { try session(Data((host + "SAPISID\t").utf8)) }
        #expect(throws: CookieJar.NotASession.signedOut) { try session(Data(".google.com\tTRUE\t/\tTRUE\t0\tSAPISID\tone".utf8)) }
        #expect(throws: CookieJar.NotASession.signedOut, "nothing to sign a request with") { try session(Data((host + "SID\tone\n" + host + "__Secure-1PAPISID\ttwo").utf8)) }
        #expect(throws: CookieJar.NotASession.signedOut, "nor once it has run out") { try session(Data(".youtube.com\tTRUE\t/\tTRUE\t1\tSAPISID\tone".utf8)) }
        #expect(throws: CookieJar.NotASession.unreadable) { try session(Data([0xFF, 0xFE])) }
        #expect(throws: CookieJar.NotASession.unreadable) { try session(Data(repeating: 0x20, count: 2_000_000)) }
        let jar = Data("# Netscape HTTP Cookie File\n\(host)__Secure-3PAPISID\tone\n".utf8)
        #expect(try session(jar) == jar, "kept as it is, so an unchanged session isn't saved again")
    }
}
