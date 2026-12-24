import Foundation
import TubeCore

/// What a page's grid shows, from what the library and this Mac's history hold: which videos are left out, and how the rest are grouped.
/// A value made from values, so the rules are tested without a view.
struct FeedListing {
    struct Section: Equatable {
        /// Empty for a page that's one list.
        var title = ""
        var videos: [FeedVideo]
    }
    static let resuming = "Continue watching", fresh = "Fresh for you", recommended = "Recommended"

    private(set) var sections: [Section] = []
    /// Videos folded behind a channel's card in Latest, by the card's video.
    private(set) var stacks: [String: [String]] = [:]
    var videos: [FeedVideo] { sections.flatMap(\.videos) }
    var isEmpty: Bool { sections.allSatisfy(\.videos.isEmpty) }

    /// Nothing, for a page that hasn't been measured.
    init() {}

    /// History, Watch Later and playlists are your own lists: they keep what was dismissed, and what's gone, with the missing-image glyph.
    private static func isYourOwn(_ route: Route) -> Bool { route == .history || route == .watchLater || route.playlistID != nil }
    /// Search keeps what was dismissed too. These pages have no Dismiss: it would say a card has gone that's still in sight.
    static func keepsDismissed(_ route: Route) -> Bool { isYourOwn(route) || route.isSearch }

    /// Whether History, narrowed to these words, keeps this video.
    static func matches(_ video: FeedVideo, _ query: String) -> Bool {
        query.isEmpty || video.title.localizedStandardContains(query) || video.channelTitle.localizedStandardContains(query)
    }

    /// `route` in page form, and `source` the videos the library holds for it. Whatever only some pages need is asked for when it's
    /// needed, so a page doesn't redraw for what it doesn't show.
    /// - Parameters:
    ///   - columns: how many cards a row holds: Continue watching and Fresh for you are one row each.
    ///   - watched: this Mac's history, when that's what the History page shows.
    ///   - query: what History is narrowed to, by title or channel.
    ///   - opened: the videos of the stacks opened in Latest.
    ///   - fresh: this Mac's own picks, for Home; `state` says which have been watched since.
    init(route: Route, source: [FeedVideo], columns: Int, showsDismissed: Bool = false, dismissed: Set<String> = [], gone: @autoclosure () -> Set<String> = [],
         isHidden: (String) -> Bool = { _ in false }, state: PlaybackState = PlaybackState(), watched: Bool = false, resumable: @autoclosure () -> [String] = [],
         query: String = "", opened: Set<String> = [], fresh: @autoclosure () -> [FeedVideo] = [], now: Date = Date()) {
        let leaves = showsDismissed ? [] : dismissed, out = Self.keepsDismissed(route) ? [] : leaves
        // Private or removed, as a resolve found.
        let gone = Self.isYourOwn(route) ? [] : gone()
        // A channel's page holds only its own videos, whatever came with them.
        let channel = route.channelID
        var seen = Set<String>()
        let visible = source.filter {
            Self.matches($0, query)
                && (channel == nil || $0.channelID == channel) && !(route == .home && isHidden($0.channelID))
                && !out.contains($0.id) && !gone.contains($0.id) && seen.insert($0.id).inserted
        }

        switch route {
        case .history where watched:
            // In the days you watched them. Unfinished ones of the last two weeks lead as one row, moved up rather than shown twice;
            // while searching it's one timeline of what matches, with nothing moved up.
            let cutoff = now.addingTimeInterval(-14 * 86_400)
            let unfinished = !query.isEmpty ? [] : Array(resumable().lazy.filter { !leaves.contains($0) }.compactMap(state.record)
                .filter { $0.updatedAt > cutoff }.prefix(columns).map(\.video))
            let moved = Set(unfinished.map(\.id))
            if !unfinished.isEmpty { sections = [Section(title: Self.resuming, videos: unfinished)] }
            sections += FeedSections.group(visible.filter { !moved.contains($0.id) }, now: now) { state.record(for: $0.id)?.updatedAt.timeIntervalSince1970 }
                .map { Section(title: $0.title, videos: $0.videos) }
        case .home where !visible.isEmpty:
            // This Mac's picks that the account's Home doesn't show, filtered as Home is, lead it as one row.
            let picks = fresh().filter { !leaves.contains($0.id) && !isHidden($0.channelID) && !gone.contains($0.id) && state.record(for: $0.id) == nil }
            let row = FreshPicks.row(picks, besides: visible, limit: columns)
            sections = row.isEmpty ? [Section(videos: visible)] : [Section(title: Self.fresh, videos: row), Section(title: Self.recommended, videos: visible)]
        case .latest:
            // In days, each channel's burst folded into its newest.
            sections = FeedSections.group(visible, now: now).map { day in
                let folded = ChannelStacks.collapse(day.videos, opened: opened)
                stacks.merge(folded.hidden) { first, _ in first }
                return Section(title: day.title, videos: folded.videos)
            }
        default: sections = [Section(videos: visible)]
        }
    }
}
