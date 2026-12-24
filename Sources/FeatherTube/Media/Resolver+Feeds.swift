import Foundation
import TubeCore

/// Listings: a direct read first where one exists, with the helper as the fallback.
extension Resolver: FeedResolving {
    func direct<T>(_ kind: String, _ load: () async throws -> T) async throws -> T? {
        let started = Date()
        defer { FeedDiagnostics.recordDuration("read." + kind, since: started) }
        do {
            let value = try await load(); try Task.checkCancellation()
            FeedDiagnostics.record("direct." + kind); return value
        } catch {
            if error is CancellationError { throw error }
            try Task.checkCancellation()
            let ns = error as NSError
            FeedDiagnostics.record("fallback." + kind + "." + (ns.domain == NSURLErrorDomain || ns.domain == NSPOSIXErrorDomain ? "network" : "response"))
            // The helper would hit the same network.
            if FailureMessage.isUnreachable(domain: ns.domain, code: ns.code) { throw AppFailure(message: FailureMessage.unreachable) }
            if let rejected = error as? SessionRejected {
                directSessionRejected = true
                // The helper would only say the same thing ten seconds later.
                if rejected.certain { throw error }
            }
            // The list the helper brings looks like any other, so this is the one place it can be seen.
            FailureLog.note("Reading \(kind) without the helper", error)
            return nil
        }
    }

    /// An account listing from the helper. With a session the direct read found signed out, the helper reads it as
    /// empty and still succeeds, or fails in its own words: neither should replace a feed or be what you're told.
    private func accountListing(_ arguments: [String]) async throws -> ChannelListing {
        do {
            let found = try await listing(try await run(arguments, authenticated: true))
            if directSessionRejected, found.entries?.isEmpty != false { throw SessionRejected() }
            return found
        } catch where directSessionRejected && !(error is CancellationError) { throw SessionRejected() }
    }

    /// Thousands of entries of JSON at most: decode it off the main actor.
    private func listing(_ data: Data) async throws -> ChannelListing {
        try await Task.detached(priority: .userInitiated) { try JSONDecoder().decode(ChannelListing.self, from: data) }.value
    }

    func channelFeed(for channel: Channel) async throws -> ChannelFeed {
        // Public and cookieless, like the helper path; any failure falls back to it.
        if let feed = try await direct("channel", { try await PublicChannel.feed(for: channel) }), !feed.videos.isEmpty { return feed }
        return try await helperChannelFeed(for: channel)
    }

    private func helperChannelFeed(for channel: Channel) async throws -> ChannelFeed {
        FeedDiagnostics.record("helper.channel")
        let data = try await run(["--flat-playlist", "--playlist-end", "12", "--dump-single-json", "--", channel.videosURL.absoluteString])
        let feed = try await listing(data)
        // The same channel response includes its avatar. Do not mistake a wide
        // banner for artwork or issue a second channel lookup just for the image.
        let avatar = feed.thumbnails?.first { $0.id == "avatar_uncropped" }?.url
            ?? feed.thumbnails?.last { ($0.width ?? 0) > 0 && $0.width == $0.height }?.url
        let details = Channel(id: channel.id, title: feed.channel.flatMap { $0.isEmpty ? nil : $0 } ?? channel.title,
                              avatarURL: avatar ?? channel.avatarURL)
        return ChannelFeed(channel: details, videos: Self.parseVideos(feed, fallbackChannel: details))
    }

    func subscriptionVideos() async throws -> [FeedVideo] { try await subscriptionVideos(since: nil) }

