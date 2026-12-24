import Foundation
import Observation
import TubeCore

/// Where you are among the pages, how you got there, and what coming back needs. It moves the library's page; what's over the page
/// (the watch page, ⌘K) is the app's to put away, in `uncover`.
@MainActor @Observable
final class Navigator {
    let library: Library
    /// Where you've been and, after going back, where you were: pages, channels and playlists, as a browser keeps them. Back
    /// and Forward walk them; going somewhere new drops what was ahead.
    private(set) var history = NavigationHistory(at: Place(route: .latest, channel: nil, playlist: nil))
    /// The search field's words: the search shown, or what's being typed.
    var searchText = ""
    /// Asks the page to go to its top.
    var topRequest = 0
    /// The top row of each page, so coming back to it lands where you were.
    @ObservationIgnored var scrollAnchors: [String: ScrollPlace] = [:]
    /// Each channel page's last tab and order, as the page reports them: Back or Forward to a channel shows it as it was left
    /// (a fresh visit opens on Videos). Bounded by the channels visited this session.
    @ObservationIgnored var channelViews: [String: (tab: ChannelTab, sort: ChannelSort)] = [:]
    var channelTabRequest: ChannelTabRequest?
    /// Leaves the watch page and closes the panels, so the page moved to is seen.
    @ObservationIgnored var uncover: () -> Void = {}
    /// The channel a handle or custom link names. Only YouTube knows.
    @ObservationIgnored var lookUpChannel: (String) async throws -> Channel = { try await PublicChannel.lookUp($0) }
    /// Inside a Back or Forward: where it lands isn't a step.
    @ObservationIgnored private var restoring = false
    /// Inside one move (`navigate`): its page changes are noted once, at the end.
    @ObservationIgnored private var navigating = false
    @ObservationIgnored private var linkRequest = 0

    struct Place: Equatable {
        /// In page form, as the library holds it.
        let route: Route
        let channel: Channel?
        let playlist: Playlist?
        /// On the Search page: what was searched, so each search is a step Back returns to.
        var search: SearchPlace? = nil
        /// The same place: its channel and playlist by ID, since their details can be filled in while you're there.
        static func == (a: Self, b: Self) -> Bool {
            a.route == b.route && a.channel?.id == b.channel?.id && a.playlist?.id == b.playlist?.id && a.search == b.search
        }
    }
    struct SearchPlace: Equatable {
        let query: String; let filter: SearchFilter; let channel: Channel?
        /// The same search: words, filter and the channel it's scoped to (by ID; a channel's details may have been filled in since).
        static func == (a: Self, b: Self) -> Bool { a.query == b.query && a.filter == b.filter && a.channel?.id == b.channel?.id }
    }
    /// A channel's tab asked for by a route; the channel's page takes it once it shows that channel.
    struct ChannelTabRequest: Equatable {
        let channel: String
        let tab: ChannelTab
        /// Back and Forward also bring back the order the Videos tab was in.
        var sort: ChannelSort? = nil
        let id = UUID()
    }

    init(library: Library) {
        self.library = library
        library.onNavigate = { [weak self] in self?.noteMoved() }
    }

    // MARK: Going somewhere

    /// Goes wherever a page's route points, with its details: a page, a playlist, a channel at its tab, or a search with its filters.
    func open(_ route: Route) {
        switch route {
        case .playlist(let id): openPlaylist(Playlist(id: id, title: "Playlist"))
        case .channel(let id, let tab):
            browseChannel(Channel(id: id, title: "Channel"))
            if let tab, library.selection.channelID == id { channelTabRequest = ChannelTabRequest(channel: id, tab: tab) }
        case .search(let query, let filter) where !query.isEmpty:
            // As submitting the words in the search field does.
            uncover()
            searchText = query
            library.search(query: query, filter: filter)
        default: selectPage(route)
        }
    }

    /// Goes to a page as the sidebar and the Go menu do. A route's details (a channel's tab, a search's words) are `open`'s.
    func selectPage(_ route: Route) {
        let id = route.page
        // The query belongs to the results it found; left in the field it reads as if this page were filtered by it.
        if id != .search() { searchText = "" }
        navigate {
            if library.selection == id {
                // Choosing the page you're on goes back to its top, as a tab bar does.
                scrollAnchors[id.pageKey] = nil; topRequest &+= 1
                library.loadSelectedPageIfNeeded()
            } else { library.selection = id }
        }
    }

