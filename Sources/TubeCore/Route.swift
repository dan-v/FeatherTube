import Foundation

/// A channel page's tabs, as its segmented control shows them.
public enum ChannelTab: String, CaseIterable, Hashable, Sendable {
    case videos, live, playlists, about
}

/// Somewhere the app can go: a page, or a video to watch.
///
/// The library's current page is held in *page form* (`page`): a channel without a tab, Search without a query. The details a
/// route can carry (a channel's tab, a search's words and filters, a video's start time) are what a link, a command or the
/// harness asks for; opening the route applies them, and the page they open keeps them in its own state as before.
public enum Route: Hashable, Sendable {
    case latest, home, watchLater, history
    /// Every channel followed, alphabetical: the sidebar lists only the few with the newest uploads.
    case channels
    case playlist(String)
    /// `tab` nil is the channel's Videos tab.
    case channel(String, tab: ChannelTab? = nil)
    /// An empty query is the Search page as it stands: the last results.
    case search(query: String = "", filter: SearchFilter = SearchFilter())
    /// Not a page: opening it plays the video, over whichever page is current.
    case watch(String, time: Double? = nil)

    /// Pages reached by name, in the order the sidebar lists them.
    public static let named: [Route] = [.latest, .home, .watchLater, .history, .channels]

    /// Without the details: the page itself, which is what navigation history and the library's selection keep.
    public var page: Route {
        switch self {
        case .channel(let id, _): .channel(id)
        case .search: .search()
        default: self
        }
    }

    /// The string the library keys a page's caches by, and the app's selection was before it was typed. Stable: saved state and
    /// scripts use it. A channel is its bare ID (channel IDs start with UC, so they can't collide with a name).
    public var pageKey: String {
        switch self {
        case .latest: "latest"
        case .home: "home"
        case .watchLater: "watchLater"
        case .history: "history"
        case .channels: "channels"
        case .search: "search"
        case .playlist(let id): Playlist(id: id, title: "").page
        case .channel(let id, _): id
        case .watch(let id, _): "watch:" + id
        }
    }

    /// A page from its key, as the app named pages before routes; nil for anything it doesn't know.
    public init?(pageKey key: String) {
        if let named = Self.named.first(where: { $0.pageKey == key }) { self = named; return }
        if key == "search" { self = .search(); return }
        if Playlist.isPage(key) {
            let id = String(key.dropFirst("playlist:".count))
            guard Playlist.validID(id) else { return nil }
            self = .playlist(id); return
        }
        if Channel.isValidID(key) { self = .channel(key); return }
        return nil
    }

    /// A page saved before (or by) this version: an old page string or a route's `description`. Anything unreadable, or a
    /// video, which isn't a page, is Latest.
    public static func restoring(_ stored: String?) -> Route {
        guard let stored, let route = Route(stored), !route.isWatch else { return .latest }
        return route.page
    }

    public var channelID: String? { if case .channel(let id, _) = self { id } else { nil } }
    public var playlistID: String? { if case .playlist(let id) = self { id } else { nil } }
    public var isSearch: Bool { if case .search = self { true } else { false } }
    public var isWatch: Bool { if case .watch = self { true } else { false } }
}

// MARK: Text form

/// One line per route, for saved state and the development harness: a page key (`latest`, `playlist:PL…`),
/// with details as a query: `channel:UC…?tab=live`, `search?q=lofi&uploaded=week&length=long`, `watch:dQw4w9WgXcQ?t=42`.
/// Every old page string reads as the same page.
extension Route: CustomStringConvertible, LosslessStringConvertible {
    public var description: String {
        var items: [URLQueryItem] = []
        let head: String
        switch self {
        case .channel(let id, let tab):
            head = "channel:" + id
            if let tab, tab != .videos { items.append(URLQueryItem(name: "tab", value: tab.rawValue)) }
        case .search(let query, let filter):
            head = "search"
            if !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
            if filter.uploaded != .any { items.append(URLQueryItem(name: "uploaded", value: Self.name(filter.uploaded))) }
            if filter.length != .any { items.append(URLQueryItem(name: "length", value: Self.name(filter.length))) }
        case .watch(let id, let time):
            head = "watch:" + id
            if let time { items.append(URLQueryItem(name: "t", value: Self.seconds(time))) }
        default: head = pageKey
        }
        guard !items.isEmpty else { return head }
        var components = URLComponents()
        components.queryItems = items
        return head + "?" + (components.percentEncodedQuery ?? "")
    }

    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let head = String(parts[0])
        var fields: [String: String] = [:]
        if parts.count == 2 {
            guard let items = URLComponents(string: "?" + parts[1])?.queryItems else { return nil }
            for item in items { if let value = item.value { fields[item.name] = value } }
        }
        if head.hasPrefix("channel:") {
            let id = String(head.dropFirst("channel:".count))
            guard Channel.isValidID(id) else { return nil }
            let tab = fields["tab"].flatMap(ChannelTab.init(rawValue:))
            if fields["tab"] != nil && tab == nil { return nil }
            self = .channel(id, tab: tab == .videos ? nil : tab)
        } else if head.hasPrefix("watch:") {
            let id = String(head.dropFirst("watch:".count))
            guard VideoLink.validID(id) else { return nil }
            self = .watch(id, time: fields["t"].flatMap { VideoLink.startTime("?t=" + $0) })
        } else if head == "search" {
            var filter = SearchFilter()
            if let value = fields["uploaded"] {
                guard let uploaded = SearchFilter.Uploaded.allCases.first(where: { Self.name($0) == value }) else { return nil }
                filter.uploaded = uploaded
            }
            if let value = fields["length"] {
                guard let length = SearchFilter.Length.allCases.first(where: { Self.name($0) == value }) else { return nil }
                filter.length = length
            }
            self = .search(query: fields["q"] ?? "", filter: filter)
        } else if let page = Route(pageKey: head), parts.count == 1 {
            self = page
        } else { return nil }
    }

    private static func name<Value>(_ value: Value) -> String { String(describing: value) }
    /// Whole seconds without a decimal point, which is how links write them.
    static func seconds(_ time: Double) -> String {
        time.rounded() == time && abs(time) < 1e15 ? String(Int(time)) : String(time)
    }
}

