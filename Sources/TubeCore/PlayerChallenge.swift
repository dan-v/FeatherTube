import Foundation

/// What yt-dlp does to get an account's Premium formats (721 "1080p Premium", 141, 258), done in-process (`PlayerSource`).
/// Signed in, yt-dlp's lean read (`player_client=web,tv_samsung`) gets them from the **tv_samsung** client (TVHTML5): the web
/// client's answer is SABR-only. That client needs no proof-of-origin token (yt-dlp's policy for it: GVS, player and subtitles
/// tokens all not required), and its URLs carry no signature cipher, only an `n` parameter, which must be transformed by the
/// function in YouTube's player script (the "n challenge"). The request also carries the player's `signatureTimestamp`.
/// The app solves it with JavaScriptCore running yt-dlp's own EJS solver scripts (`yt_dlp_ejs`); this file holds the pure parts, `PlayerClient` who asks.
public enum PlayerChallenge {
    /// The TV client's answer has no title, channel name, description or view count; they're taken from another client's
    /// answer for the same video (the cookieless visionOS one). Nil when that one isn't for this video.
    public static func mergingDetails(_ tv: Data, from other: Data, videoID: String) -> Data? {
        guard var root = (try? JSONSerialization.jsonObject(with: tv)) as? [String: Any],
              var details = root["videoDetails"] as? [String: Any],
              let source = ((try? JSONSerialization.jsonObject(with: other)) as? [String: Any])?["videoDetails"] as? [String: Any],
              source["videoId"] as? String == videoID, details["videoId"] as? String == videoID else { return nil }
        for key in ["title", "author", "shortDescription", "viewCount"] where details[key] == nil { details[key] = source[key] }
        root["videoDetails"] = details
        return try? JSONSerialization.data(withJSONObject: root)
    }

    /// The TV client's answer with an empty title, for when no other client's came.
    public static func untitled(_ tv: Data, videoID: String) -> Data? {
        guard var root = (try? JSONSerialization.jsonObject(with: tv)) as? [String: Any],
              var details = root["videoDetails"] as? [String: Any], details["videoId"] as? String == videoID else { return nil }
        if details["title"] == nil { details["title"] = "" }
        root["videoDetails"] = details
        return try? JSONSerialization.data(withJSONObject: root)
    }

