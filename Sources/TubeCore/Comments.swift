import Foundation

public struct VideoComment: Identifiable, Hashable, Sendable {
    public let id: String
    public let author: String
    public let avatarURL: URL?
    public let text: String
    public let age: String
    public let likes: String
    public let replies: String
    /// The creator pinned it to the top of the section.
    public let pinned: Bool
    /// The creator gave it a heart.
    public let hearted: Bool
    /// Written by the video's own channel.
    public let byCreator: Bool
    /// The thread's "N replies" continuation: its replies, a page at a time. Nil on a reply, or a comment nobody answered.
    public let repliesToken: String?

    public init(id: String, author: String, avatarURL: URL?, text: String, age: String, likes: String, replies: String,
                pinned: Bool = false, hearted: Bool = false, byCreator: Bool = false, repliesToken: String? = nil) {
        self.id = id; self.author = author; self.avatarURL = avatarURL; self.text = text; self.age = age; self.likes = likes; self.replies = replies
        self.pinned = pinned; self.hearted = hearted; self.byCreator = byCreator; self.repliesToken = repliesToken
    }

    /// "12K likes · 3 replies". YouTube's counts are already abbreviated text; a missing or zero count is left out.
    public var engagement: String { [likesLabel, repliesLabel].compactMap { $0 }.joined(separator: " · ") }
    /// "12K likes", or nil.
    public var likesLabel: String? { Self.label(likes, "like", "likes") }
    /// "3 replies", or nil.
    public var repliesLabel: String? { Self.label(replies, "reply", "replies") }

    private static func label(_ raw: String, _ one: String, _ many: String) -> String? {
        // A comment nobody has liked comes back as a single space.
        let count = raw.trimmingCharacters(in: .whitespaces)
        return count.isEmpty || count == "0" ? nil : "\(count) \(count == "1" ? one : many)"
    }

    /// False when the text can't reach the fold at any width, so most rows skip measuring. Assumes a line holds at
    /// least `narrowestLine` characters, which allows for wide glyphs in the narrowest window; only the view can say for sure.
    public var mayFold: Bool {
        text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, ($1.count + Self.narrowestLine - 1) / Self.narrowestLine) } > Self.foldedLines
    }
    private static let narrowestLine = 20
    public static let foldedLines = 6
}

/// One of YouTube's own orders for a comment section ("Top", "Newest"): its title as YouTube words it, and the token that
/// reloads the section in that order.
public struct CommentSort: Hashable, Sendable {
    public let title: String
    public let token: String
    public let selected: Bool
    public init(title: String, token: String, selected: Bool) { self.title = title; self.token = token; self.selected = selected }
}

public struct CommentPage: Sendable {
    public enum Availability: Sendable { case open, turnedOff, unavailable }
    public let comments: [VideoComment]
    public let next: String?
    /// Abbreviated total ("2.4M"), present on the first page.
    public let count: String?
    public let availability: Availability
    /// False when the response doesn't look like a comment page, so a layout change reads as a failure, not "no comments".
    public let recognized: Bool
    /// The section's orders, on a first page; empty unless there are at least two to choose between.
    public let sorts: [CommentSort]
    public init(comments: [VideoComment], next: String?, count: String? = nil, availability: Availability = .open, recognized: Bool = true, sorts: [CommentSort] = []) {
        self.comments = comments; self.next = next; self.count = count; self.availability = availability; self.recognized = recognized; self.sorts = sorts
    }
}

/// What a watch-next response says about a video's comment section.
public enum CommentOpening: Equatable, Sendable {
    case token(String)
    /// The section is there and holds YouTube's "Comments are turned off" message.
    case turnedOff
    /// No section at all, as on live streams.
    case unavailable
}

/// The comments read so far. Bounded, so an endless thread can't grow without limit and what follows it on the page stays reachable.
public struct CommentList: Sendable {
    public static let limit = 200
    public private(set) var comments: [VideoComment] = []
    public private(set) var next: String?
    public private(set) var count: String?
    public private(set) var reachedLimit = false
    private var seen = Set<String>()

    public init() {}

