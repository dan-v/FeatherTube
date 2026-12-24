import Foundation

/// A watch-page suggestion. `facts` keeps YouTube's own short label ("9.7M · 9y ago")
/// because the response carries display text, not exact counts or dates.
public struct RelatedVideo: Hashable, Sendable {
    public let video: FeedVideo
    public let facts: String
}

public enum RelatedVideos {
    /// Reads the watch-next secondary results. Only regular videos are kept: courses,
    /// playlists, live/unknown durations, Shorts and malformed IDs are dropped.
    public static func parse(_ response: [String: Any], excluding current: String, limit: Int = 20, now: Date? = nil) -> [RelatedVideo] {
        let top = Lockups.path(response, "contents", "twoColumnWatchNextResults", "secondaryResults", "secondaryResults", "results") as? [Any] ?? []
        // Signed-in responses nest suggestions in an item section below filter chips.
        let results = top.flatMap { item -> [Any] in
            (Lockups.path(item, "itemSectionRenderer", "contents") as? [Any]) ?? [item]
        }
        var seen: Set<String> = [current]
        var videos: [RelatedVideo] = []
        for case let item as [String: Any] in results {
            guard videos.count < limit, let lockup = item["lockupViewModel"] as? [String: Any],
                  let video = Lockups.video(lockup, now: now), seen.insert(video.video.id).inserted else { continue }
            videos.append(video)
        }
        return videos
    }
}

/// Browse feeds (subscriptions, recommendations) as returned to the signed-in web client.
public enum BrowseFeed {
    public struct Page: Sendable {
        public let videos: [FeedVideo]
        public let continuation: String?
        /// The response had the structure this reader expects, so an empty `videos` is a real empty list
        /// (an empty Watch Later, a search with no results), not a format or rows the reader doesn't know.
        public let recognized: Bool
    }

    /// Top-level containers of the browse and search responses, first pages and continuations alike.
    static func recognized(_ response: [String: Any]) -> Bool {
        let contents = response["contents"] as? [String: Any] ?? [:]
        return contents["twoColumnBrowseResultsRenderer"] != nil || contents["twoColumnSearchResultsRenderer"] != nil
            || response["onResponseReceivedActions"] != nil || response["onResponseReceivedCommands"] != nil
    }

    /// Lockups in document order, deduplicated; `now` turns "7h ago" into an approximate timestamp,
    /// the same precision the helper's approximate dates provide.
    public static func parse(_ response: [String: Any], now: Date = Date()) -> Page {
        Lockups.page(response, containers: ["onResponseReceivedActions", "contents"], rows: ["lockupViewModel"], skipping: ["richSectionRenderer"], now: now)
    }
}

/// A channel's Videos tab: its videos plus the title and avatar from the same response.
public enum ChannelPage {
    public static func parse(_ response: [String: Any], now: Date = Date()) -> (title: String?, avatar: URL?, videos: [FeedVideo]) {
        let metadata = Lockups.path(response, "metadata", "channelMetadataRenderer") as? [String: Any]
        let title = (metadata?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let avatar = ((Lockups.path(metadata ?? [:], "avatar", "thumbnails") as? [[String: Any]])?.last?["url"] as? String).flatMap(URL.init(string:))
        return (title, avatar, BrowseFeed.parse(response, now: now).videos)
    }

    /// Whether the channel lacks the tab that `params` asks for: YouTube sends its Home instead, whose videos aren't that tab's. The
    /// parameter starts with the tab's name, and so does the one the page gives for the tab it shows.
    public static func lacks(_ params: String, _ response: [String: Any]) -> Bool {
        let tabs = Lockups.path(response, "contents", "twoColumnBrowseResultsRenderer", "tabs") as? [[String: Any]] ?? []
        let shown = tabs.first { Lockups.path($0, "tabRenderer", "selected") as? Bool == true }
        let its = shown.flatMap { Lockups.path($0, "tabRenderer", "endpoint", "browseEndpoint", "params") as? String }
        return its.map { !$0.hasPrefix(params.prefix(8)) } ?? false
    }
}

/// Playlist pages (Watch Later) and account history share the search reader's row handling.
public enum AccountList {
    public static func parse(_ response: [String: Any], now: Date = Date()) -> BrowseFeed.Page { SearchResults.parse(response, now: now) }
}

/// Search results: plain result rows only; shelves ("People also watched", Shorts rows) are skipped.
extension RelatedVideos {
    /// The video's channel picture, from the owner row of a watch-next response.
    public static func ownerAvatar(inWatchNext response: [String: Any]) -> URL? {
        let sections = Lockups.path(response, "contents", "twoColumnWatchNextResults", "results", "results", "contents") as? [Any] ?? []
        for case let section as [String: Any] in sections {
            if let thumbnails = Lockups.path(section, "videoSecondaryInfoRenderer", "owner", "videoOwnerRenderer", "thumbnail", "thumbnails") as? [[String: Any]],
               let url = thumbnails.last?["url"] as? String { return URL(string: url) }
        }
        return nil
    }
}

public enum SearchResults {
    public static func parse(_ response: [String: Any], now: Date = Date()) -> BrowseFeed.Page {
        // A later page's items are in the appended actions or commands; some later pages also repeat the page's shell (empty)
        // under "contents", so those come first. First pages carry neither.
        Lockups.page(response, containers: ["onResponseReceivedActions", "onResponseReceivedCommands", "contents"],
                     rows: ["videoRenderer", "playlistVideoRenderer", "lockupViewModel"],
                     skipping: ["shelfRenderer", "richSectionRenderer", "horizontalCardListRenderer"], now: now)
    }

