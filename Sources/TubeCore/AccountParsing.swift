import CryptoKit
import Foundation

public enum PageJSON {
    /// Extract JSON objects from page configuration calls without evaluating JavaScript.
    public static func objects(in text: String, after marker: String) -> [[String: Any]] {
        var output: [[String: Any]] = [], cursor = text.startIndex
        while cursor < text.endIndex, let match = text.range(of: marker, range: cursor..<text.endIndex),
              let start = text[match.upperBound...].firstIndex(of: "{") {
            var depth = 0, quoted = false, escaped = false, end: String.Index?
            for index in text[start...].indices {
                let character = text[index]
                if quoted {
                    if escaped { escaped = false }
                    else if character == "\\" { escaped = true }
                    else if character == "\"" { quoted = false }
                } else if character == "\"" { quoted = true }
                else if character == "{" { depth += 1 }
                else if character == "}" {
                    depth -= 1
                    if depth == 0 { end = text.index(after: index); break }
                }
            }
            guard let end else { break }
            if let object = try? JSONSerialization.jsonObject(with: Data(text[start..<end].utf8)) as? [String: Any] { output.append(object) }
            cursor = end
        }
        return output
    }
}

public struct YouTubeCookie: Sendable {
    public let name: String
    public let value: String
    /// Set for all of youtube.com, not for one of its hosts.
    let wholeSite: Bool
    public static func parse(_ data: Data, now: Double = Date().timeIntervalSince1970) -> [YouTubeCookie] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return text.components(separatedBy: .newlines).compactMap { line in
            let row = line.hasPrefix("#HttpOnly_") ? String(line.dropFirst(10)) : line
            guard !row.hasPrefix("#") else { return nil }
            let fields = row.components(separatedBy: "\t")
            guard fields.count == 7, [".youtube.com", "youtube.com", "www.youtube.com", ".www.youtube.com"].contains(fields[0]),
                  fields[2] == "/", let expiry = Double(fields[4]), expiry == 0 || expiry > now,
                  !fields[5].isEmpty, !fields[6].isEmpty,
                  fields[5].rangeOfCharacter(from: CharacterSet(charactersIn: ";\r\n=")) == nil,
                  fields[6].rangeOfCharacter(from: CharacterSet(charactersIn: ";\r\n")) == nil else { return nil }
            return YouTubeCookie(name: fields[5], value: fields[6], wholeSite: fields[0] == ".youtube.com")
        }
    }
}

extension YouTubeCookie {
    /// What YouTube wants beside the cookies, to show a request comes from `origin` and not from a page elsewhere.
    public static func proof(of secret: String, origin: String, at now: Date) -> String {
        let second = Int(now.timeIntervalSince1970)
        return "\(second)_" + Insecure.SHA1.hash(data: Data("\(second) \(secret) \(origin)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension [YouTubeCookie] {
    public subscript(name: String) -> String? { first { $0.name == name }?.value }
    /// What a request is signed with: without it none can speak for an account, and cookies aren't a session. When YouTube hasn't set its
    /// own, the copy for its players on other sites does as well.
    public var signingSecret: String? { self["SAPISID"] ?? self["__Secure-3PAPISID"] }
    /// Those a browser sends to one of YouTube's hosts: www.youtube.com's own stay with it.
    public func sent(to host: String?) -> [YouTubeCookie] { filter { host == "www.youtube.com" || $0.wholeSite } }
    /// As a request carries them.
    public var header: String { map { "\($0.name)=\($0.value)" }.joined(separator: "; ") }
}

/// Who a session belongs to, from YouTube's account menu (`account/account_menu`): the name and picture YouTube shows
/// in its own corner, so a sign-in can ask "Use this account?" about the right one.
public struct AccountIdentity: Equatable, Sendable {
    public let name: String
    public let handle: String?
    public let avatar: URL?

    public init(name: String, handle: String? = nil, avatar: URL? = nil) {
        self.name = name; self.handle = handle; self.avatar = avatar
    }

    /// Nil when the menu has no signed-in account header (a logged-out answer, or a layout this doesn't know).
    public static func parse(_ response: [String: Any]) -> AccountIdentity? {
        guard let header = JSONTree.object("activeAccountHeaderRenderer", in: response) else { return nil }
        func text(_ value: Any?) -> String? {
            guard let object = value as? [String: Any] else { return nil }
            let raw = object["simpleText"] as? String
                ?? (object["runs"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
            return raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let name = text(header["accountName"]) else { return nil }
        let photo = ((header["accountPhoto"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
        let avatar = photo.map { $0.hasPrefix("//") ? "https:" + $0 : $0 }.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        return AccountIdentity(name: String(name.prefix(100)), handle: text(header["channelHandle"]).map { String($0.prefix(100)) }, avatar: avatar)
    }
}
