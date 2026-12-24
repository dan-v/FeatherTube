import Foundation
import TubeCore

/// A channel's Videos tab through YouTube's public web API: no cookies, no account context, an ephemeral session. Dates are
/// the tab's own relative ones ("3 hours ago"), with their resolution, so it's known which are approximate.
@MainActor
enum PublicChannel {
    /// The network; a test's own stands in for it.
    static var transport: any Transport = YouTubeTransport()

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    /// YouTube's plain web client, with no account.
    static let clientVersion = "2.20251020.00.00"
    static let context: [String: Any] = ["client": ["clientName": "WEB", "clientVersion": clientVersion, "hl": "en"]]
    /// A request to YouTube's web API as that client.
    static func request(_ path: String, _ payload: [String: Any] = [:]) throws -> URLRequest {
        var request = try URLRequest.youTube(path, payload, context: context)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    /// A channel page's tabs, by the browse parameter YouTube's own page sends for each.
    enum Tab: String { case videos = "EgZ2aWRlb3PyBgQKAjoA", live = "EgdzdHJlYW1z8gYECgJ6AA==", playlists = "EglwbGF5bGlzdHPyBgQKAkIA", search = "EgZzZWFyY2jyBgQKAloA" }

    /// The Live tab's first page: streams in progress, and past broadcasts as recordings; the parser skips upcoming ones. One request.
    static func streams(for channel: Channel) async throws -> [FeedVideo] {
        try await list(.live, of: channel) { let page = BrowseFeed.parse($0); return (page.videos, page.recognized) }.map { $0.listed(by: channel) }
    }

    /// The Playlists tab's first page, as YouTube orders it (its own pick, then the newest). One request.
    static func playlists(for channel: Channel) async throws -> [Playlist] {
        try await list(.playlists, of: channel) { let page = PlaylistList.parse($0); return (page.playlists, page.recognized) }
    }

    /// What a tab lists: nothing when the channel doesn't have it.
    private static func list<Entry: Sendable>(_ tab: Tab, of channel: Channel, read: @escaping @Sendable ([String: Any]) -> (entries: [Entry], recognized: Bool)) async throws -> [Entry] {
        let data = try await browse(channel, tab)
        return try await Task.detached(priority: .userInitiated) { () throws -> [Entry] in
            let response = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            if ChannelPage.lacks(tab.rawValue, response) { return [] }
            let page = read(response)
            guard page.recognized else { throw unfamiliar }
            return page.entries
        }.value
    }
    nonisolated private static let unfamiliar = AppFailure(message: "YouTube changed its channel page. Try refreshing.")

    /// The About panel, straight from its continuation: one request, with the description's links made once, off the main actor.
    static func about(for channel: Channel) async throws -> ChannelAboutPage {
        guard Channel.isValidID(channel.id) else { throw AppFailure(message: "Invalid channel.") }
        let data = try await ask("browse", ["continuation": ChannelAbout.continuation(channelID: channel.id)])
        return try await Task.detached(priority: .userInitiated) { () throws -> ChannelAboutPage in
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let about = ChannelAbout.parse(object) else { throw unfamiliar }
            return ChannelAboutPage(about: about, description: LinkedText.attributed(about.description, duration: nil))
        }.value
    }

    /// The channels and playlists YouTube mixes into a plain search, from that search's first page. Separate from the app's own
    /// video results (their request and filters are unchanged), and run beside them.
    static func searchExtras(query: String) async throws -> SearchExtras {
        let data = try await ask("search", ["query": String(query.prefix(300))], failing: "Search request failed.")
        return try await Task.detached(priority: .userInitiated) { () throws -> SearchExtras in
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return SearchExtras.parse([:]) }
            return SearchExtras.parse(object)
        }.value
    }

    /// One request to YouTube's web API, as its plain web client.
    private static func ask(_ path: String, _ fields: [String: Any], failing: String = "Channel request failed.") async throws -> Data {
        let request = try request(path, fields)
        FeedDiagnostics.record("net.public.\(path)")
        do { return try await transport.data(for: request) } catch is HTTPFailure { throw AppFailure(message: failing) }
    }
    private static func browse(_ channel: Channel, _ tab: Tab, _ fields: [String: Any] = [:]) async throws -> Data {
        guard Channel.isValidID(channel.id) else { throw AppFailure(message: "Invalid channel.") }
        return try await ask("browse", ["browseId": channel.id, "params": tab.rawValue].merging(fields) { $1 })
    }

