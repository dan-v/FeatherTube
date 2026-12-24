import Foundation

/// A channel YouTube put among search results.
public struct SearchChannel: Hashable, Sendable {
    public let channel: Channel
    /// "@LofiGirl".
    public let handle: String?
    /// "15.8M subscribers".
    public let subscribers: String?
}

/// The channels and playlists an unfiltered search mixes in among its videos, in YouTube's order. Shelves and Shorts are skipped,
/// and videos aren't read: the app's video results come from their own request.
public struct SearchExtras: Sendable {
    public let channels: [SearchChannel]
    public let playlists: [Playlist]
    public var isEmpty: Bool { channels.isEmpty && playlists.isEmpty }

    public static func parse(_ response: [String: Any]) -> SearchExtras {
        var found: [NSDictionary] = [], token: String?
        Lockups.scan(response["contents"] ?? response, items: ["channelRenderer", "lockupViewModel", "videoRenderer"],
                     skipping: ["shelfRenderer", "richSectionRenderer", "horizontalCardListRenderer"], into: &found, continuation: &token)
        var channels: [SearchChannel] = [], playlists: [Playlist] = [], seen = Set<String>()
        for item in found {
            if let renderer = item["channelRenderer"] {
                guard let id = Lockups.path(renderer, "channelId") as? String, Channel.isValidID(id), seen.insert(id).inserted,
                      let title = Lockups.path(renderer, "title", "simpleText") as? String, !title.isEmpty else { continue }
                let avatar = (Lockups.path(renderer, "thumbnail", "thumbnails") as? [[String: Any]])?.last?["url"] as? String
                // The handle took the subscriber count's place; the count moved to the video count's.
                let texts = [Lockups.path(renderer, "subscriberCountText", "simpleText"), Lockups.path(renderer, "videoCountText", "simpleText")].compactMap { $0 as? String }
                channels.append(SearchChannel(channel: Channel(id: id, title: title, avatarURL: avatar.flatMap { URL(string: $0.hasPrefix("//") ? "https:" + $0 : $0) }),
                                              handle: texts.first { $0.hasPrefix("@") }, subscribers: texts.first { $0.contains("subscriber") }))
            } else if let lockup = item["lockupViewModel"], let playlist = PlaylistList.playlist(lockup), !playlist.id.hasPrefix("RD"),
                      seen.insert(playlist.id).inserted {
                // Mixes (RD…) are endless radio, not a playlist page.
                playlists.append(playlist)
            }
        }
        return SearchExtras(channels: channels, playlists: playlists)
    }
}