    /// A search within a channel. Its first page is the channel's own page with the Search tab filled in: with another tab filled
    /// instead, that tab's videos aren't results, so it isn't recognized.
    public static func parseChannel(_ response: [String: Any], now: Date = Date()) -> BrowseFeed.Page {
        let page = parse(response, now: now)
        guard let tabs = Lockups.path(response, "contents", "twoColumnBrowseResultsRenderer", "tabs") as? [[String: Any]],
              !tabs.contains(where: { Lockups.path($0, "expandableTabRenderer", "content") != nil }) else { return page }
        return BrowseFeed.Page(videos: [], continuation: nil, recognized: false)
    }
}

enum Lockups {
    /// A page's videos, each once. `rows`: what its rows are called, in the forms a video comes in.
    static func page(_ response: [String: Any], containers: [String], rows: [String], skipping: [String], now: Date) -> BrowseFeed.Page {
        var found: [NSDictionary] = [], token: String?
        scanPage(response, containers: containers, items: rows, skipping: skipping, into: &found, continuation: &token)
        var seen = Set<String>()
        let videos = found.compactMap { row -> FeedVideo? in
            if let lockup = row["lockupViewModel"] as? [String: Any] { return video(lockup, now: now)?.video }
            return ((row["videoRenderer"] ?? row["playlistVideoRenderer"]) as? [String: Any]).flatMap { video(renderer: $0, now: now) }
        }.filter { seen.insert($0.id).inserted }
        let recognized = BrowseFeed.recognized(response)
            && (!videos.isEmpty || isEmpty(response, containers: containers, skipping: skipping, rows: found, leavesOut: leavesOut))
        return BrowseFeed.Page(videos: videos, continuation: token, recognized: recognized)
    }

    /// Whether a page that nothing was read from has nothing on it: all its rows are left out on purpose, or it has no row and nothing
    /// that leads to a video. Otherwise YouTube has renamed something, and that mustn't pass for an empty list, which would take the
    /// place of the one that's kept.
    static func isEmpty(_ response: [String: Any], containers: [String], skipping: [String], rows: [NSDictionary], leavesOut: (NSDictionary) -> Bool) -> Bool {
        guard rows.isEmpty else { return rows.allSatisfy(leavesOut) }
        var links: [NSDictionary] = [], token: String?
        scanPage(response, containers: containers, items: ["watchEndpoint"], skipping: skipping + ["adSlotRenderer", "showMiniplayerCommand"],
                 into: &links, continuation: &token)
        return links.isEmpty
    }

