import Foundation

/// A cookie as a browser keeps it. `expires` in Unix seconds, 0 for one that ends with the browser's session.
public struct Cookie: Equatable, Sendable {
    public let host: String, path: String, name: String, value: String
    public let expires: Int
    public let secure: Bool, httpOnly: Bool

    public init(host: String, path: String, name: String, value: String, expires: Int, secure: Bool, httpOnly: Bool) {
        self.host = host; self.path = path; self.name = name; self.value = value
        self.expires = expires; self.secure = secure; self.httpOnly = httpOnly
    }
}

/// The session as it's saved and as the helper reads it: Netscape's cookies.txt, with YouTube's cookies and no other site's.
public enum CookieJar {
    static func isYouTube(_ host: String) -> Bool {
        let host = host.lowercased(), bare = host.hasPrefix(".") ? String(host.dropFirst()) : host
        return bare == "youtube.com" || bare.hasSuffix(".youtube.com")
    }

    /// As the helper writes it and `YouTubeCookie.parse` reads it. A value that would break a line is left out.
    public static func file(_ cookies: [Cookie]) -> Data {
        let breaks = CharacterSet(charactersIn: "\t\r\n")
        let lines = cookies.filter { cookie in ![cookie.host, cookie.path, cookie.name, cookie.value].contains { $0.rangeOfCharacter(from: breaks) != nil } }.map {
            ($0.httpOnly ? "#HttpOnly_" : "") + [$0.host, $0.host.hasPrefix(".") ? "TRUE" : "FALSE", $0.path, $0.secure ? "TRUE" : "FALSE", String($0.expires), $0.name, $0.value].joined(separator: "\t")
        }
        return file(lines)
    }

    private static func file(_ lines: [String]) -> Data { Data((["# Netscape HTTP Cookie File"] + lines).map { $0 + "\n" }.joined().utf8) }

    /// Why a jar isn't a session to keep.
    public enum NotASession: Error { case unreadable, signedOut }

    /// What's kept of a jar, whoever wrote it: YouTube's cookies, line for line. The others are never stored.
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
