import Foundation
import TubeCore

struct ChannelFeed {
    let channel: Channel
    let videos: [FeedVideo]
    var more: (@MainActor () async throws -> FeedPage)? = nil
    /// The page's banner, handle and counts, when the response came with them.
    var header: ChannelHeader? = nil
}

/// One page of a feed and, when there is more, how to fetch the next one.
struct FeedPage {
    var videos: [FeedVideo]
    var more: (@MainActor () async throws -> FeedPage)?
    /// A playlist's own title, owner and count, when its first page says.
    var details: PlaylistDetails? = nil
}

@MainActor
protocol FeedResolving: AnyObject {
    func cancel()
    func channelFeed(for channel: Channel) async throws -> ChannelFeed
    func subscriptionVideos() async throws -> [FeedVideo]
    /// Latest since the last refresh: as `subscriptionVideos`, reading further back when the newest hundred don't reach it.
    func subscriptionVideos(since: Date?) async throws -> [FeedVideo]
    /// Newest watch first; `more` reaches further back.
    func accountHistory() async throws -> FeedPage
    func watchLaterPage() async throws -> FeedPage
    func channelSearchPage(channel: Channel, query: String) async throws -> FeedPage
    func accountSubscriptions() async throws -> [Channel]
    func playlistPage(id: String) async throws -> FeedPage
    /// Home and search load a couple of pages, then more as you scroll.
    func homePage(progress: @escaping @MainActor ([FeedVideo]) -> Void) async throws -> FeedPage
    func searchPage(query: String, filter: SearchFilter, progress: @escaping @MainActor ([FeedVideo]) -> Void) async throws -> FeedPage
}

/// A channel's About panel with its description's links already made.
struct ChannelAboutPage: Sendable {
    let about: ChannelAbout
    let description: AttributedString
}

extension FeedResolving {
    func subscriptionVideos(since: Date?) async throws -> [FeedVideo] { try await subscriptionVideos() }
}