    /// A row that's understood and left out: a Short, something paid, a playlist or a course, or a video that can't play, yet or at all.
    private static func leavesOut(_ row: NSDictionary) -> Bool {
        if let lockup = row["lockupViewModel"] as? [String: Any] {
            if containsShortsLink(lockup) || PaidContent.isPaid(lockup: lockup) { return true }
            // Neither its kind nor its ID is a video's.
            if let type = lockup["contentType"] as? String, type != videoType, let id = lockup["contentId"] as? String, !VideoLink.validID(id) { return true }
            // "Upcoming" stands where the length will.
            return durationBadge(lockup).map { !$0.contains(where: \.isNumber) } == true && !liveBadge(lockup)
        }
        guard let renderer = (row["videoRenderer"] ?? row["playlistVideoRenderer"]) as? [String: Any] else { return false }
        return containsShortsLink(renderer) || PaidContent.isPaid(renderer: renderer) || renderer["upcomingEventData"] != nil || renderer["isPlayable"] as? Bool == false
    }
    private static let videoType = "LOCKUP_CONTENT_TYPE_VIDEO"

    /// The older row formats still used by search (videoRenderer) and playlists (playlistVideoRenderer).
    static func video(renderer: [String: Any], now: Date) -> FeedVideo? {
        guard let id = renderer["videoId"] as? String, VideoLink.validID(id), !containsShortsLink(renderer), !PaidContent.isPaid(renderer: renderer),
              let title = ((path(renderer, "title", "runs") as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined())
                ?? path(renderer, "title", "simpleText") as? String, !title.isEmpty,
              case let badges = renderer["badges"] as? [[String: Any]] ?? [],
              case let live = (renderer["lengthText"] == nil || renderer["lengthText"] is NSNull)
                && badges.contains(where: { path($0, "metadataBadgeRenderer", "style") as? String == "BADGE_STYLE_TYPE_LIVE_NOW" }),
              case let duration = (path(renderer, "lengthText", "simpleText") as? String).flatMap(seconds), live || duration != nil else { return nil }
        let owner = ((path(renderer, "ownerText", "runs") ?? path(renderer, "shortBylineText", "runs")) as? [[String: Any]])?.first
        let channelID = owner.flatMap { path($0, "navigationEndpoint", "browseEndpoint", "browseId") as? String }
            .flatMap { Channel.isValidID($0) ? $0 : nil } ?? ""
        let infoAge = (path(renderer, "videoInfo", "runs") as? [[String: Any]])?.compactMap { $0["text"] as? String }.last { $0.hasSuffix("ago") }
        let age = ((path(renderer, "publishedTimeText", "simpleText") as? String) ?? infoAge).flatMap(relativeAge)
        let avatar = (path(renderer, "channelThumbnailSupportedRenderers", "channelThumbnailWithLinkRenderer", "thumbnail", "thumbnails") as? [[String: Any]])?.last?["url"] as? String
        return FeedVideo(id: id, title: title, channelID: channelID, channelTitle: owner?["text"] as? String ?? "",
                         duration: duration, timestamp: live ? now.timeIntervalSince1970 : age.map { now.timeIntervalSince1970 - $0.seconds },
                         avatarURL: avatar.flatMap(URL.init(string:)),
                         thumbnailURL: cardThumbnail(path(renderer, "thumbnail", "thumbnails"), videoID: id, live: live), timestampResolution: live ? nil : age?.resolution,
                         membersOnly: badges.contains {
                             path($0, "metadataBadgeRenderer", "style") as? String == "BADGE_STYLE_TYPE_MEMBERS_ONLY"
                         } ? true : nil, live: live ? true : nil,
                         views: ((path(renderer, "shortViewCountText", "simpleText") as? String)
                                 ?? (path(renderer, "viewCountText", "simpleText") as? String)
                                 ?? (path(renderer, "viewCountText", "runs") as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined())
                            .map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// The first of a response's top-level containers that holds any item or continuation, in the order given; the whole
    /// response when none is there. A first page can carry actions that aren't items: the signed-in Home came with a lone
    /// `showMiniplayerCommand` in `onResponseReceivedActions` (2026-11-16) and its 22 lockups under `contents`. Reading the
    /// actions alone found nothing, so Home went to the helper, whose cards have no listed pictures or avatars.
    static func scanPage(_ response: [String: Any], containers: [String], items keys: [String], skipping: [String],
                         into items: inout [NSDictionary], continuation: inout String?) {
        let present = containers.compactMap { response[$0] }
        for container in present {
            scan(container, items: keys, skipping: skipping, into: &items, continuation: &continuation)
            if !items.isEmpty || continuation != nil { return }
        }
        if present.isEmpty { scan(response, items: keys, skipping: skipping, into: &items, continuation: &continuation) }
    }

    /// One depth-first pass: collects the first-matching item objects in document order and the first continuation token, skipping shelves.
    static func scan(_ value: Any, items keys: [String], skipping: [String], into items: inout [NSDictionary], continuation: inout String?) {
        JSONTree.walk(value) { dictionary in
            // A Shorts wrapper can contain a nested renderer with an ordinary watch URL.
            if dictionary["reelShelfRenderer"] != nil || dictionary["shortsLockupViewModel"] != nil { return .skip }
            for key in keys where dictionary[key] != nil { items.append(dictionary); return .skip }
            // Wherever the item keeps its token: under an endpoint, one level deeper in the view-model form (playlist pages since late 2026).
            if continuation == nil, let item = dictionary["continuationItemRenderer"] ?? dictionary["continuationItemViewModel"] {
                continuation = JSONTree.first(in: item) { ($0["continuationCommand"] as? NSDictionary)?["token"] as? String }
            }
            let skipped = skipping.compactMap { dictionary[$0] as AnyObject? }
            return skipped.isEmpty ? .descend : .into(dictionary.allValues.filter { child in !skipped.contains { $0 === child as AnyObject } })
        }
    }

    static func video(_ lockup: [String: Any], now: Date? = nil) -> RelatedVideo? {
        guard lockup["contentType"] as? String == videoType,
              let id = lockup["contentId"] as? String, VideoLink.validID(id),
              !containsShortsLink(lockup), !PaidContent.isPaid(lockup: lockup),
              let metadata = path(lockup, "metadata", "lockupMetadataViewModel") as? [String: Any],
              let title = path(metadata, "title", "content") as? String, !title.isEmpty,
              case let live = liveBadge(lockup), case let duration = durationBadge(lockup).flatMap(seconds),
              live || duration != nil else { return nil }
        let rows = path(metadata, "metadata", "contentMetadataViewModel", "metadataRows") as? [[String: Any]] ?? []
        let parts = rows.map { row in
            (row["metadataParts"] as? [[String: Any]] ?? []).compactMap { path($0, "text", "content") as? String }
        }
        // Related rows put views/age on a second row; browse feeds keep them on the channel's row; a channel's
        // own page omits the channel and may put the age alone, followed by an empty row. Its Live tab's streams lead with
        // the audience alone ("2.9K watching"), which is no channel's name.
        let lead = parts.first?.first
        let namesChannel = lead.map { !isViewCount($0) && ageSeconds($0) == nil && !$0.hasSuffix(" watching") } ?? false
        // A playlist's rows leave the channel out; its avatar's label still says who it is.
        let avatarLabel = (path(metadata, "image", "decoratedAvatarViewModel", "a11yLabel") as? String).flatMap { $0.hasPrefix("Go to channel ") ? String($0.dropFirst(14)) : nil }
        let channel = namesChannel ? lead ?? "" : avatarLabel ?? ""
        let rest = parts.joined().dropFirst(namesChannel ? 1 : 0).filter { !$0.hasPrefix("and ") }
        let age = rest.last { $0.hasSuffix("ago") }.flatMap(relativeAge)
        // Streaming now: listed as of now, so it leads Latest while it lasts; the next refresh brings the recording.
        let timestamp = now.flatMap { now in live ? now.timeIntervalSince1970 : age.map { now.timeIntervalSince1970 - $0.seconds } }
        // With a timestamp the app formats the age itself; the facts keep the remaining parts (views).
        let facts = rest.filter { timestamp == nil || !$0.hasSuffix("ago") }.map { isCount($0) ? $0 + " views" : $0 }.joined(separator: " · ")
        // A single channel's decorated avatar or, for collaborations, the first of an avatar stack.
        let avatar = firstImageSource(in: metadata["image"] as Any)
        return RelatedVideo(video: FeedVideo(id: id, title: title, channelID: channelBrowseID(metadata) ?? "", channelTitle: channel,
                                             duration: duration, timestamp: timestamp, avatarURL: avatar.flatMap(URL.init(string:)),
                                             thumbnailURL: cardThumbnail(path(lockup, "contentImage", "thumbnailViewModel", "image", "sources"), videoID: id, live: live),
                                             timestampResolution: timestamp == nil || live ? nil : age?.resolution,
                                             membersOnly: membersBadge(rows) ? true : nil, live: live ? true : nil,
                                             views: rest.first { isViewCount($0) || $0.hasSuffix(" watching") }.map { isCount($0) ? $0 + " views" : $0 }),
                         facts: facts)
    }

    /// The smallest listed thumbnail at least 640 px wide (cards decode at 640), from a `CardArtwork.hosts` host. A live stream
    /// with no such listing gets `hq720_live.jpg`, which the picture store revalidates (`CardArtwork.isLiveFrame`).
    static func cardThumbnail(_ value: Any?, videoID: String? = nil, live: Bool = false) -> URL? {
        let sources = (value as? [[String: Any]] ?? []).compactMap { source -> (Int, URL)? in
            guard let text = source["url"] as? String, let url = URL(string: text), url.scheme == "https", let host = url.host,
                  CardArtwork.hosts.contains(host), let width = source["width"] as? Int else { return nil }
            return (width, url)
        }
        if let listed = sources.filter({ $0.0 >= 640 }).min(by: { $0.0 < $1.0 })?.1 { return listed }
        guard live, let videoID else { return nil }
        return CardArtwork.liveFrame(videoID)
    }

    /// The largest source of the first image found depth-first (avatar view models nest them under `sources`).
    static func firstImageSource(in value: Any) -> String? {
        var found: String?
        JSONTree.walk(value) { object in
            found = (object["sources"] as? [[String: Any]])?.last?["url"] as? String
            return found == nil ? .into((object as? [String: Any] ?? [:]).sorted { $0.key < $1.key }.map(\.value)) : .stop
        }
        return found
    }

    static func seconds(_ badge: String) -> Double? {
        // Past 999 hours the hours are grouped ("20,772:51:34", Lofi Girl's years-long streams).
        let parts = badge.replacingOccurrences(of: ",", with: "").split(separator: ":").map { Int($0) }
        // The bound also keeps the arithmetic below from overflowing on a nonsense badge.
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil && (0...1_000_000).contains($0!) }) else { return nil }
        let total = parts.reduce(0) { $0 * 60 + $1! }
        return total > 0 ? Double(total) : nil
    }

    /// "7h ago", "3 weeks ago", "Streamed 2 days ago" → seconds before now.
    static func ageSeconds(_ text: String) -> Double? {
        relativeAge(text)?.seconds
    }

    private static func relativeAge(_ text: String) -> (seconds: Double, resolution: Double)? {
        let pattern = #"(\d+)\s*(seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h|days?|d|weeks?|wks?|w|months?|mo|years?|yrs?|y)\s+ago"#
        guard let match = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let fragment = text[match].lowercased()
        guard let amount = Double(fragment.prefix { $0.isNumber }) else { return nil }
        let unit = fragment.drop { $0.isNumber || $0 == " " }.prefix { $0.isLetter }
        let scale: Double
        switch unit {
        case let u where u.hasPrefix("mo"): scale = 30 * 86_400
        case let u where u.hasPrefix("s"): scale = 1
        case let u where u.hasPrefix("m"): scale = 60
        case let u where u.hasPrefix("h"): scale = 3_600
        case let u where u.hasPrefix("d"): scale = 86_400
        case let u where u.hasPrefix("w"): scale = 7 * 86_400
        case let u where u.hasPrefix("y"): scale = 365 * 86_400
        default: return nil
        }
        let seconds = amount * scale
        return seconds.isFinite ? (seconds, scale) : nil
    }

    /// "9.7M", "177K views", "1 view": stricter than `isCount`, so "3Blue1Brown" stays a channel name.
    private static func isViewCount(_ text: String) -> Bool {
        text.range(of: #"^[\d.,]+\s?[KMB]?( views?)?$"#, options: .regularExpression) != nil
    }

    private static func isCount(_ text: String) -> Bool {
        !text.isEmpty && !text.contains(" ") && text.first?.isNumber == true
    }

    /// A lockup's "Members only" badge sits in its own metadata row (seen on a channel's members-only playlist).
    private static func membersBadge(_ rows: [[String: Any]]) -> Bool {
        rows.contains { row in
            (row["badges"] as? [[String: Any]] ?? []).contains { path($0, "badgeViewModel", "badgeStyle") as? String == "BADGE_MEMBERS_ONLY" }
        }
    }

    private static func liveBadge(_ lockup: [String: Any]) -> Bool {
        let overlays = path(lockup, "contentImage", "thumbnailViewModel", "overlays") as? [[String: Any]] ?? []
        return overlays.contains { overlay in
            (path(overlay, "thumbnailBottomOverlayViewModel", "badges") as? [[String: Any]] ?? []).contains {
                path($0, "thumbnailBadgeViewModel", "badgeStyle") as? String == "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE"
            }
        }
    }

    private static func durationBadge(_ lockup: [String: Any]) -> String? {
        let overlays = path(lockup, "contentImage", "thumbnailViewModel", "overlays") as? [[String: Any]] ?? []
        for overlay in overlays {
            let badges = path(overlay, "thumbnailBottomOverlayViewModel", "badges") as? [[String: Any]] ?? []
            if let text = badges.compactMap({ path($0, "thumbnailBadgeViewModel", "text") as? String }).first { return text }
        }
        return nil
    }

    private static func channelBrowseID(_ metadata: [String: Any]) -> String? {
        let avatar = path(metadata, "image", "decoratedAvatarViewModel", "rendererContext", "commandContext", "onTap",
                          "innertubeCommand", "browseEndpoint", "browseId") as? String
        // A live channel's avatar opens the stream instead; its name (in the rows) still links to the channel.
        // A collaboration lists its channels behind the avatar stack. Search only those, not the menus.
        let fallback = { firstChannelBrowseID(in: metadata["metadata"] as Any) ?? firstChannelBrowseID(in: path(metadata, "image", "avatarStackViewModel") as Any) }
        return (avatar ?? fallback()).flatMap { Channel.isValidID($0) ? $0 : nil }
    }

    private static func firstChannelBrowseID(in value: Any) -> String? {
        JSONTree.first(in: value) { (($0["browseEndpoint"] as? NSDictionary)?["browseId"] as? String).flatMap { Channel.isValidID($0) ? $0 : nil } }
    }

    /// Where a row's tap leads: a reel endpoint or a /shorts/ URL marks a Short. (Checked at the two command
    /// locations instead of scanning every string in the item.)
    private static func containsShortsLink(_ item: [String: Any]) -> Bool {
        for command in [path(item, "rendererContext", "commandContext", "onTap", "innertubeCommand"), path(item, "navigationEndpoint")] {
            guard let command = command as? [String: Any] else { continue }
            if command["reelWatchEndpoint"] != nil { return true }
            let metadataURL = path(command, "commandMetadata", "webCommandMetadata", "url") as? String
            let endpointURL = path(command, "urlEndpoint", "url") as? String
            if metadataURL.map(VideoLink.isShortsDestination) == true || endpointURL.map(VideoLink.isShortsDestination) == true { return true }
        }
        return false
    }

    static func path(_ value: Any, _ keys: String...) -> Any? {
        var current: Any? = value
        for key in keys {
            guard let dictionary = current as? NSDictionary else { return nil }
            current = dictionary[key]
        }
        return current
    }
}

/// Watch Later edits, as YouTube's own thumbnail toggle sends them (`playlistEditEndpoint` in search answers, checked against a
/// recording): one request either way, by video ID, with no need to page the list for the entry's own ID first.
public enum WatchLaterEdit {
    public static func payload(videoID: String, saved: Bool) -> [String: Any] {
        let action: [String: Any] = saved ? ["action": "ACTION_ADD_VIDEO", "addedVideoId": videoID]
                                          : ["action": "ACTION_REMOVE_VIDEO_BY_VIDEO_ID", "removedVideoId": videoID]
        return ["playlistId": "WL", "actions": [action]]
    }
}