    public mutating func append(_ page: CommentPage) {
        let fresh = page.comments.filter { seen.insert($0.id).inserted }
        comments += fresh.prefix(Self.limit - comments.count)
        count = count ?? page.count
        reachedLimit = comments.count >= Self.limit && page.next != nil
        // A page with nothing new, or one that points back at itself, ends the list rather than looping.
        next = reachedLimit || fresh.isEmpty || page.next == next ? nil : page.next
    }
}

/// Reads YouTube's comment responses. The shape is undocumented, so anything unexpected yields an empty page, never a crash.
public enum Comments {
    public static func opening(inWatchNext response: [String: Any]) -> CommentOpening {
        let sections = Lockups.path(response, "contents", "twoColumnWatchNextResults", "results", "results", "contents") as? [Any] ?? []
        for case let section as [String: Any] in sections {
            guard let renderer = section["itemSectionRenderer"] as? [String: Any], renderer["sectionIdentifier"] as? String == "comment-item-section" else { continue }
            let contents = renderer["contents"] as? [Any] ?? []
            if let found = token(in: contents) { return .token(found) }
            return contents.contains { ($0 as? [String: Any])?["messageRenderer"] != nil } ? .turnedOff : .unavailable
        }
        return .unavailable
    }

    /// A page of a section, or with `replies`, a page of one thread's replies (from a comment's `repliesToken`; its `next`
    /// is "Show more replies").
    public static func page(_ response: [String: Any], replies: Bool = false) -> CommentPage {
        var next: String?, count: String?, known = false, threads = false, sorts: [CommentSort] = [], pinned = Set<String>()
        var replyTokens: [String: String] = [:]
        for case let endpoint as [String: Any] in response["onResponseReceivedEndpoints"] as? [Any] ?? [] {
            guard let items = (Lockups.path(endpoint, "reloadContinuationItemsCommand", "continuationItems") ?? Lockups.path(endpoint, "appendContinuationItemsAction", "continuationItems")) as? [Any] else { continue }
            known = true
            if let found = token(in: items) { next = found }
            for case let item as [String: Any] in items {
                // A replies page lists bare comment view models where a section lists threads.
                if item["commentThreadRenderer"] != nil || (replies && item["commentViewModel"] != nil) { threads = true }
                // A thread names its comment and carries "Pinned by @creator" and its replies' continuation; the comment
                // itself is an entity below.
                let view = Lockups.path(item, "commentThreadRenderer", "commentViewModel", "commentViewModel") as? [String: Any] ?? [:]
                if let id = view["commentId"] as? String {
                    if let text = view["pinnedText"] as? String, !text.isEmpty { pinned.insert(id) }
                    let answers = Lockups.path(item, "commentThreadRenderer", "replies", "commentRepliesRenderer", "contents") as? [Any] ?? []
                    if let found = token(in: answers), !found.isEmpty { replyTokens[id] = found }
                }
                if let runs = Lockups.path(item, "commentsHeaderRenderer", "commentsCount", "runs") as? [[String: Any]] {
                    count = runs.compactMap { $0["text"] as? String }.joined()
                }
                if let menu = Lockups.path(item, "commentsHeaderRenderer", "sortMenu", "sortFilterSubMenuRenderer", "subMenuItems") as? [Any] {
                    sorts = Self.sorts(menu)
                }
            }
        }
        let mutations = Lockups.path(response, "frameworkUpdates", "entityBatchUpdate", "mutations") as? [Any] ?? []
        // A heart lives in the comment's toolbar state, an entity of its own that the comment names by key.
        var heartedStates = Set<String>()
        for case let mutation as [String: Any] in mutations {
            guard let state = Lockups.path(mutation, "payload", "engagementToolbarStateEntityPayload") as? [String: Any],
                  state["heartState"] as? String == "TOOLBAR_HEART_STATE_HEARTED", let key = state["key"] as? String else { continue }
            heartedStates.insert(key)
        }
        var comments: [VideoComment] = [], seen = Set<String>()
        for case let mutation as [String: Any] in mutations {
            // Entities arrive in the page's own order; replies, when any are inlined, aren't top-level comments, and a
            // replies page holds only replies.
            guard let payload = Lockups.path(mutation, "payload", "commentEntityPayload") as? [String: Any],
                  ((Lockups.path(payload, "properties", "replyLevel") as? Int ?? 0) > 0) == replies,
                  let id = Lockups.path(payload, "properties", "commentId") as? String, seen.insert(id).inserted,
                  let text = (Lockups.path(payload, "properties", "content", "content") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            // The creator's picture beside the heart is there only when hearted, should the state entity ever go missing.
            let hearted = (Lockups.path(payload, "properties", "toolbarStateKey") as? String).map(heartedStates.contains) == true
                || Lockups.path(payload, "toolbar", "creatorThumbnailUrl") is String
            comments.append(VideoComment(id: id, author: Lockups.path(payload, "author", "displayName") as? String ?? "",
                                         avatarURL: (Lockups.path(payload, "author", "avatarThumbnailUrl") as? String).flatMap(URL.init(string:)),
                                         text: text, age: Lockups.path(payload, "properties", "publishedTime") as? String ?? "",
                                         likes: Lockups.path(payload, "toolbar", "likeCountNotliked") as? String ?? "",
                                         replies: Lockups.path(payload, "toolbar", "replyCount") as? String ?? "",
                                         pinned: pinned.contains(id), hearted: hearted,
                                         byCreator: Lockups.path(payload, "author", "isCreator") as? Bool ?? false,
                                         repliesToken: replyTokens[id]))
        }
        return CommentPage(comments: comments, next: next, count: count, recognized: known && (!threads || !comments.isEmpty), sorts: sorts)
    }

    /// The header's "Sort by" menu. An entry without a title or token is left out; one order alone is no choice.
    private static func sorts(_ menu: [Any]) -> [CommentSort] {
        let found = menu.compactMap { entry -> CommentSort? in
            guard let entry = entry as? [String: Any], let title = (entry["title"] as? String)?.trimmingCharacters(in: .whitespaces), !title.isEmpty,
                  let token = Lockups.path(entry, "serviceEndpoint", "continuationCommand", "token") as? String, !token.isEmpty else { return nil }
            return CommentSort(title: title, token: token, selected: entry["selected"] as? Bool ?? false)
        }
        return found.count > 1 ? found : []
    }

    private static func token(in items: [Any]) -> String? {
        for case let item as [String: Any] in items.reversed() {
            guard let renderer = item["continuationItemRenderer"] else { continue }
            return (Lockups.path(renderer, "continuationEndpoint", "continuationCommand", "token")
                ?? Lockups.path(renderer, "button", "buttonRenderer", "command", "continuationCommand", "token")) as? String
        }
        return nil
    }
}

/// YouTube's search filter parameter: a small protobuf, always limited to videos.
public struct SearchFilter: Hashable, Sendable {
    public enum Uploaded: UInt8, CaseIterable, Sendable { case any = 0, today = 2, week = 3, month = 4, year = 5 }
    public enum Length: UInt8, CaseIterable, Sendable { case any = 0, short = 1, long = 2, medium = 3 }
    public var uploaded = Uploaded.any
    public var length = Length.any
    public init(uploaded: Uploaded = .any, length: Length = .any) { self.uploaded = uploaded; self.length = length }
    public var params: String {
        var inner: [UInt8] = []
        if uploaded != .any { inner += [0x08, uploaded.rawValue] }
        inner += [0x10, 0x01]
        if length != .any { inner += [0x18, length.rawValue] }
        return Data([0x12, UInt8(inner.count)] + inner).base64EncodedString()
    }

    /// YouTube mixes well-known older videos into filtered results (seen: 16 years old under "This week"), unlabelled.
    /// Listings give ages in rough words, so the limits allow for rounding, and anything without an age or length stays.
    public func admits(_ video: FeedVideo, now: Date) -> Bool {
        let days: Double? = switch uploaded { case .any: nil; case .today: 2; case .week: 8; case .month: 32; case .year: 370 }
        if let days, let timestamp = video.timestamp, now.timeIntervalSince1970 - timestamp > days * 86_400 { return false }
        // A stream in progress has no length to filter by; a length filter is asking for recordings.
        guard let duration = video.duration else { return length == .any || video.live != true }
        return switch length {
        case .any: true
        case .short: duration <= 241
        case .medium: duration >= 239 && duration <= 1_201
        case .long: duration >= 1_199
        }
    }
}
