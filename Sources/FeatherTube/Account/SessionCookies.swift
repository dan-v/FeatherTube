import CryptoKit
import Foundation
import TubeCore

/// A signed-in session's cookies, and the only place a request to YouTube's web API is made to speak for them.
struct SessionCookies {
    private let cookies: [YouTubeCookie]
    /// What requests are signed with. The same sign-in keeps it while its other cookies change.
    let secret: String

    /// Nil when none of them can sign. `orThirdParty`: settle for the copy YouTube sets for its players on other sites.
    init?(_ jar: Data, orThirdParty: Bool = false) {
        cookies = YouTubeCookie.parse(jar)
        guard let secret = cookies["SAPISID"] ?? (orThirdParty ? cookies["__Secure-3PAPISID"] : nil) else { return nil }
        self.secret = secret
    }

    var header: String { cookies.header }

    /// A hash of the identity cookies, to tell one account's saved answers from another's. Never the values.
    var fingerprint: String {
        SHA256.hash(data: Data((secret + "#" + (cookies["__Secure-3PAPISID"] ?? "")).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// `user`: which of the accounts signed in together.
    func sign(_ request: inout URLRequest, clientVersion: String, user: String = "0") {
        let origin = "https://www.youtube.com"
        let headers = ["Cookie": header, "Authorization": "SAPISIDHASH " + YouTubeCookie.proof(of: secret, origin: origin, at: Date()),
                       "Origin": origin, "Referer": origin + "/", "X-Goog-AuthUser": user,
                       "X-Youtube-Client-Name": "1", "X-Youtube-Client-Version": clientVersion]
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
    }
}

extension URLRequest {
    /// A request to YouTube's web API, which speaks for nobody until it's signed.
    static func youTube(_ path: String, _ payload: [String: Any], context: [String: Any], key: String? = nil) throws -> URLRequest {
        var address = URLComponents(string: "https://www.youtube.com/youtubei/v1/\(path)")!
        address.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")] + (key.map { [URLQueryItem(name: "key", value: $0)] } ?? [])
        var request = URLRequest(url: address.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload.merging(["context": context]) { $1 })
        return request
    }
}
