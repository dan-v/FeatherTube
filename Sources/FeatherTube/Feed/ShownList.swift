import Foundation
import TubeCore

/// The list a page has on show: its own or, on a channel's page, another tab's or order's. What went wrong with it, whether it's being
/// read and what comes next are asked here, so nothing is said of one list over another's cards. Each is worked out as it's read, and a
/// page redraws only for what it shows.
@MainActor
struct ShownList {
    let library: Library
    /// The page's key in the library; a channel's is its ID.
    let page: String
    var tab = ChannelTab.videos, sort = ChannelSort.latest

    /// The library's to read, one page at a time. The others are read by themselves (`ChannelPages`).
    var isPagesOwn: Bool { tab == .videos && sort == .latest }
    private var others: ChannelPages { library.channelPages }
    /// Where its videos are. Playlists and About have none.
    var videos: Page? {
        switch tab {
        case .videos: sort == .latest ? library.page(page) : others.uploads(of: page, by: sort)
        case .live: others.streams(of: page)
        case .playlists, .about: nil
        }
    }

    /// Nothing of it to show: what's wrong then stands in its place, not over it. `listing`: its videos, less those left out.
    func isEmpty(_ listing: FeedListing) -> Bool {
        switch tab {
        case .videos, .live: listing.isEmpty
        case .playlists: others.playlists.values[page]?.isEmpty != false
        case .about: others.about.values[page] == nil
        }
    }

    /// When it was read. Playlists and About don't say.
    var read: Date? { isPagesOwn ? library.lastUpdated(for: page) : videos?.read }

    var loading: Bool {
        if isPagesOwn { return library.refreshing }
        if let videos { return videos.refreshing || videos.read == nil }
        return tab == .playlists ? others.playlists.isAwaited(page) : others.about.isAwaited(page)
    }

    var failure: EmptyFeed.Failure? {
        if isPagesOwn { return library.pageError.map { .init(message: $0, needsAccount: library.pageNeedsAccount) } }
        let message = if let videos { videos.error?.localizedDescription } else { tab == .playlists ? others.playlists.errors[page] : others.about.errors[page] }
        return message.map { .init(message: $0, needsAccount: false) }
    }
    func dismissFailure() {
        if isPagesOwn { library.dismissPageError() } else if let videos { videos.error = nil } else { others.dismissError(tab, of: page) }
    }

    /// Its videos, while there's a page after them.
    var continued: Page? { videos.flatMap { (isPagesOwn ? library.hasMore(page) : $0.more != nil) ? $0 : nil } }
    /// `retry`: after a failure, or a page that added nothing.
    func loadMore(retry: Bool = false) {
        if isPagesOwn { library.loadMore(page, retry: retry) } else { videos?.loadMore(retry: retry) }
    }
}
