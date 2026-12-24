import TubeCore

/// What stands where a page's cards would, when it has none: cards on their way, or a message and what can be done about it.
/// A value made from values, beside `FeedListing`, so which one it is gets tested without a view.
enum EmptyFeed: Equatable {
    case loading, message(Message)

    struct Message: Equatable {
        let symbol: String, title: String, detail: String
        var actions: [Action] = []
        /// What went wrong, in its own words and with its own symbol.
        static func failed(_ title: String, _ raw: String, _ actions: [Action] = [.tryAgain]) -> Message {
            let summary = FailureMessage.pageSummary(raw)
            return Message(symbol: FailureMessage.Kind(message: summary).symbol, title: title, detail: summary, actions: actions)
        }
    }
    enum Action { case signInAgain, tryAgain, clearFilters, load }

    /// One of a channel's own lists: its streams, its playlists, its videos in another order.
    static func list(loading: Bool, failure: String?, failed title: String, none: Message) -> EmptyFeed {
        if let failure { return .message(.failed(title, failure)) }
        return loading ? .loading : .message(none)
    }
    static let noStreams = Message(symbol: "dot.radiowaves.left.and.right", title: "No live streams", detail: "This channel has no streams, live or past.")
    static let noPlaylists = Message(symbol: "list.bullet.rectangle", title: "No playlists", detail: "This channel hasn’t made any public playlists.")
    static let noUploads = Message(symbol: "play.rectangle", title: "No videos yet", detail: "This channel hasn’t uploaded any videos.")

    /// Why the page's request failed, and whether only signing in again helps.
    struct Failure { let message: String, needsAccount: Bool }
    /// What a search looked for, and in what.
    struct Search { var query = "", inChannel = false, filtered = false }

    /// - Parameters:
    ///   - unknownChannel: a channel link (typed, pasted or from a page) whose channel YouTube didn't return.
    ///   - historyQuery: what History is narrowed to.
    ///   - localHistory: History is this Mac's, not the account's.
    static func page(_ route: Route, loading: Bool = false, failure: Failure? = nil, unknownChannel: Bool = false,
                     search: Search = Search(), historyQuery: String = "", localHistory: Bool = true) -> EmptyFeed {
        if let failure { return .message(.failed("Couldn’t load videos", failure.message, failure.needsAccount ? [.signInAgain, .tryAgain] : [.tryAgain])) }
        if loading { return .loading }
        if unknownChannel {
            return .message(Message(symbol: "person.crop.circle.badge.questionmark", title: "Channel not found", detail: "This link doesn’t match a YouTube channel."))
        }
        // Each page's own picture, so an empty page says which page it is before it's read.
        let message = switch route {
        case .search:
            Message(symbol: "magnifyingglass", title: "No results for “\(search.query)”",
                    detail: search.inChannel ? "Try other words, or search all of YouTube." : search.filtered ? "Try a wider time or length." : "Check the spelling, or try other words.",
                    actions: search.filtered && !search.inChannel ? [.clearFilters] : [])
        case .watchLater: Message(symbol: "bookmark", title: "No videos yet", detail: "Save a video from its menu to watch it later.")
        case .playlist: Message(symbol: "list.bullet.rectangle", title: "No videos yet", detail: "This playlist has no videos that can play here.")
        case .history where !historyQuery.isEmpty:
            Message(symbol: "clock.arrow.circlepath", title: "No matching videos",
                    detail: "Nothing in History has “\(historyQuery)” in its title or channel. Press Return to search YouTube for it.")
        case .history:
            Message(symbol: "clock.arrow.circlepath", title: "No videos yet",
                    detail: localHistory ? "Videos you play here will appear in History." : "Your YouTube watch history will appear here.")
        default: Message(symbol: "play.rectangle.on.rectangle", title: "No videos yet", detail: "Refresh to find recent videos.", actions: [.load])
        }
        return .message(message)
    }
}
