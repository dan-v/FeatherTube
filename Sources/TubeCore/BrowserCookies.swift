import CommonCrypto
import CryptoKit
import Foundation

/// A cookie as a browser keeps it. `expires` in Unix seconds, 0 for one that ends with the browser's session.
public struct BrowserCookie: Equatable, Sendable {
    public let host: String, path: String, name: String, value: String
    public let expires: Int
    public let secure: Bool, httpOnly: Bool

    public init(host: String, path: String, name: String, value: String, expires: Int, secure: Bool, httpOnly: Bool) {
        self.host = host; self.path = path; self.name = name; self.value = value
        self.expires = expires; self.secure = secure; self.httpOnly = httpOnly
    }
}

/// Browsers' cookie files, read from their bytes: only YouTube's rows, and nothing opened, copied or asked for here
/// (`BrowserCookieReader` does that). As yt-dlp's `cookies.py` reads them.
public enum BrowserCookies {
    public enum Failure: Error, Equatable {
        /// Not this browser's cookie file, or a damaged one.
        case unreadable
        /// The password isn't the one the browser encrypted these with.
        case wrongKey
    }

    static func isYouTube(_ host: String) -> Bool {
        let host = host.lowercased(), bare = host.hasPrefix(".") ? String(host.dropFirst()) : host
        return bare == "youtube.com" || bare.hasSuffix(".youtube.com")
    }

    // MARK: Chromium

    /// `Cookies`, with the password from the browser's "Safe Storage" Keychain item.
    public static func chromium(_ database: Data, password: String) throws -> [BrowserCookie] {
        try readable { try chromium(Database(bytes: database), password: password) }
    }

    /// SQLite's own reasons say nothing a person could use here: the file isn't one of these.
    private static func readable<Value>(_ body: () throws -> Value) throws -> Value {
        do { return try body() } catch is Database.Failure { throw Failure.unreadable }
    }

    private static func chromium(_ database: Database, password: String) throws -> [BrowserCookie] {
        let columns = try database.columns(of: "cookies")
        let secure = columns.contains("is_secure") ? "is_secure" : "secure", httpOnly = columns.contains("is_httponly") ? "is_httponly" : "httponly"
        guard columns.isSuperset(of: ["host_key", "name", "value", "encrypted_value", "path", "expires_utc", secure]) else { throw Failure.unreadable }
        // From version 24 the plaintext starts with the SHA-256 of the cookie's host, so one can't be moved to another site.
        let version = try database.first("SELECT value FROM meta WHERE key='version'", [], { $0.int(0) }) ?? 0
        let rows = try database.rows("SELECT host_key, name, value, encrypted_value, path, expires_utc, \(secure), \(columns.contains(httpOnly) ? httpOnly : "0") FROM cookies") { row in
            (host: row.text(0), name: row.text(1), value: row.text(2), encrypted: row.data(3) ?? Data(), path: row.text(4), expires: row.int(5), secure: row.int(6) != 0, httpOnly: row.int(7) != 0)
        }.filter { isYouTube($0.host) }
        let key = key(password)
        var cookies: [BrowserCookie] = [], undecrypted = false
        for row in rows {
            var value = row.value
            if value.isEmpty, !row.encrypted.isEmpty {
                guard let plain = decrypt(row.encrypted, key: key, host: version >= 24 ? row.host : nil) else { undecrypted = true; continue }
                value = plain
            }
            // Microseconds since 1601.
            let expires = row.expires == 0 ? 0 : row.expires / 1_000_000 - 11_644_473_600
            cookies.append(BrowserCookie(host: row.host, path: row.path, name: row.name, value: value, expires: expires, secure: row.secure, httpOnly: row.httpOnly))
        }
        if undecrypted, cookies.isEmpty { throw Failure.wrongKey }
        return cookies
    }

    static func key(_ password: String) -> [UInt8] {
        let salt = Array("saltysalt".utf8), secret = Array(password.utf8CString.dropLast())
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret, secret.count, salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
        return key
    }