    /// Whether a player answer was read as signed in: `logged_in` among its GFEEDBACK tracking parameters. Nil when it doesn't
    /// say. A signed-in request whose cookies YouTube no longer accepts is answered as signed out, without Premium's formats and
    /// without an error, so this is how a rejected session shows here.
    public static func loggedIn(_ data: Data) -> Bool? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let services = (root["responseContext"] as? [String: Any])?["serviceTrackingParams"] as? [[String: Any]] else { return nil }
        for service in services {
            for case let parameter as [String: Any] in service["params"] as? [Any] ?? [] where parameter["key"] as? String == "logged_in" {
                return parameter["value"] as? String == "1"
            }
        }
        return nil
    }

    /// A made-up `n` challenge the warm-up solves with a new player, so a player the solver can't read is found before a click.
    /// (The `n` function transforms any string of this shape; the value is never sent anywhere.)
    public static let selfTestChallenge = "Zq3vRk8LmT2xWp5Y"

    /// The request header for the last `bytes` of a file `contentLength` long (the end-of-file read that shows a token policy:
    /// URLs that want one answer the first megabyte or so, then 403). Nil for a file too short to tell.
    public static func endRange(contentLength: Int, bytes: Int = 2048) -> String? {
        guard contentLength > 4 * bytes, bytes > 0 else { return nil }
        return "bytes=\(contentLength - bytes)-\(contentLength - 1)"
    }

    /// What the solver answered: `n` challenge to its value, and ciphered signature (`s`) to the signature.
    public struct Solutions: Sendable, Equatable {
        public var n: [String: String]
        public var sig: [String: String]
        public init(n: [String: String] = [:], sig: [String: String] = [:]) { self.n = n; self.sig = sig }
    }

    /// A `signatureCipher`'s parts: the URL, the ciphered signature, and the parameter the solved one goes in (`sp`, default `signature`).
    private static func cipher(_ entry: [String: Any]) -> (url: String, s: String, sp: String)? {
        guard let text = entry["signatureCipher"] as? String ?? entry["cipher"] as? String,
              let items = URLComponents(string: "?" + text)?.queryItems,
              let url = items.first(where: { $0.name == "url" })?.value, let s = items.first(where: { $0.name == "s" })?.value else { return nil }
        return (url, s, items.first { $0.name == "sp" }?.value ?? "signature")
    }

    /// A ciphered format's URL, signed with its solved signature; nil without one.
    public static func deciphered(_ entry: [String: Any], with solutions: Solutions) -> String? {
        guard let parts = cipher(entry), let solved = solutions.sig[parts.s], parts.url.contains("?"),
              parts.sp.range(of: "^[A-Za-z0-9_]{1,20}$", options: .regularExpression) != nil,
              let encoded = solved.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) else { return nil }
        return parts.url + "&" + parts.sp + "=" + encoded
    }

    /// The TV client also lists a "voice boost" copy of the audio (`xtags` holding `vb=1`), which yt-dlp leaves out; so does this.
    public static func isVoiceBoost(_ entry: [String: Any]) -> Bool {
        guard var tags = entry["xtags"] as? String else { return false }
        tags = tags.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        tags += String(repeating: "=", count: (4 - tags.count % 4) % 4)
        guard let bytes = Data(base64Encoded: tags) else { return false }
        // Protobuf: a tag message whose key is "vb" (0x0a 0x02 'v' 'b') and value "1" (0x12 0x01 '1').
        return bytes.range(of: Data([0x0A, 0x02, 0x76, 0x62, 0x12, 0x01, 0x31])) != nil
    }

    /// Every distinct `n` challenge and ciphered signature in a player response's adaptive formats.
    public static func challenges(in data: Data) -> (n: [String], sig: [String]) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let formats = (root["streamingData"] as? [String: Any])?["adaptiveFormats"] as? [Any] else { return ([], []) }
        var seen = Set<String>(), n: [String] = [], sig: [String] = []
        for case let entry as [String: Any] in formats {
            var address = entry["url"] as? String
            if address == nil, let parts = cipher(entry) {
                address = parts.url
                if seen.insert("s:" + parts.s).inserted { sig.append(parts.s) }
            }
            guard let address, let items = URLComponents(string: address)?.queryItems,
                  let value = items.first(where: { $0.name == "n" })?.value, seen.insert("n:" + value).inserted else { continue }
            n.append(value)
        }
        return (n, sig)
    }

    /// The URL with its `n` replaced, everything else (order, encoding) untouched.
    public static func replacingN(in url: URL, with value: String) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false), var items = components.percentEncodedQueryItems,
              let index = items.firstIndex(where: { $0.name == "n" }),
              let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) else { return nil }
        items[index] = URLQueryItem(name: "n", value: encoded)
        components.percentEncodedQueryItems = items
        return components.url
    }

    /// The player version in `https://www.youtube.com/iframe_api` (yt-dlp's `_extract_player_info` on its URL).
    public static func playerVersion(inIframeAPI text: String) -> String? {
        guard let match = text.range(of: #"player\\?/[0-9a-fA-F]{8}\\?/"#, options: .regularExpression) else { return nil }
        let version = String(text[match].dropFirst("player".count).filter(\.isHexDigit))
        return version.count == 8 ? version : nil
    }

    /// YouTube builds each player version several times over, and the builds don't solve alike: the same `n` has another answer in
    /// each, and an address solved with the wrong one is refused with 403 from its first byte (measured 2026-12-23, player
    /// e03ac44d). A build's timestamp, sent with the request, says which one the answer is for.
    public enum PlayerFile: String, CaseIterable, Sendable {
        /// Five digits (20802): the web clients and `tv_samsung`.
        case main
        /// Eight (20802001): `tv_downgraded` and `tv_simply`, which answer "The page needs to be reloaded." to five.
        case tcl

        var path: String {
            switch self {
            case .main: "player_ias.vflset/en_US/base.js"
            case .tcl: "player_ias_tcl.vflset/en_US/base.js"
            }
        }
    }

    /// Where a version's player script is (yt-dlp's `_PLAYER_JS_VARIANT_MAP_BY_STS_SUFFIX`).
    public static func playerURL(version: String, file: PlayerFile = .main) -> URL? {
        guard version.count == 8, version.allSatisfy(\.isHexDigit) else { return nil }
        return URL(string: "https://www.youtube.com/s/player/\(version)/\(file.path)")
    }

    /// yt-dlp's `_extract_signature_timestamp`: the whole number after `signatureTimestamp:` (or `sts:`), five to eight digits.
    public static func signatureTimestamp(inPlayer text: String) -> Int? {
        for pattern in [#"signatureTimestamp\s*:\s*[0-9]{5,8}(?![0-9])"#, #"\bsts\s*:\s*[0-9]{5,8}(?![0-9])"#] {
            if let match = text.range(of: pattern, options: .regularExpression) {
                return Int(text[match].drop { !$0.isNumber })
            }
        }
        return nil
    }

    /// What the solver's one function is called once `solverSource` has run.
    public static let solverEntry = "__featherTubeSolve"

    /// yt-dlp's solver as one script, from its `lib` (meriyah, astring) and `core`, loaded the way its own runners load them.
    /// Until EJS 0.8 `core` read its libraries as globals and `jsc` was the function; since 0.9 (yt-dlp 2026.12.06) it asks for them
    /// with `require`, may call `structuredClone` (JavaScriptCore alone has none), and `jsc` is a module whose `default` is the
    /// function. Both load here, so updating the helper can't turn this off by itself.
    public static func solverSource(lib: String, core: String) -> String {
        """
        \(lib)
        Object.assign(globalThis, lib);
        if (typeof require === "undefined") globalThis.require = function (name) {
          const found = (lib.lib ?? lib)[name];
          if (!found) throw new Error("Missing library: " + name);
          return found;
        };
        if (typeof structuredClone === "undefined") globalThis.structuredClone = (value) => JSON.parse(JSON.stringify(value));
        \(core)
        ;globalThis.\(solverEntry) = typeof jsc === "function" ? jsc : jsc.default;
        """
    }

    /// The solver's input, as yt-dlp's `EJSBaseJCP` builds it: the full player the first time (asking for the preprocessed
    /// form back, to keep), the preprocessed one after.
    /// Only kinds with challenges are asked for (a request for `sig` fails when the player's signature function can't be found,
    /// even with nothing to solve).
    public static func solverRequest(player: String?, preprocessed: String?, n: [String], sig: [String]) -> [String: Any] {
        var requests: [[String: Any]] = []
        if !n.isEmpty { requests.append(["type": "n", "challenges": n]) }
        if !sig.isEmpty { requests.append(["type": "sig", "challenges": sig]) }
        if let preprocessed { return ["type": "preprocessed", "preprocessed_player": preprocessed, "requests": requests] }
        return ["type": "player", "player": player ?? "", "requests": requests, "output_preprocessed": true]
    }

    /// The solver's answer to `solverRequest`, or nil when any challenge is unsolved or the solver said error.
    public static func solutions(_ output: [String: Any], n: [String], sig: [String]) -> Solutions? {
        guard output["type"] as? String == "result", let responses = output["responses"] as? [[String: Any]] else { return nil }
        var index = 0
        func take(_ challenges: [String]) -> [String: String]? {
            guard !challenges.isEmpty else { return [:] }
            guard index < responses.count, responses[index]["type"] as? String == "result",
                  let data = responses[index]["data"] as? [String: Any] else { return nil }
            index += 1
            var solved: [String: String] = [:]
            for challenge in challenges {
                guard let value = data[challenge] as? String, !value.isEmpty, value != challenge else { return nil }
                solved[challenge] = value
            }
            return solved
        }
        guard let nSolved = take(n), let sigSolved = take(sig) else { return nil }
        return Solutions(n: nSolved, sig: sigSolved)
    }
}