    /// `since`: the last refresh. After a long time away the newest hundred don't reach back to it, so more pages are read, up to the
    /// 300 Latest keeps (an hour's margin for YouTube's rounded "3 hours ago").
    func subscriptionVideos(since: Date?) async throws -> [FeedVideo] {
        // Direct signed-in read first; any failure or implausibly short result uses the helper as before.
        let back = since.map { $0.timeIntervalSince1970 - 3600 }
        if let page = try await direct("latest", { try await YouTubeAccount.browseFeed("FEsubscriptions", limit: 100, pages: 10, reachingBack: back) }),
           !page.videos.isEmpty { return page.videos }
        // The helper is told how many before it starts: a hundred cover a day, and after longer it's all that Latest keeps.
        let days = since.map { Date().timeIntervalSince($0) / 86_400 } ?? 0
        return try await helperSubscriptionVideos(recommended: false, limit: days > 1 ? FeedMerge.limit : 100)
    }

    private func helperSubscriptionVideos(recommended: Bool, limit: Int = 100) async throws -> [FeedVideo] {
        FeedDiagnostics.record(recommended ? "helper.home" : "helper.latest")
        return Self.parseVideos(try await accountListing(["--flat-playlist", "--playlist-end", String(limit), "--extractor-args", "youtubetab:approximate_date",
                                                          "--dump-single-json", "--", recommended ? "https://www.youtube.com/feed/recommended" : "https://www.youtube.com/feed/subscriptions"]))
    }

    func homePage(progress: @escaping YouTubeAccount.Progress) async throws -> FeedPage {
        if let first = try await direct("home", { try await YouTubeAccount.browseFeed("FEwhat_to_watch", limit: 300, pages: 2, progress: progress) }),
           !first.videos.isEmpty { return Self.feedPage(first, path: "browse", search: false) }
        return FeedPage(videos: try await helperSubscriptionVideos(recommended: true), more: nil)
    }

    func searchPage(query: String, filter: SearchFilter, progress: @escaping YouTubeAccount.Progress) async throws -> FeedPage {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 300 else { throw AppFailure(message: "Enter a search of 300 characters or fewer.") }
        // No results is an answer; only a form the reader doesn't know falls back to the helper.
        if let first = try await direct("search", { try await YouTubeAccount.search(query, limit: 300, pages: 2, filter: filter, progress: progress) }) {
            return Self.feedPage(first, path: "search", search: true)
        }
        // The helper can't apply these, and unfiltered results under a filter would be wrong.
        guard filter == SearchFilter() else { throw AppFailure(message: "Couldn’t apply search filters right now.") }
        return FeedPage(videos: try await helperSearchVideos(query: query), more: nil)
    }

    private static func feedPage(_ paged: YouTubeAccount.Paged, path: String, search: Bool, account: Bool = false) -> FeedPage {
        guard let token = paged.continuation else { return FeedPage(videos: paged.videos, more: nil) }
        return FeedPage(videos: paged.videos) { @MainActor in
            let next = try await YouTubeAccount.nextPage(path: path, continuation: token, search: search, account: account)
            return feedPage(next, path: path, search: search, account: account)
        }
    }

    /// No helper behind it: it would ask YouTube the same thing, a process a page and every page from the first.
    func channelSearchPage(channel: Channel, query: String) async throws -> FeedPage { try await PublicChannel.search(channel, query: query) }

    func playlistPage(id: String) async throws -> FeedPage {
        let paged = try await YouTubeAccount.playlist(id: id)
        var page = Self.feedPage(paged, path: "browse", search: false, account: true)
        page.details = paged.details
        return page
    }

    func watchLaterPage() async throws -> FeedPage {
        if let first = try await direct("watch_later", { try await YouTubeAccount.accountList(watchLater: true) }) {
            return Self.feedPage(first, path: "browse", search: false, account: true)
        }
        return try await helperWatchLaterPage()
    }
    private func helperWatchLaterPage(start: Int = 1) async throws -> FeedPage {
        FeedDiagnostics.record("helper.watch_later")
        let found = try await accountListing(["--flat-playlist", "--playlist-start", String(start), "--playlist-end", String(start + 99), "--dump-single-json", "--", "https://www.youtube.com/playlist?list=WL"])
        var result = FeedPage(videos: Self.parseVideos(found), more: nil)
        if found.entries?.count == 100 { result.more = { [self] in try await self.helperWatchLaterPage(start: start + 100) } }
        return result
    }

