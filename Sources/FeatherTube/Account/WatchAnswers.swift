import Foundation
import TubeCore

/// What one video's watch page said, all from one request.
struct WatchAnswer: Sendable {
    let related: [RelatedVideo]
    /// Chapters, heatmap and channel name.
    let marks: WatchMarks
    let ownerAvatar: URL?
    /// How its comments open; nil once they have been, since its token works once.
    fileprivate(set) var comments: CommentOpening?
    let read = Date()

    init(_ response: [String: Any], videoID: String, asked: Date) {
        related = RelatedVideos.parse(response, excluding: videoID, now: asked)
        marks = WatchMarks.parse(inWatchNext: response)
        ownerAvatar = RelatedVideos.ownerAvatar(inWatchNext: response)
        comments = Comments.opening(inWatchNext: response)
    }

    /// Its suggestions and comments change; the rest is the video's.
    var isFresh: Bool { Date().timeIntervalSince(read) < 900 }
}

/// The answers for the videos last opened: one for each, and one request however many ask.
@MainActor
final class WatchAnswers {
    private let load: (String) async throws -> WatchAnswer
    private var kept: [String: WatchAnswer] = [:]
    private var loading: [String: Task<WatchAnswer, Error>] = [:]

    init(load: @escaping (String) async throws -> WatchAnswer) { self.load = load }

    subscript(videoID: String) -> WatchAnswer? { kept[videoID] }

    func answer(_ videoID: String) async throws -> WatchAnswer {
        if let known = kept[videoID], known.isFresh { return known }
        // The suggestions panel and the player's marks ask at the same first frame.
        if let pending = loading[videoID] { return try await pending.value }
        let task = Task {
            let answer = try await load(videoID)
            kept[videoID] = answer
            if kept.count > 8, let oldest = kept.min(by: { $0.value.read < $1.value.read })?.key { kept[oldest] = nil }
            return answer
        }
        loading[videoID] = task
        defer { loading[videoID] = nil }
        return try await task.value
    }

    /// How the comments open, if a fresh answer says. `taking`: they're being opened from it.
    func comments(_ videoID: String, taking: Bool = false) -> CommentOpening? {
        defer { if taking { kept[videoID]?.comments = nil } }
        return kept[videoID].flatMap { $0.isFresh ? $0.comments : nil }
    }
}

extension YouTubeAccount {
    /// The account's watch-page suggestions. Read-only; it does not submit playback or history events.
    static func related(videoID: String) async throws -> [RelatedVideo] {
        guard VideoLink.canonicalURL(videoID) != nil else { return [] }
        return try await session.watchAnswers.answer(videoID).related
    }

    /// The suggestions next to a video as anyone sees them: they describe the video rather than the viewer, and nothing about the
    /// request touches the account. Not kept: `watchAnswers` are the account's.
    static func publicRelated(videoID: String) async throws -> [RelatedVideo] {
        guard VideoLink.canonicalURL(videoID) != nil else { return [] }
        return try await client.ask("next", ["videoId": videoID], as: .anonymous) { RelatedVideos.parse($0, excluding: videoID, now: Date()) }
    }

    /// Chapters, heatmap and channel name for a video resolved without its watch page.
    static func watchMarks(videoID: String) async -> WatchMarks? {
        if let known = cachedWatchMarks(videoID: videoID) { return known }
        _ = try? await related(videoID: videoID)
        return cachedWatchMarks(videoID: videoID)
    }
    static func cachedWatchMarks(videoID: String) -> WatchMarks? { session.watchAnswers[videoID]?.marks }
    static func ownerAvatar(videoID: String) -> URL? { session.watchAnswers[videoID]?.ownerAvatar }

    // MARK: Comments

    /// Read-only, on request: the first page opens from the watch page, later ones from its token.
    /// `related` usually has that page already, so opening comments rarely costs a second copy of it.
    static func comments(videoID: String, token: String?) async throws -> CommentPage {
        guard VideoLink.canonicalURL(videoID) != nil else { return CommentPage(comments: [], next: nil, availability: .unavailable) }
        var next = token
        if next == nil {
            // Used once: if its token has gone stale, Retry reads a fresh one.
            let opening = if let known = session.watchAnswers.comments(videoID, taking: true) { known } else { try await client.ask("next", ["videoId": videoID]) { Comments.opening(inWatchNext: $0) } }
            switch opening {
            case .token(let found): next = found
            case .turnedOff: return CommentPage(comments: [], next: nil, availability: .turnedOff)
            case .unavailable: return CommentPage(comments: [], next: nil, availability: .unavailable)
            }
        }
        let page = try await client.ask("next", ["continuation": next ?? ""]) { Comments.page($0) }
        guard page.recognized else { throw AppFailure(message: "YouTube returned comments in an unfamiliar form.") }
        return page
    }

    /// One page of a thread's replies, from a comment's `repliesToken` or the previous page's `next`. Read only.
    static func replies(token: String) async throws -> CommentPage {
        let page = try await client.ask("next", ["continuation": token]) { Comments.page($0, replies: true) }
        guard page.recognized else { throw AppFailure(message: "YouTube returned replies in an unfamiliar form.") }
        return page
    }

    /// The closed answer, if the suggestions' response has already given one for this video.
    static func knownClosedComments(videoID: String) -> CommentOpening? {
        session.watchAnswers.comments(videoID).flatMap { $0 == .turnedOff || $0 == .unavailable ? $0 : nil }
    }
}
