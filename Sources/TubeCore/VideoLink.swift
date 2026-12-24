import Foundation

public enum VideoLink {
    /// Only pass canonical video URLs to the resolver, never arbitrary extractor inputs.
    public static func canonicalURL(_ input: String) -> URL? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if validID(value) { return watchURL(value) }
        guard let url = URL(string: value),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        if let inner = attributed(url, host: host) { return canonicalURL(inner) }
        let id: String?
        switch host {
        case "youtu.be", "www.youtu.be": id = parts.first
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com", "www.youtube-nocookie.com":
            if parts.first == "watch", !host.contains("nocookie") {
                id = videoID(in: url)
            } else if let first = parts.first, ["live", "embed", "v"].contains(first), parts.count == 2,
                      // Embed pages that aren't a video, though their names are 11 characters too.
                      !["videoseries", "live_stream"].contains(parts[1]) {
                id = parts[1]
            } else { id = nil }
        default: id = nil
        }
        guard let id, validID(id) else { return nil }
        return watchURL(id)
    }

    /// What a line typed or pasted in the search field asks for. A bare ID stays a search: plenty of words are 11 letters.
    public enum SearchInput: Equatable, Sendable {
        case video, shorts, playlist(String), channel(String), search(String)
    }
    /// A YouTube link typed without its scheme (`youtu.be/ID`, `www.youtube.com/watch?v=ID`), as a browser's address bar
    /// takes it; anything else as it was.
    public static func withScheme(_ input: String) -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains("://"), !value.contains(" ") else { return value }
        let host = value.prefix { $0 != "/" && $0 != "?" }.lowercased()
        let hosts = ["youtu.be", "www.youtu.be", "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com",
                     "youtube-nocookie.com", "www.youtube-nocookie.com"]
        return hosts.contains(host) && value.count > host.count ? "https://" + value : value
    }

    /// The page of the channel whose handle this is, with or without its @: 3 to 30 letters, digits, dots, dashes and underscores.
    public static func handleLink(_ text: String) -> String? {
        let name = text.hasPrefix("@") ? String(text.dropFirst()) : text
        guard name.range(of: "^[\\p{L}\\p{M}\\p{N}._·-]{3,30}$", options: .regularExpression) != nil else { return nil }
        return "https://www.youtube.com/@" + name
    }

    public static func searchInput(_ input: String) -> SearchInput {
        let value = withScheme(input)
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host?.lowercased(), host == "youtu.be" || host == "www.youtu.be" || host.hasSuffix(".youtube.com") || host == "youtube.com"
                || host == "youtube-nocookie.com" || host == "www.youtube-nocookie.com" else { return .search(value) }
        if canonicalURL(value) != nil { return .video }
        let parts = url.path.split(separator: "/").map(String.init)
        if isShortsPath(url.path) { return .shorts }
        if parts.first == "playlist", let list = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "list" })?.value,
           list.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil { return .playlist(list) }
        if parts.first == "channel", parts.count >= 2, Channel.isValidID(parts[1]) { return .channel(parts[1]) }
        // The rest as a link handed to the app reads them (`Route(youTubeLink:)`): a list with no video, a results page, an
        // old /c/ or /user/ link or a handle (searched for, which finds the channel).
        switch Route(youTubeLink: value) {
        case .playlist(let list): return .playlist(list)
        case .channel(let id, _): return .channel(id)
        case .search(let query, _): return .search(query)
        default: return .search(value)
        }
    }

    /// A Shorts destination as emitted by a YouTube renderer or listing.
    public static func isShortsDestination(_ input: String) -> Bool {
        if input.hasPrefix("/shorts/") { return true }
        // Most renderer destinations are relative watch paths; avoid parsing those.
        guard input.contains("shorts") || input.contains("%"),
              let components = URLComponents(string: input) else { return false }
        if let host = components.host?.lowercased() {
            guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { return false }
        } else {
            guard components.scheme == nil, input.hasPrefix("/") else { return false }
        }
        return isShortsPath(components.path)
    }

    private static func isShortsPath(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        return path.drop(while: { $0 == "/" }).split(separator: "/", maxSplits: 1).first == "shorts"
    }

    /// A disguised Short: square or vertical, and three minutes or less.
    public static func isShortsShaped(width: Int, height: Int, duration: Double) -> Bool {
        height >= width && duration <= 180
    }

    /// The `v` of a watch URL.
    public static func videoID(in url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
    }

    /// A shared link's start time: `t`/`start` as seconds ("42", "42s") or "1h2m3s"; nil if absent or invalid.
    public static func startTime(_ input: String) -> Double? {
        guard let components = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let fragment = components.fragment.flatMap { URLComponents(string: "?" + $0)?.queryItems } ?? []
        guard let raw = ((components.queryItems ?? []) + fragment).first(where: { ["t", "start"].contains($0.name) })?.value?.lowercased(),
              !raw.isEmpty else { return nil }
        if raw.range(of: "^[0-9]+(\\.[0-9]+)?s?$", options: .regularExpression) != nil {
            let seconds = Double(raw.hasSuffix("s") ? String(raw.dropLast()) : raw) ?? 0
            return seconds > 0 && seconds < 1e11 ? seconds : nil
        }
        // The last number's "s" may be left off ("1m30").
        guard raw.range(of: "^([0-9]+h)?([0-9]+m)?([0-9]+s?)?$", options: .regularExpression) != nil else { return nil }
        var total = 0.0, number = ""
        for character in raw {
            if character.isNumber { number.append(character); continue }
            guard let value = Double(number) else { return nil }
            total += value * (character == "h" ? 3600 : character == "m" ? 60 : 1)
            number = ""
        }
        if let rest = Double(number) { total += rest }
        return total > 0 && total < 1e11 ? total : nil
    }

    /// A shared `attribution_link`: the YouTube link it wraps (its `u`, a path on youtube.com).
    public static func attributed(_ url: URL, host: String) -> String? {
        guard host == "youtube.com" || host.hasSuffix(".youtube.com"), url.path == "/attribution_link",
              let inner = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "u" })?.value,
              inner.hasPrefix("/"), !inner.hasPrefix("//") else { return nil }
        return "https://www.youtube.com" + inner
    }

    /// Eleven of A-Z, a-z, 0-9, _ and -. Asked of every saved video, so it reads bytes rather than run a regular expression.
    static func validID(_ value: String) -> Bool {
        let bytes = value.utf8
        return bytes.count == 11 && bytes.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "_"), UInt8(ascii: "-"): true
            default: false
            }
        }
    }
    private static func watchURL(_ id: String) -> URL {
        URL(string: "https://www.youtube.com/watch?v=\(id)")!
    }
}