    private func helperSearchVideos(query: String) async throws -> [FeedVideo] {
        FeedDiagnostics.record("helper.search")
        let data = try await run(["--flat-playlist", "--playlist-end", "50", "--extractor-args", "youtubetab:approximate_date",
                                  "--dump-single-json", "--", "ytsearch50:\(query)"], authenticated: PremiumSession.read() != nil)
        return Self.parseVideos(try await listing(data))
    }

    func accountHistory() async throws -> FeedPage {
        // An empty list is real; only a form the reader doesn't know goes to the helper.
        if let page = try await direct("history", { try await YouTubeAccount.accountList(watchLater: false) }) {
            return Self.feedPage(page, path: "browse", search: false, account: true)
        }
        FeedDiagnostics.record("helper.history")
        // Keep watch-recency order. Upload timestamps do not order account history.
        return FeedPage(videos: Self.parseVideos(try await accountListing(["--flat-playlist", "--playlist-end", "100", "--extractor-args", "youtubetab:approximate_date",
                                                          "--dump-single-json", "--", "https://www.youtube.com/feed/history"])), more: nil)
    }

    private static func parseVideos(_ listing: ChannelListing, fallbackChannel: Channel? = nil) -> [FeedVideo] {
        var seen = Set<String>()
        return (listing.entries ?? []).compactMap { entry in
            guard let rawID = entry.id, let title = entry.title, !title.isEmpty,
                  ![entry.url, entry.webpage_url].compactMap({ $0 }).contains(where: VideoLink.isShortsDestination),
                  let url = VideoLink.canonicalURL(entry.url ?? entry.webpage_url ?? rawID),
                  let id = VideoLink.videoID(in: url),
                  seen.insert(id).inserted else { return nil }
            let rawChannel = fallbackChannel?.id ?? entry.channel_id ?? ""
            let channelID = Channel.isValidID(rawChannel) ? rawChannel : ""
            return FeedVideo(id: id, title: title, channelID: channelID,
                             channelTitle: fallbackChannel?.title ?? entry.channel ?? entry.uploader ?? "YouTube",
                             duration: entry.duration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
                             timestamp: entry.timestamp)
        }
    }

    func accountSubscriptions() async throws -> [Channel] {
        if let channels = try await direct("subscriptions", { try await YouTubeAccount.subscriptions() }), !channels.isEmpty { return channels }
        FeedDiagnostics.record("helper.subscriptions")
        // It stops at the limit without a word, so as many as that may be a part.
        let limit = 10_000
        let entries = try await accountListing(["--flat-playlist", "--playlist-end", String(limit), "--dump-single-json", "--", "https://www.youtube.com/feed/channels"]).entries ?? []
        guard entries.count < limit else { throw YouTubeAccount.partOfSubscriptions }
        return entries.compactMap { entry in
            guard let id = entry.id, let title = entry.title,
                  Channel.isValidID(id) else { return nil }
            return Channel(id: id, title: title, avatarURL: entry.thumbnails?.last?.url)
        }
    }

    func refreshCredentials() async throws {
        _ = try await run(["--flat-playlist", "--playlist-end", "1", "--print", "%(id)s", "--", "https://www.youtube.com/feed/channels"], authenticated: true)
    }
}

private struct ChannelListing: Decodable, Sendable {
    let channel: String?
    let thumbnails: [Thumbnail]?
    let entries: [Entry]?
    struct Entry: Decodable, Sendable {
        let id: String?
        let title: String?
        let url: String?
        let webpage_url: String?
        let duration: Double?
        let timestamp: Double?
        let channel_id: String?
        let channel: String?
        let uploader: String?
        let thumbnails: [Thumbnail]?
    }
    struct Thumbnail: Decodable, Sendable { let url: URL; let id: String?; let width: Int?; let height: Int? }
}
