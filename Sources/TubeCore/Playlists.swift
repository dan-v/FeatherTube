import Foundation

/// A playlist, as a link, a channel's Playlists tab or search results name it. Read only: nothing here can change it.
public struct Playlist: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    /// YouTube's own wording, such as "12 videos".
    public let count: String?
    public let thumbnailURL: URL?
    /// Who made it, when a listing says (search results); a channel's own playlists leave it out.
    public let owner: String?
    public init(id: String, title: String, count: String? = nil, thumbnailURL: URL? = nil, owner: String? = nil) {
        self.id = id; self.title = title; self.count = count; self.thumbnailURL = thumbnailURL; self.owner = owner
    }

    private static let prefix = "playlist:"
    /// A playlist's page in the app's navigation; it can't collide with a channel, whose IDs start with UC.
    public var page: String { Self.prefix + id }
    public static func isPage(_ page: String) -> Bool { page.hasPrefix(prefix) }
    public static func validID(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9_-]{2,64}$", options: .regularExpression) != nil }
}

/// A page of playlist lockups: a channel's Playlists tab (and once the account's playlists page, FEplaylist_aggregation, read
/// until 2026-12-16). Watch Later has its own page in the app, so it isn't listed again.
public enum PlaylistList {
    public static func parse(_ response: [String: Any]) -> (playlists: [Playlist], continuation: String?, recognized: Bool) {
        var items: [NSDictionary] = [], token: String?
        let containers = ["onResponseReceivedActions", "contents"]
        Lockups.scanPage(response, containers: containers, items: ["lockupViewModel"], skipping: [], into: &items, continuation: &token)
        var seen = Set<String>()
        let playlists = items.compactMap { item -> Playlist? in
            guard let playlist = item["lockupViewModel"].flatMap(playlist), playlist.id != "WL", seen.insert(playlist.id).inserted else { return nil }
            return playlist
        }
        let isEmpty = playlists.isEmpty && Lockups.isEmpty(response, containers: containers, skipping: [], rows: items) { row in
            // Courses are listed among them, and aren't playlists here.
            let type = Lockups.path(row, "lockupViewModel", "contentType") as? String
            return type.map { $0 != playlistType } == true || Lockups.path(row, "lockupViewModel", "contentId") as? String == "WL"
        }
        return (playlists, token, BrowseFeed.recognized(response) && (!playlists.isEmpty || isEmpty))
    }
    private static let playlistType = "LOCKUP_CONTENT_TYPE_PLAYLIST"

    /// One playlist lockup, the same on a channel's Playlists tab and in search results.
    static func playlist(_ lockup: Any) -> Playlist? {
        guard Lockups.path(lockup, "contentType") as? String == playlistType,
              let id = Lockups.path(lockup, "contentId") as? String, Playlist.validID(id),
              let title = Lockups.path(lockup, "metadata", "lockupMetadataViewModel", "title", "content") as? String, !title.isEmpty else { return nil }
        let picture = Lockups.path(lockup, "contentImage", "collectionThumbnailViewModel", "primaryThumbnail", "thumbnailViewModel")
        let overlays = picture.flatMap { Lockups.path($0, "overlays") } as? [[String: Any]] ?? []
        let badges = overlays.flatMap { Lockups.path($0, "thumbnailOverlayBadgeViewModel", "thumbnailBadges") as? [[String: Any]] ?? [] }
        let count = badges.compactMap { Lockups.path($0, "thumbnailBadgeViewModel", "text") as? String }.first
        // The largest listed image; a playlist's stop short of the 640 px a video card asks for.
        let sources = picture.flatMap { Lockups.path($0, "image", "sources") } as? [[String: Any]] ?? []
        let largest = sources.max { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }?["url"] as? String
        // Search rows lead with the maker ("Julie K · Playlist"); a channel's own rows say only "Playlist".
        let rows = Lockups.path(lockup, "metadata", "lockupMetadataViewModel", "metadata", "contentMetadataViewModel", "metadataRows") as? [[String: Any]]
        let lead = (rows?.first?["metadataParts"] as? [[String: Any]] ?? []).compactMap { Lockups.path($0, "text", "content") as? String }
        let owner = lead.first { !["Playlist", "Mix", "Course", "Podcast", "View full playlist"].contains($0) && !$0.hasPrefix("Updated") && !$0.isEmpty }
        return Playlist(id: id, title: title, count: count, thumbnailURL: largest.flatMap(URL.init(string:)), owner: owner)
    }
}

/// The account's channels page (FEchannels), in the older renderer form YouTube still uses for it.
public enum SubscriptionList {
    public static func parse(_ response: [String: Any]) -> (channels: [Channel], continuation: String?, recognized: Bool) {
        var items: [NSDictionary] = [], token: String?
        Lockups.scanPage(response, containers: ["onResponseReceivedActions", "contents"], items: ["channelRenderer", "gridChannelRenderer"], skipping: [], into: &items, continuation: &token)
        var seen = Set<String>()
        let channels = items.compactMap { item -> Channel? in
            guard let renderer = item["channelRenderer"] ?? item["gridChannelRenderer"],
                  let id = Lockups.path(renderer, "channelId") as? String, Channel.isValidID(id), seen.insert(id).inserted else { return nil }
            let runs = (Lockups.path(renderer, "title", "runs") as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
            guard let title = Lockups.path(renderer, "title", "simpleText") as? String ?? runs, !title.isEmpty else { return nil }
            // Listed without a scheme, and the largest last.
            let avatar = (Lockups.path(renderer, "thumbnail", "thumbnails") as? [[String: Any]])?.last?["url"] as? String
            return Channel(id: id, title: title, avatarURL: avatar.flatMap { URL(string: $0.hasPrefix("//") ? "https:" + $0 : $0) })
        }
        // Channels none of which can be read would be taken as unsubscribed.
        return (channels, token, BrowseFeed.recognized(response) && (items.isEmpty || !channels.isEmpty))
    }
}
