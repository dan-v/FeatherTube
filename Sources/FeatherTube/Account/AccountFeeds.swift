import Foundation
import TubeCore

/// The lists read as the account, or as nobody when signed out: one or a few requests each, instead of a helper process.
extension YouTubeAccount {
    /// Videos read so far, none when the list is truly empty, and where the next page starts, for feeds that load more as you scroll.
    struct Paged: Sendable {
        let videos: [FeedVideo]
        let continuation: String?
        /// A playlist's title, owner and count, from its first page.
        var details: PlaylistDetails? = nil
    }

    /// Videos so far, after each page, so a feed can show its first page while later ones load.
    typealias Progress = @MainActor ([FeedVideo]) -> Void

    /// Latest or Home. `reachingBack`: on past `limit`, as far as `FeedMerge.limit`, until the oldest dated video is older than this
    /// (Latest after time away, so nothing between the last refresh and the newest hundred is missing).
    static func browseFeed(_ id: String, limit: Int, pages: Int = 6, reachingBack: Double? = nil, progress: Progress? = nil) async throws -> Paged {
        try await paged(first: ["browseId": id], limit: limit, pages: pages, reachingBack: reachingBack, progress: progress) { BrowseFeed.parse($0) }
    }

    /// Video results only (the search "type: video" filter).
    static func search(_ query: String, limit: Int, pages: Int = 6, filter: SearchFilter = SearchFilter(), progress: Progress? = nil) async throws -> Paged {
        try await paged("search", first: ["query": query, "params": filter.params], limit: limit, pages: pages, progress: progress) { SearchResults.parse($0) }
    }

    /// The first page of Watch Later or of the account's history that has videos; later pages come from `nextPage`.
    static func accountList(watchLater: Bool) async throws -> Paged {
        try await paged(first: ["browseId": watchLater ? "VLWL" : "FEhistory"], limit: 2000, pages: 4, stopAfterVideos: true) { AccountList.parse($0) }
    }

    /// One playlist's videos; later pages come from `nextPage`.
    static func playlist(id: String) async throws -> Paged {
        guard Playlist.validID(id) else { throw AppFailure(message: "Invalid playlist.") }
        return try await paged(first: ["browseId": "VL" + id], limit: 200, pages: 1, details: { PlaylistDetails.parse($0) }) { AccountList.parse($0) }
    }

    /// The next page of any of these.
    static func nextPage(path: String, continuation: String, search: Bool, account: Bool = false) async throws -> Paged {
        try await paged(path, first: ["continuation": continuation], limit: 2000, pages: 4, stopAfterVideos: true) {
            account ? AccountList.parse($0) : search ? SearchResults.parse($0) : BrowseFeed.parse($0)
        }
    }

    /// A page in a form the reader doesn't know: neither an empty list nor the end of one.
    private static let unfamiliar = AppFailure(message: "YouTube changed how it sends this list. Try refreshing.")

    private static func paged(_ path: String = "browse", first: [String: Any], limit: Int, pages: Int, reachingBack: Double? = nil, progress: Progress? = nil,
                              stopAfterVideos: Bool = false, details readDetails: (@Sendable ([String: Any]) -> PlaylistDetails?)? = nil,
                              parse: @escaping @Sendable ([String: Any]) -> BrowseFeed.Page) async throws -> Paged {
        let epoch = PremiumSession.generation
        var payload = first
        var usedTokens = Set((first["continuation"] as? String).map { [$0] } ?? [])
        var videos: [FeedVideo] = [], seen = Set<String>(), next: String?, details: PlaylistDetails?
        for index in 0..<pages {
            try PremiumSession.check(epoch)
            let readsDetails = index == 0 ? readDetails : nil
            let page: BrowseFeed.Page, found: PlaylistDetails?
            do {
                (page, found) = try await client.ask(path, payload) { (parse($0), readsDetails?($0)) }
                guard page.recognized else {
                    // A playlist that's private or gone has no title either.
                    throw readsDetails != nil && found == nil ? AppFailure(message: "YouTube doesn’t show this playlist. It may be private or deleted.") : unfamiliar
                }
            } catch {
                try Task.checkCancellation()
                try PremiumSession.check(epoch)
                // Home and Search show pages as they come: what's here stays, and scrolling asks for the rest again. Latest, which
                // doesn't, would take a part for everything new.
                guard progress != nil, !videos.isEmpty, !(error is SessionRejected || error is CancellationError) else { throw error }
                break
            }
            if index == 0 { details = found }
            videos += page.videos.filter { seen.insert($0.id).inserted }
            next = page.continuation.flatMap { usedTokens.insert($0).inserted ? $0 : nil }
            // A continuation may contain only hidden cards. Look past a few such pages
            // without fetching extra pages once visible videos are available.
            if stopAfterVideos && !videos.isEmpty { break }
            // The limit bounds the cache; a near-full page is not worth another round trip, unless it hasn't reached back far enough.
            guard FeedMerge.readsOn(videos, limit: limit, reachingBack: reachingBack), let token = next, index + 1 < pages else { break }
            try Task.checkCancellation()
            if let progress { progress(Array(videos.prefix(limit))) }
            payload = ["continuation": token]
        }
        let kept = reachingBack == nil ? limit : max(limit, FeedMerge.limit)
        return Paged(videos: Array(videos.prefix(kept)), continuation: next, details: details)
    }

    /// For a subscriptions list that isn't known to be whole: any channel a part left out would be taken as unsubscribed.
    static let partOfSubscriptions = AppFailure(message: "YouTube didn’t send all of your subscriptions. Your current channel list was kept.")

    /// The account's subscribed channels, all of them. Two hundred pages are only a stop for a list without an end.
    static func subscriptions() async throws -> [Channel] {
        guard PremiumSession.read() != nil else { throw SessionRejected() }
        let epoch = PremiumSession.generation
        var found: [Channel] = [], payload: [String: Any] = ["browseId": "FEchannels"], seen = Set<String>(), usedTokens = Set<String>()
        for _ in 0..<200 {
            try PremiumSession.check(epoch)
            let page = try await client.ask("browse", payload) { SubscriptionList.parse($0) }
            guard page.recognized else { throw unfamiliar }
            found += page.channels.filter { seen.insert($0.id).inserted }
            guard let token = page.continuation else { return found }
            guard usedTokens.insert(token).inserted else { break }
            payload = ["continuation": token]
        }
        throw partOfSubscriptions
    }
}