/// Saved as its text form, so an old page string decodes as the page it named.
extension Route: Codable {
    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let route = Route(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a route: \(text)"))
        }
        self = route
    }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

// MARK: Links

extension Route {
    /// A YouTube web link: a video (with its start time), a playlist, a channel (with its tab), a search's results, or a handle,
    /// which is searched for (resolving it takes a request). Nil for anything else, Shorts included.
    public init?(youTubeLink input: String) {
        let value = VideoLink.withScheme(input)
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host?.lowercased(),
              host == "youtu.be" || host == "www.youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
                || host == "youtube-nocookie.com" || host == "www.youtube-nocookie.com" else { return nil }
        if let inner = VideoLink.attributed(url, host: host) { self.init(youTubeLink: inner); return }
        if let video = VideoLink.canonicalURL(value), let id = VideoLink.videoID(in: video) {
            self = .watch(id, time: VideoLink.startTime(value)); return
        }
        let parts = url.path.split(separator: "/").map(String.init)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let list = query.first(where: { $0.name == "list" })?.value.flatMap { $0.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil ? $0 : nil }
        switch parts.first {
        // A playlist's embed, or a watch link with a list and no video: the playlist.
        case "embed" where parts.count == 2 && parts[1] == "videoseries", "watch":
            guard let list else { return nil }
            self = .playlist(list)
        case "c", "user":
            guard parts.count >= 2, !parts[1].isEmpty else { return nil }
            self = .search(query: parts[1])
        case "playlist":
            guard let list = query.first(where: { $0.name == "list" })?.value,
                  list.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
            self = .playlist(list)
        case "channel":
            guard parts.count >= 2, Channel.isValidID(parts[1]) else { return nil }
            let tab: ChannelTab? = switch parts.count > 2 ? parts[2] : "" {
            case "streams", "live": .live
            case "playlists": .playlists
            case "about": .about
            default: nil
            }
            self = .channel(parts[1], tab: tab)
        case "results":
            // A form's query: `+` is a space.
            let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems ?? []
            guard let words = encoded.first(where: { $0.name == "search_query" || $0.name == "q" })?.value?
                .replacingOccurrences(of: "+", with: " ").removingPercentEncoding?
                .trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return nil }
            self = .search(query: words)
        case let first? where first.hasPrefix("@"):
            self = .search(query: first)
        default: return nil
        }
    }

    /// A link handed to the app: its own scheme (`feathertube://?v=ID&t=42`, or `feathertube://open?url=<YouTube link>`), or a
    /// YouTube web link as above.
    public init?(deepLink url: URL) {
        // Handed over by the system, a link always has its scheme; only typing leaves it off.
        guard url.scheme != nil else { return nil }
        guard let scheme = url.scheme?.lowercased(), Self.schemes.contains(scheme) else {
            self.init(youTubeLink: url.absoluteString); return
        }
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let nested = fields.first(where: { $0.name == "url" })?.value, let route = Route(youTubeLink: nested) {
            // A nested link not percent-encoded hands its `&t=` to this one: the time is still the video's.
            if case .watch(let id, nil) = route,
               let time = fields.first(where: { ["t", "start"].contains($0.name) })?.value.flatMap({ VideoLink.startTime("?t=" + $0) }) {
                self = .watch(id, time: time); return
            }
            self = route; return
        }
        guard let id = fields.first(where: { $0.name == "v" })?.value, VideoLink.validID(id) else { return nil }
        let time = fields.first { ["t", "start"].contains($0.name) }?.value.flatMap { VideoLink.startTime("?t=" + $0) }
        self = .watch(id, time: time)
    }

    /// Links saved under the earlier name keep working.
    static let schemes = ["feathertube", EarlierName.scheme]

    /// A video's watch link, with its start time; what the player opens. Nil for a page.
    public var watchURL: URL? {
        guard case .watch(let id, let time) = self else { return nil }
        var components = URLComponents(string: "https://www.youtube.com/watch")!
        components.queryItems = [URLQueryItem(name: "v", value: id)] + (time.map { [URLQueryItem(name: "t", value: Self.seconds($0))] } ?? [])
        return components.url
    }
}