    func browseChannel(_ channel: Channel) {
        searchText = ""   // left there, Return would search this channel for the last page's words
        navigate { library.openChannel(channel) }
    }

    func openPlaylist(_ playlist: Playlist) {
        searchText = ""
        navigate { library.openPlaylist(playlist) }
    }

    /// The channel page a handle or custom link names, as the lookup asks for it, and the tab it's at.
    nonisolated static func channelLink(_ text: String) -> (link: String, tab: ChannelTab?)? {
        guard let url = URL(string: VideoLink.withScheme(text)), let host = url.host?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let first = parts.first else { return nil }
        let path: String, rest: ArraySlice<String>
        if first.hasPrefix("@"), first.count > 1 { path = "/" + first; rest = parts.dropFirst() }
        else if first == "c" || first == "user", parts.count >= 2 { path = "/\(first)/\(parts[1])"; rest = parts.dropFirst(2) }
        else { return nil }
        let tab: ChannelTab? = switch rest.first ?? "" {
        case "streams", "live": .live
        case "playlists": .playlists
        case "about": .about
        default: nil
        }
        return ("https://www.youtube.com" + path, tab)
    }

    /// Opens the channel a handle or custom link names, as YouTube does, or searches for `query` when there's no such channel.
    /// False when the text isn't such a link. Nothing happens if you've gone elsewhere by the time it's known.
    func openChannelLink(_ text: String, otherwise query: String) -> Bool {
        guard let (link, tab) = Self.channelLink(text) else { return false }
        linkRequest &+= 1
        let request = linkRequest, page = library.selection
        Task { [weak self, lookUpChannel] in
            let channel = try? await lookUpChannel(link)
            guard let self, request == self.linkRequest, self.library.selection == page else { return }
            guard let channel else { self.open(.search(query: query)); return }
            self.browseChannel(channel)
            if let tab { self.channelTabRequest = ChannelTabRequest(channel: channel.id, tab: tab) }
        }
        return true
    }

    // MARK: Back and Forward

    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }
    func goBack() { if let previous = history.goBack() { restore(previous) } }
    func goForward() { if let next = history.goForward() { restore(next) } }

    /// "Back to Latest": where Back from the watch page goes, by name.
    var backTitle: String {
        let name = library.selectedChannel?.title ?? library.selection.name
        return name.map { "Back to " + $0 } ?? "Back"
    }

    private var place: Place {
        Place(route: library.selection, channel: library.selectedChannel, playlist: library.selectedPlaylist,
              search: library.selection == .search() && !library.searchQuery.isEmpty ? shownSearch : nil)
    }
    private var shownSearch: SearchPlace { SearchPlace(query: library.searchQuery, filter: library.searchFilter, channel: library.searchChannel) }

    /// Called as the library's page changes. A move of its own making (Back, Forward) isn't recorded, and one that changes
    /// several things at once (`navigate`) is recorded once, where it ends.
    private func noteMoved() {
        library.updateChannelFacts()
        guard !navigating else { return }
        let now = place
        // The same place, perhaps with more known about it.
        if restoring || now == history.current { history.settle(at: now) } else { history.note(now) }
    }

    /// One move, however many of page, channel or playlist it changes, is one step back.
    private func navigate(_ change: () -> Void) {
        uncover()
        guard !navigating else { change(); return }
        navigating = true
        change()
        navigating = false
        noteMoved()
    }

    private func restore(_ target: Place) {
        restoring = true
        defer { restoring = false; history.settle(at: place) }
        uncover()
        // The field says what the page found, or nothing: an old query left in it filters History, or searches again on Return.
        searchText = target.search?.query ?? ""
        if let channel = target.channel {
            library.openChannel(channel)
            if let view = channelViews[channel.id], view.tab != .videos || view.sort != .latest {
                channelTabRequest = ChannelTabRequest(channel: channel.id, tab: view.tab, sort: view.sort)
            }
        }
        else if let playlist = target.playlist { library.openPlaylist(playlist) }
        else if let search = target.search, search != shownSearch || !library.page("search").paginationInitialized {
            // An earlier search than the one the library holds, or the one it holds before its answer came (left while it was
            // on its way, which cancels it): asked again. One that was answered keeps its loaded pages (below).
            library.search(query: search.query, in: search.channel, filter: search.filter)
        }
        else {
            if library.selection != target.route { library.selection = target.route }
            library.loadSelectedPageIfNeeded()
        }
    }
}