    /// "v10", then AES-128-CBC with an IV of spaces. `host`: whose hash the plaintext must start with; nil before version 24.
    static func decrypt(_ encrypted: Data, key: [UInt8], host: String?) -> String? {
        guard encrypted.starts(with: Array("v10".utf8)) else { return nil }
        let cipher = [UInt8](encrypted.dropFirst(3)), iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var plain = [UInt8](repeating: 0, count: cipher.count + kCCBlockSizeAES128), length = 0
        guard CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), key, key.count, iv,
                      cipher, cipher.count, &plain, plain.count, &length) == kCCSuccess else { return nil }
        var value = plain[..<length]
        if let host {
            guard value.starts(with: SHA256.hash(data: Data(host.utf8))) else { return nil }
            value = value.dropFirst(SHA256.byteCount)
        }
        return String(bytes: value, encoding: .utf8)
    }

    // MARK: Firefox

    /// `cookies.sqlite`: plain values. Containers' and partitioned cookies are another session's.
    public static func firefox(_ database: Data) throws -> [BrowserCookie] {
        try readable { try firefox(Database(bytes: database)) }
    }

    private static func firefox(_ database: Database) throws -> [BrowserCookie] {
        let columns = try database.columns(of: "moz_cookies")
        guard columns.isSuperset(of: ["host", "name", "value", "path", "expiry", "isSecure", "isHttpOnly"]) else { throw Failure.unreadable }
        let ordinary = columns.contains("originAttributes") ? " WHERE originAttributes=''" : ""
        return try database.rows("SELECT host, name, value, path, expiry, isSecure, isHttpOnly FROM moz_cookies" + ordinary) { row in
            // Seconds until schema 16, milliseconds since. Told apart by size: the private copy doesn't carry the schema's number.
            let expiry = row.int(4) > 100_000_000_000 ? row.int(4) / 1000 : row.int(4)
            return BrowserCookie(host: row.text(0), path: row.text(3), name: row.text(1), value: row.text(2), expires: expiry, secure: row.int(5) != 0, httpOnly: row.int(6) != 0)
        }.filter { isYouTube($0.host) }
    }

    // MARK: Safari

    /// `Cookies.binarycookies`: big-endian page sizes, then pages of little-endian records.
    public static func safari(_ file: Data) throws -> [BrowserCookie] {
        let file = Bytes(file)
        guard file.slice(0, 4) == Array("cook".utf8), let pages = file.int(4, bigEndian: true), pages <= 100_000 else { throw Failure.unreadable }
        var start = 8 + pages * 4, cookies: [BrowserCookie] = []
        for index in 0..<pages {
            guard let size = file.int(8 + index * 4, bigEndian: true), let bytes = file.slice(start, size) else { throw Failure.unreadable }
            start += size
            let page = Bytes(bytes)
            guard page.slice(0, 4) == [0, 0, 1, 0], let count = page.int(4), count <= size / 4 else { throw Failure.unreadable }
            for record in 0..<count {
                guard let offset = page.int(8 + record * 4), let length = page.int(offset), let record = page.slice(offset, length).map(Bytes.init),
                      let flags = record.int(8), let host = record.string(at: 16), let name = record.string(at: 20), let path = record.string(at: 24),
                      let value = record.string(at: 28), let expiry = record.double(40) else { throw Failure.unreadable }
                guard isYouTube(host) else { continue }
                // Seconds since 2001.
                let expires = expiry.isFinite && expiry > 0 && expiry < 1e11 ? Int(expiry + Date.timeIntervalBetween1970AndReferenceDate) : 0
                cookies.append(BrowserCookie(host: host, path: path, name: name, value: value, expires: expires, secure: flags & 1 != 0, httpOnly: flags & 4 != 0))
            }
        }
        return cookies
    }

    // MARK: The session file

    /// Netscape's cookies.txt, as the helper wrote it and `YouTubeCookie.parse` reads it. A value that would break a line is left out.
    public static func jar(_ cookies: [BrowserCookie]) -> Data {
        let breaks = CharacterSet(charactersIn: "\t\r\n")
        let lines = cookies.filter { cookie in ![cookie.host, cookie.path, cookie.name, cookie.value].contains { $0.rangeOfCharacter(from: breaks) != nil } }.map {
            ($0.httpOnly ? "#HttpOnly_" : "") + [$0.host, $0.host.hasPrefix(".") ? "TRUE" : "FALSE", $0.path, $0.secure ? "TRUE" : "FALSE", String($0.expires), $0.name, $0.value].joined(separator: "\t")
        }
        return file(lines)
    }

    private static func file(_ lines: [String]) -> Data { Data((["# Netscape HTTP Cookie File"] + lines).map { $0 + "\n" }.joined().utf8) }

    /// Why a cookies.txt isn't a session to keep, in the words a person sees.
    public enum NotASession: Error, LocalizedError {
        case unreadable, signedOut
        public var errorDescription: String? {
            switch self {
            case .unreadable: "Choose a Netscape-format YouTube cookies.txt export."
            case .signedOut: "No signed-in YouTube session found in this file. Export youtube.com cookies while signed in to your account."
            }
        }
    }

    /// What's kept of a cookies.txt, whoever wrote it: YouTube's cookies, line for line. An export often holds every site's;
    /// none of the others is ever stored.
    public static func session(in jar: Data) throws -> Data {
        guard jar.count < 2_000_000, let text = String(data: jar, encoding: .utf8) else { throw NotASession.unreadable }
        var kept: [String] = [], signedIn = false
        for line in text.components(separatedBy: .newlines) {
            let row = line.hasPrefix("#HttpOnly_") ? String(line.dropFirst(10)) : line
            let fields = row.components(separatedBy: "\t")
            guard !row.hasPrefix("#"), fields.count == 7, isYouTube(fields[0]) else { continue }
            kept.append(line)
            if ["SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID", "SID"].contains(fields[5]), !fields[6].isEmpty { signedIn = true }
        }
        guard signedIn else { throw NotASession.signedOut }
        return file(kept)
    }
}

/// Bytes read at offsets that may be nonsense.
private struct Bytes {
    let bytes: [UInt8]
    init(_ data: Data) { bytes = [UInt8](data) }
    init(_ bytes: [UInt8]) { self.bytes = bytes }

    func slice(_ start: Int, _ count: Int) -> [UInt8]? {
        guard start >= 0, count >= 0, start <= bytes.count, count <= bytes.count - start else { return nil }
        return Array(bytes[start..<start + count])
    }
    func int(_ offset: Int, bigEndian: Bool = false) -> Int? {
        slice(offset, 4).map { ($0.reversed() as [UInt8]).enumerated().reduce(0) { $0 | Int($1.element) << (8 * (bigEndian ? $1.offset : 3 - $1.offset)) } }
    }
    func double(_ offset: Int) -> Double? {
        slice(offset, 8).map { Double(bitPattern: $0.enumerated().reduce(0) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }) }
    }
    /// The C string at the offset kept at `field`.
    func string(at field: Int) -> String? {
        guard let start = int(field), start < bytes.count else { return nil }
        let text = bytes[start...].prefix { $0 != 0 }
        return start + text.count < bytes.count ? String(bytes: text, encoding: .utf8) : nil
    }
}
