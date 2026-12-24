import Foundation
import Observation
import TubeCore

/// What the Search page is searching for, and the searches before it, which Back returns to as they were. It decides what new words,
/// another channel or another filter do to the page; the library sends the request.
@MainActor @Observable
final class SearchSession {
    /// One search as the page shows it: words, channel and filter.
    struct Key: Hashable { var query: String; var channel: String?; var filter: SearchFilter }

    private(set) var query = ""
    private(set) var channel: Channel?
    /// Belongs to one query: a new search starts unfiltered.
    private(set) var filter = SearchFilter()
    var key: Key { Key(query: query, channel: channel?.id, filter: filter) }
    @ObservationIgnored let page = Page()

    /// Searches answered and then left for another, newest last: Back to one within 15 minutes shows it as it was (its pages so far,
    /// its next page, its channels and playlists) rather than asking again from the top.
    private struct Left { let key: Key; let list: FeedPage; let extras: SearchExtras?; let answered: Date }
    @ObservationIgnored private var left: [Left] = []
    @ObservationIgnored private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    /// Makes this the page's search. True when it's one left lately, on the page again as it was; otherwise it's to be asked for.
    /// `filter`, when given, replaces the one a new query would otherwise start without.
    func start(_ query: String, in channel: Channel?, filter wanted: SearchFilter?) -> Bool {
        let old = key
        // A channel's search has no filters (none show, and its next pages aren't filtered): one left from a search of all
        // YouTube would cut its first page with nothing on screen to say so.
        filter = channel != nil ? SearchFilter() : wanted ?? (query == self.query ? filter : SearchFilter())
        self.query = query; self.channel = channel
        let returned = key != old && { leave(old); return comeBack() }()
        loadExtras()
        return returned
    }

    private func leave(_ old: Key) {
        // An empty answer is an answer too; a search left before its own came is asked again on the way back.
        if page.paginationInitialized, let answered = page.read {
            left.removeAll { $0.key == old }
            left.append(Left(key: old, list: FeedPage(videos: page.videos, more: page.more),
                             extras: extras?.query == old.query ? extras?.found : nil, answered: answered))
            if left.count > 5 { left.removeFirst() }
        }
        page.forgetAnswer(); page.forgetPaging(); page.error = nil
    }

    private func comeBack() -> Bool {
        guard let index = left.lastIndex(where: { $0.key == key }) else { return false }
        let found = left.remove(at: index)
        guard !Page.isStale(found.answered, now: now()) else { return false }
        page.replace(with: found.list, read: found.answered); page.paginationInitialized = true
        if let extras = found.extras { self.extras = (query, extras); extrasRequested = query }
        return true
    }

    /// Emptied by a new sign-in, or its answer cancelled, not empty by YouTube's word: the same words are to be asked again.
    var needsAsking: Bool { !query.isEmpty && page.read == nil && page.error == nil }

    /// YouTube answers a signed-in search for that account: none of it outlives the account.
    func forgetAnswers() { left = []; page.forgetAnswer(); page.forgetPaging() }
    /// Nor does what was searched for.
    func forget() {
        forgetAnswers()
        query = ""; channel = nil; filter = SearchFilter()
        extras = nil; extrasRequested = nil
    }

    /// YouTube mixes older and other videos into a filtered search.
    func admits(_ video: FeedVideo) -> Bool { filter.admits(video, now: now()) }

    // MARK: The channels and playlists among its results

    /// What YouTube mixes into a plain search, for one query. Best effort: a failure shows nothing.
    private(set) var extras: (query: String, found: SearchExtras)?
    /// Set by the app (PublicChannel.searchExtras), absent in checks.
    @ObservationIgnored var fetchExtras: ((String) async throws -> SearchExtras)?
    @ObservationIgnored private var extrasRequested: String?

    /// Beside the video search, not before it. Arriving after you've scrolled down, they're dropped rather than push the results.
    private func loadExtras() {
        let query = query
        guard channel == nil, extrasRequested != query, let fetchExtras else { return }
        extras = nil; extrasRequested = query
        Task { [weak self] in
            let found = try? await fetchExtras(query)
            guard let self, extrasRequested == query else { return }
            guard let found else { extrasRequested = nil; return }
            guard self.query == query, channel == nil, page.videos.isEmpty || !page.scrolledAway else { return }
            extras = (query, found)
        }
    }
}