    static func feed(for channel: Channel) async throws -> ChannelFeed {
        // One request. It once read the channel's RSS feed beside it for exact dates; the feeds have answered 404 for hours at a
        // time since December 2025, so that was a second request per channel for nothing.
        let data = try await browse(channel, .videos)
        let parsed = try await Task.detached(priority: .userInitiated) { () throws -> (String?, URL?, [FeedVideo], String?, ChannelHeader?) in
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, nil, [], nil, nil) }
            let page = ChannelPage.parse(object)
            return (page.0, page.1, page.2, BrowseFeed.parse(object).continuation, ChannelHeader.parse(object))
        }.value
        let details = Channel(id: channel.id, title: parsed.0 ?? channel.title, avatarURL: parsed.1 ?? channel.avatarURL)
        let videos = parsed.2.prefix(30).map { $0.listed(by: details) }
        var more: (@MainActor () async throws -> FeedPage)?
        if let token = parsed.3 { more = { try await continuation(token, channel: details) } }
        return ChannelFeed(channel: details, videos: Array(videos), more: more, header: parsed.4)
    }

    /// The Videos tab in another order, as its Popular or Oldest chip asks for it: one request, then pages as you scroll.
    /// Dates are YouTube's approximate ones ("9 years ago"); these aren't in the uploads feed's order, so no RSS.
    static func sortedUploads(for channel: Channel, sort: ChannelSort) async throws -> FeedPage {
        guard Channel.isValidID(channel.id) else { throw AppFailure(message: "Invalid channel.") }
        return try await continuation(ChannelSort.continuation(channelID: channel.id, sort: sort), channel: channel)
    }

    /// The channel's videos that match `query`, as its page's own search asks for them: one request, then pages as you scroll.
    static func search(_ channel: Channel, query: String) async throws -> FeedPage {
        try await page(try await browse(channel, .search, ["query": String(query.prefix(300))]), of: channel, read: { SearchResults.parseChannel($0) })
    }

    private static func continuation(_ token: String, channel: Channel, read: @escaping Reader = { BrowseFeed.parse($0) }) async throws -> FeedPage {
        try await page(try await ask("browse", ["continuation": token]), of: channel, read: read)
    }
    private typealias Reader = @Sendable ([String: Any]) -> BrowseFeed.Page
    private static func page(_ data: Data, of channel: Channel, read: @escaping Reader) async throws -> FeedPage {
        // Off the main thread, as the first page's: a few hundred KB, parsed exactly while the list is being scrolled.
        let page = try await Task.detached(priority: .userInitiated) { read(try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]) }.value
        guard page.recognized else { throw unfamiliar }
        let videos = page.videos.map { $0.listed(by: channel) }
        guard let token = page.continuation else { return FeedPage(videos: videos, more: nil) }
        return FeedPage(videos: videos) { try await continuation(token, channel: channel, read: read) }
    }

    /// The channel a typed @handle, channel ID or link names, from its page.
    static func lookUp(_ input: String) async throws -> Channel {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let url: URL
        if Channel.isValidID(raw) {
            url = URL(string: "https://www.youtube.com/channel/\(raw)/about")!
        } else if raw.range(of: "^@?[A-Za-z0-9_.-]+$", options: .regularExpression) != nil {
            url = URL(string: "https://www.youtube.com/@\(raw.hasPrefix("@") ? String(raw.dropFirst()) : raw)/about")!
        } else if let candidate = URL(string: raw), candidate.scheme == "https", ["www.youtube.com", "youtube.com"].contains(candidate.host ?? ""),
                  ["/@", "/channel/", "/c/", "/user/"].contains(where: candidate.path.hasPrefix) {
            url = candidate
        } else { throw AppFailure(message: "Enter a channel @handle or YouTube channel link.") }
        var request = URLRequest(url: url)
        // Request desktop channel metadata, matching account-context requests.
        // The default URLSession agent redirects this page to mobile markup.
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let data = try await transport.data(for: request)
        // A megabyte of page: read off the main actor.
        return try await Task.detached(priority: .userInitiated) { try channel(inPage: String(decoding: data, as: UTF8.self), input: raw) }.value
    }

    nonisolated static func channel(inPage html: String, input raw: String) throws -> Channel {
        func capture(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern), let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html) else { return nil }
            return String(html[range])
        }
        guard let id = capture("\"channelMetadataRenderer\"\\s*:\\s*\\{.*?\"externalId\"\\s*:\\s*\"(UC[A-Za-z0-9_-]{22})\"") else {
            throw AppFailure(message: "This YouTube channel could not be found.")
        }
        let name = capture("<meta property=\"og:title\" content=\"([^\"]+)\"") ?? raw
        let title = name.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
        let avatar = capture("<meta property=\"og:image\" content=\"([^\"]+)\"").flatMap(URL.init(string:))
        return Channel(id: id, title: title, avatarURL: avatar)
    }
}
