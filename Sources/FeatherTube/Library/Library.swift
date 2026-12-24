import Foundation
import Observation
import TubeCore

/// YouTube's lists: a page for each route, the one request at a time that fills them, and what's kept between launches. The search
/// (`SearchSession`), a channel's other tabs (`ChannelPages`), Watch Later and the subscriptions look after themselves; what a change
/// in one means for the pages is decided here.
@MainActor @Observable
final class Library {
    enum HistorySource { case local, youtube }
    private(set) var historySource: HistorySource = .local
    /// No account: the window is the sign-in, and nothing here is asked for. A session that couldn't be read isn't that.
    private(set) var signedOut = false

    // MARK: Pages

    /// Every page's own state, by its key, for the session. Not observed itself: a view observes the page it reads.
    @ObservationIgnored private var pages: [String: Page] = [:]
    func page(_ key: String) -> Page {
        if let known = pages[key] { return known }
        let created = Page()
        pages[key] = created
        return created
    }
    private var selectedPageState: Page { page(selectedPage) }
    /// Latest.
    private(set) var videos: [FeedVideo] {
        get { page("latest").videos }
        set { page("latest").videos = newValue; updateChannelFacts() }
    }
    private(set) var homeVideos: [FeedVideo] { get { page("home").videos } set { page("home").videos = newValue } }
    var searchResults: [FeedVideo] { searching.page.videos }
    var watchLaterVideos: [FeedVideo] { watchLater.page.videos }
    var accountHistoryVideos: [FeedVideo] { page("history").videos }
    /// The sidebar's few channels, newest upload first: worked out as Latest or the channel list changes, never while drawing.
    private(set) var recentChannels: [Channel] = []
    /// How many channels the sidebar lists; All Channels has the rest.
    static let recentChannelCount = 6

    func updateChannelFacts() {
        let newest = ChannelOrder.newestUploads(videos)
        let recent = ChannelOrder.recent(channels, newest: newest, limit: Self.recentChannelCount)
        if recentChannels != recent { recentChannels = recent }
    }
    /// Picks this Mac's own suggestions (`FreshPicksStore`); set by the app, absent in checks.
    @ObservationIgnored var buildFresh: (() async throws -> [FeedVideo])?
    /// "Fresh for you" over the account's Home: picks made on this Mac, built when the account's Home is asked for (beside its
    /// request, so they're usually in first) or a saved Home is shown, at most every half hour. The last row is saved with Home, so a
    /// launch draws the two together.
    /// It never moves what's on screen: a build that lands while Home shows its cards is held (`heldFresh`) until a refresh
    /// replaces the account's Home (the grid changes then anyway) or you leave Home (the next visit has it).
    private(set) var freshVideos: [FeedVideo] = []
    @ObservationIgnored private var freshBuiltAt: Date?
    @ObservationIgnored private var freshTask: Task<Void, Never>?
    @ObservationIgnored private(set) var heldFresh: [FeedVideo]?
    /// A saved row older than this is left out at launch: its seeds' lists are kept a day.
    static let freshShelfLife: TimeInterval = 86_400
    /// Saved: more than any row shows (the widest grid, after what the account's Home already lists).
    static let freshSaved = 40
    var showsFresh: Bool { buildFresh != nil }
    /// Home's cards are on screen: a change to the row above them would push them down (or pull them up).
    private var homeOnScreen: Bool { selection == .home && !homeVideos.isEmpty }
    func refreshFresh(force: Bool = false) {
        guard showsFresh, let build = buildFresh, freshTask == nil else { return }
        if !force, let freshBuiltAt, now().timeIntervalSince(freshBuiltAt) < 1_800 { return }
        freshTask = Task { [weak self] in
            let answer = await Result { try await build() }
            guard let self, !Task.isCancelled else { return }
            self.freshTask = nil
            if case .failure(let error) = answer { FailureLog.note("Fresh picks", error) }
            guard self.showsFresh, let picks = try? answer.get() else { return }
            self.freshBuiltAt = self.now()
            if self.homeOnScreen, picks != self.freshVideos { self.heldFresh = picks }
            else { self.heldFresh = nil; self.freshVideos = picks; self.save() }
        }
    }
    /// The held row takes its place, at a moment the grid is redrawn anyway.
    private func adoptHeldFresh() {
        guard let held = heldFresh else { return }
        heldFresh = nil; freshVideos = held; save()
    }

    /// The page on screen, in page form (`Route.page`): a channel's tab and a search's words are the page's own state.
    var selection: Route = .latest { didSet {
        if oldValue != selection {
            // Off Home, a held "Fresh for you" row takes its place for the next visit.
            if oldValue == .home { adoptHeldFresh() }
            cancelMore()
            resetFeedUpdateHold()
            onNavigate?()
        }
    } }
    /// The selection as the key its caches are kept under.
    var selectedPage: String { selection.pageKey }
    /// Told after the page changes, for Back and Forward.
    @ObservationIgnored var onNavigate: (() -> Void)?
    /// When the answer being applied came in: now, or earlier for one that waited, so a page isn't called fresh for what it was then.
    @ObservationIgnored private var answered: Date?
    private var answeredAt: Date { answered ?? now() }
    private func applyHeldAnswer() {
        guard let held = selectedPageState.takeHeld() else { return }
        answered = held.answered
        held.apply(self); save()
        answered = nil
    }
    /// Pages whose loaded cards a refresh would cut back to the first page, or move, under someone reading further down.
    private func keepsPlace(_ page: String) -> Bool {
        ["home", "latest", "watchLater", "history"].contains(page) || Playlist.isPage(page) || selection.channelID == page
    }
    func resetFeedUpdateHold() {
        // Home and Latest merge, so their held answer goes in at once. A channel, playlist or Watch Later answer would cut the list to
        // its first page under the place Back is about to scroll to, and the page first reports itself at the top, before that scroll:
        // it waits until the page has been scrolled (and is back at the top), or the New videos pill is pressed.
        let page = selectedPageState, settles = page.held != nil && !["home", "latest"].contains(selectedPage)
        page.appear(settles: settles)
        if !settles { applyHeldAnswer() }
    }

    /// Where the page on screen is changed; what it held for its top goes in once it's there.
    private func placed(_ change: (Page) -> Void) {
        let page = selectedPageState
        change(page)
        if !page.defersUpdates { applyHeldAnswer() }
    }
    /// The page has scrolled back to where it was (or had nowhere to go), and what it held may wait on or go in.
    func scrollSettled(away: Bool) { placed { $0.settle(away: away) } }
    func setFeedScrolled(_ away: Bool) { placed { $0.setScrolled(away) } }
    /// The New videos pill: what's held goes in now, wherever the page is.
    func applyHeldUpdate() { placed { $0.returnToTop() } }
    func setFeedSelecting(_ selecting: Bool) { placed { $0.setSelecting(selecting) } }
    private(set) var browsedChannel: Channel?
    var selectedChannel: Channel? {
        selection.channelID.flatMap(channel(forID:))
    }
    /// Its videos are its page's: kept for this session, not across launches.
    private var openedPlaylist: Playlist?
    var selectedPlaylist: Playlist? { openedPlaylist?.page == selectedPage ? openedPlaylist : nil }
    /// Pages that aren't a channel, and so survive the channel list changing.
    static func isChannelPage(_ page: String) -> Bool {
        Channel.isValidID(page)
    }
    /// The one foreground request; the page that asked shows it through its own status.
    private let requests: FeedRequests
    /// A page there's something to read again for (Refresh Feed, ⌘R): not this Mac's own lists, nor one that needs signing in.
    var canRefreshSelection: Bool {
        switch selection {
        case .channels, .watch: false
        case .history where historySource == .local: false
        default: !signedOut
        }
    }
    var refreshing: Bool { canRefreshSelection && selectedPageState.refreshing }
    var progress: String { refreshing ? selectedPageState.progress : "" }
    var pageError: String? { canRefreshSelection ? selectedPageState.error?.localizedDescription : nil }
    var pageErrorSummary: String? { pageError.map(FailureMessage.pageSummary) }
    var pageNeedsAccount: Bool { canRefreshSelection && selectedPageState.error is SessionRejected }
    var error: String?
    /// When the Latest shown was read: what the sidebar's "updated" says, what its freshness is judged by, and how far back the next
    /// read must reach, so an answer still waiting for the top of the page doesn't move it. Only another account forgets it; a new
    /// sign-in or a subscription change marks Latest stale instead (`latestStale`).
    var lastRefresh: Date? { page("latest").read }
    /// Latest should be read again whatever its age: the channels followed changed, or the sign-in did.
    @ObservationIgnored private var latestStale = false
    /// One of those channels is new: Latest's days were read without it, so the next read goes over all of them.
    @ObservationIgnored private var latestLacksChannel = false
    private var latestReach: Date? { lastRefresh.map { latestLacksChannel ? now().addingTimeInterval(-FeedMerge.keepDays * 86_400) : $0 } }
    /// Channel pages, and playlists, visited last, most recent first: sixteen of each are kept.
    private static let recentPageLimit = 16
    @ObservationIgnored private var recentChannelPages: [String] = []
    @ObservationIgnored private var recentPlaylists: [String] = []
    @ObservationIgnored private let account: any LibraryAccount
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let cache: FeedCache
    @ObservationIgnored private var accountObserver: NSObjectProtocol?

    /// `importing`: the `library.json` the first database starts from.
    init(cacheURL: URL? = nil, importing earlier: URL? = nil, account: any LibraryAccount = ConnectedAccount(),
         makeResolver: @escaping @MainActor () -> any FeedResolving = { Resolver() }, now: @escaping () -> Date = Date.init) {
        requests = FeedRequests(makeResolver: makeResolver)
        self.account = account
        self.now = now
        searching = SearchSession(now: now)
        channelPages = ChannelPages(now: now)
        pages["search"] = searching.page
        subscriptions = Subscriptions(account: account, requests: requests, now: now)
        watchLater = WatchLater(account: account, requests: requests, now: now)
        pages["watchLater"] = watchLater.page
        cache = cacheURL.map { FeedCache(url: $0, importing: earlier) }
            ?? FeedCache(url: AppFolders.support.appendingPathComponent(FeedCache.fileName), importing: AppFolders.support.appendingPathComponent("library.json"))
        show(cache.load())
        noteSession()
        // The app may have stopped between a sign-in or a sign-out and the cache's write: what was kept is the last account's then.
        if signedOut || isSameAccount() == false { forgetAccountPages(); save() }
        subscriptions.tell = { [weak self] in self?.heard($0) }
        watchLater.tell = { [weak self] in self?.heard($0) }
        requests.started = { [weak self] page, message in
            guard let state = self?.page(page) else { return }
            state.progress = message; state.refreshing = true
        }
        requests.ended = { [weak self] page in
            guard let self else { return }
            self.page(page).refreshing = false
            // Another page's read held the next page back: the list's end asks again.
            if page != self.selectedPage { self.requestsIdled &+= 1 }
        }
        accountObserver = account.announcements.addObserver(forName: .sessionChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateAccount() }
        }
    }

    // MARK: Account changes and restore

    /// Signed in or out, by whether a session can be read now. The account's channel list goes when it signs out, and is read again
    /// when one signs in. Not known (the Keychain didn't answer): everything stays as it was.
    private func noteSession() {
        guard let signedIn = account.signedIn else { return }
        signedOut = !signedIn
        if signedOut { subscriptions.forget() }
    }
    /// Whether the lists here are those of whoever is signed in, whose they are from now on; nil when that can't be told.
    private func isSameAccount() -> Bool? {
        guard !signedOut, let key = account.key else { return nil }
        return subscriptions.belong(to: key, fingerprint: account.fingerprint)
    }

    /// Told once an account has come or gone: what was done as the last one is over. `same`: it's the last one, signed in again.
    @ObservationIgnored var accountChanged: (_ same: Bool) -> Void = { _ in }

    private static let accountPages = ["latest", "home", "watchLater", "history"]
    /// Everything read with the account is read again when it's next shown, and stays until then. Latest keeps the date of its last read,
    /// which its next one has to reach back to.
    private func doubtAccountPages() {
        for key in Self.accountPages where key != "latest" { page(key).read = nil }
        latestStale = true
    }
    /// Everything read with the account.
    private func forgetAccountPages() {
        for key in Self.accountPages { page(key).forgetAnswer() }
        updateChannelFacts()
        freshTask?.cancel(); freshTask = nil; freshVideos = []; freshBuiltAt = nil; heldFresh = nil
        latestStale = false; latestLacksChannel = false
        cache.forgetEarlier()
    }

    func invalidateAccount() {
        noteSession()
        // Someone signing in again finds everything as they left it; another account finds nothing of theirs.
        let same = isSameAccount() == true
        connectionTrouble(false)
        requests.backoff = RetryBackoff(); clearPageErrors()
        subscriptions.reset(); watchLater.reset()
        cancelRefresh()
        quietLatest?.cancel(); quietLatest = nil
        for (key, page) in pages {
            _ = page.takeHeld(); page.forgetPaging()
            if Playlist.isPage(key), !same { page.forgetAnswer() }
        }
        if same { doubtAccountPages(); searching.forgetAnswers() } else {
            forgetAccountPages(); searching.forget()
            if selection == .search() { selection = .latest }
        }
        save()
        accountChanged(same)
    }

    func prepareForRestore() {
        cancelRefresh()
        subscriptions.reset(); watchLater.reset()
        for page in pages.values { _ = page.takeHeld() }
    }
    /// The account's channel list, from a backup.
    func restoreChannels(_ incoming: [Channel], merge: Bool) throws {
        try subscriptions.restore(incoming, merge: merge)
        updateChannelFacts()
        error = nil; save()
    }

    // MARK: Channels

    /// A channel page's other tabs and orders. Its newest videos are a page here.
    let channelPages: ChannelPages

    func videos(forChannelID id: String) -> [FeedVideo] {
        let page = self.page(id)
        return page.read != nil ? page.videos : videos.filter { $0.channelID == id }
    }

    /// The channel page's banner, handle and counts, from its last Videos tab load.
    func header(forChannelID id: String) -> ChannelHeader? { page(id).header }

    // MARK: Playlists

    func videos(forPlaylistPage page: String) -> [FeedVideo] { self.page(page).videos }

    func openPlaylist(_ playlist: Playlist) {
        guard Playlist.validID(playlist.id) else { return }
        openedPlaylist = page(playlist.page).playlist ?? playlist
        selection = .playlist(playlist.id)
        loadSelectedPageIfNeeded()
    }

    private func loadPlaylist(_ playlist: Playlist) {
        let page = playlist.page
        request(page: page, message: "Loading playlist…", load: { resolver, _ in try await resolver.playlistPage(id: playlist.id) },
                arrivals: \.videos) { library, fresh in
            let state = library.page(page)
            state.replace(with: fresh, read: library.answeredAt)
            library.touchPlaylistPage(page)
            // A playlist opened from a link knows only its ID until its page says what it's called and whose it is.
            if let details = fresh.details, let opened = library.openedPlaylist, opened.page == page {
                let known = Playlist(id: opened.id, title: details.title, count: details.count ?? opened.count,
                                     thumbnailURL: opened.thumbnailURL, owner: details.owner ?? opened.owner)
                library.openedPlaylist = known; state.playlist = known
            }
        }
    }

    /// Everything in a playlist up to `limit`, fetching what scrolling hasn't reached yet. Stops if you leave the page.
    func loadEntirePlaylist(_ page: String, limit: Int) async -> [FeedVideo] {
        while selectedPage == page, loadMoreError(page) == nil, hasMore(page), videos(forPlaylistPage: page).count < limit, !Task.isCancelled {
            if let next = pagedLast?.loadingNext { await next.value; continue }
            // A page request in flight (the playlist's own first page, a refresh) makes loadMore decline; wait it out
            // rather than queueing only what has loaded so far.
            if requests.active != nil {
                let started = Date()
                while requests.active != nil, !Task.isCancelled, Date().timeIntervalSince(started) < 30 {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if requests.active != nil { break }
                continue
            }
            loadMore(page)
            guard let task = pagedLast?.loadingNext else { break }
            await task.value
        }
        return Array(videos(forPlaylistPage: page).prefix(limit))
    }
    /// Whether `loadEntirePlaylist` got to the end (or to `limit`), rather than stopping at an error or because the page was left.
    func playlistLoaded(_ page: String, limit: Int) -> Bool { !hasMore(page) || videos(forPlaylistPage: page).count >= limit }

    func channel(forID id: String) -> Channel? {
        subscriptions[id] ?? pages[id]?.channel ?? (browsedChannel?.id == id ? browsedChannel : nil)
    }

    /// Browsing a public channel never changes the account's subscriptions.
    func openChannel(_ channel: Channel) {
        guard Channel.isValidID(channel.id) else { return }
        browsedChannel = self.channel(forID: channel.id) ?? channel
        selection = .channel(channel.id)
        loadSelectedPageIfNeeded()
    }

    func lastUpdated(for page: String) -> Date? {
        // A search says nothing of its age; History's is the account's list, not this Mac's.
        guard page != "search", page != "history" || historySource == .youtube else { return nil }
        return self.page(page).read
    }

    func dismissPageError() { selectedPageState.error = nil }
    private func clearPageErrors() { for page in pages.values { page.error = nil } }

    func selectHistorySource(_ source: HistorySource) {
        guard historySource != source else { return }
        historySource = source
        if selection == .history {
            // Another list, on screen from its own place: an answer for it doesn't wait for the last one's top.
            resetFeedUpdateHold()
            if source == .local, requests.page == "history" { cancelRefresh() }
            else { loadSelectedPageIfNeeded() }
        }
    }

    // MARK: Requests

    /// One foreground request (`FeedRequests`): its answer is held, applied or dropped here, and becomes the page's error if it fails.
    /// `arrivals`: the answer's videos, to tell whether one that's held brings the page anything new.
    private func request<Value>(page: String, message: String,
                         load: @escaping @MainActor (any FeedResolving, UUID) async throws -> Value,
                         accept: @escaping (Library) -> Bool = { _ in true },
                         arrivals: ((Value) -> [FeedVideo])? = nil,
                         apply: @escaping (Library, Value) -> Void) {
        cancelRefresh()
        let state = self.page(page)
        state.error = nil
        // Next pages stay until a result replaces them: a failed refresh leaves the same cards, still able to page.
        state.moreError = nil
        requests.start(page: page, message: message, load: load) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let fresh):
                guard accept(self) else {
                    self.requests.finish()
                    self.overtaken(page)
                    return
                }
                state.paginationInitialized = true
                // A failed retry must leave the last successful deferred response available.
                self.take(arrivals?(fresh), for: page, accept: accept) { apply($0, fresh) }
                self.requests.finish()
                self.requests.backoff.recordSuccess(page)
                self.connectionTrouble(false)
                self.save()
            case .failure(let error):
                if accept(self) { state.error = error }
                FailureLog.note("A page", error)
                self.requests.backoff.recordFailure(page, now: self.now())
                self.requests.finish()
                if FailureMessage.isConnectionFailure(error) { self.connectionTrouble(true) }
            }
        }
    }

    /// An answer goes in or, under someone reading further down, waits for the top. `arrivals`: its videos.
    private func take(_ arrivals: [FeedVideo]?, for page: String, accept: @escaping (Library) -> Bool, apply: @escaping (Library) -> Void) {
        let state = self.page(page)
        // Latest's answers merge into the list rather than replace it, so one already held goes in first: a later
        // read starts from a later baseline and may not reach back as far.
        let earlier = page == "latest" ? state.held?.apply : nil
        guard state.defersUpdates, selectedPage == page, keepsPlace(page) else {
            _ = state.takeHeld()
            earlier?(self); apply(self)
            return
        }
        let known = Set(state.videos.map(\.id))
        state.hold(.init(apply: { library in
            earlier?(library)
            guard accept(library) else { library.overtaken(page); return }
            apply(library)
        }, answered: now()), news: arrivals?.contains { !known.contains($0.id) } ?? true)
    }

    /// An answer that a change made here meanwhile put behind: asked again once the change settles, instead of leaving the old list up.
    private func overtaken(_ page: String) {
        switch page {
        case "latest": markLatestStale()
        case "watchLater": watchLater.overtaken()
        default: break
        }
    }

    /// True when a page failed for want of the network, false once one loads. Whoever listens calls `retryAfterConnectionReturned`.
    @ObservationIgnored var connectionTrouble: (Bool) -> Void = { _ in }

    func retryAfterConnectionReturned() {
        requests.backoff = RetryBackoff()
        if pageError != nil { refreshCurrent() }
    }

    func refresh(channelID: String? = nil, recommended: Bool = false) {
        if let id = channelID {
            guard let channel = channel(forID: id) else { return }
            request(page: id, message: "Updating channel…", load: { resolver, _ in try await resolver.channelFeed(for: channel) },
                    arrivals: \.videos) { library, fresh in
                let details = fresh.channel.id == id ? fresh.channel : channel
                if library.browsedChannel?.id == id { library.browsedChannel = details }
                library.subscriptions.update(details); library.updateChannelFacts()
                let page = library.page(id)
                page.replace(with: FeedPage(videos: Array(fresh.videos.prefix(Self.savedChannelVideos)), more: fresh.more), read: library.answeredAt)
                page.channel = details
                // A response without a header (the helper's) keeps the one from before.
                if let header = fresh.header { page.header = header }
                library.touchChannelPage(id)
            }
        } else {
            let page = recommended ? "home" : "latest"
            if !recommended { quietLatest?.cancel(); quietLatest = nil }   // it would come in after this one, and is behind it
            let revision = subscriptions.revision
            let hasCachedUploads = !videos.isEmpty
            // The response may reflect the feed as it stood when the request began.
            // Leave uploads published while it was in flight eligible on the next refresh.
            let requestedAt = now(), since = latestReach
            // Fresh for you is built beside the account's Home, not after it: usually it's in first and the two draw together.
            if recommended { refreshFresh() }
            request(page: page, message: recommended ? "Finding recommendations…" : "Finding latest videos…", load: { [weak self, account] resolver, requestID in
                guard account.signedIn == true else { throw PremiumSession.missing }
                guard recommended else {
                    let uploads = try await resolver.subscriptionVideos(since: since)
                    guard !uploads.isEmpty || !hasCachedUploads else {
                        throw AppFailure(message: "YouTube returned no uploads. Your cached Latest feed was kept.")
                    }
                    return FeedPage(videos: uploads, more: nil)
                }
                // Home shows its first page while the second loads; later pages come as you scroll.
                return try await resolver.homePage { [weak self] partial in
                    guard let self, self.requests.isCurrent(requestID), !partial.isEmpty, !self.selectedPageState.defersUpdates else { return }
                    self.page("home").show(part: partial); self.adoptHeldFresh()
                }
            }, accept: { recommended || $0.subscriptions.isCurrent(revision) },
               arrivals: \.videos) { library, fresh in
                if recommended {
                    library.page("home").replace(with: fresh, read: library.answeredAt)
                    library.adoptHeldFresh(); library.refreshFresh()
                } else {
                    library.showLatest(fresh.videos, requestedAt: requestedAt)
                }
            }
        }
    }

    /// Latest's answer merged into the list on screen.
    private func showLatest(_ fresh: [FeedVideo], requestedAt: Date) {
        videos = FeedMerge.merge(fresh, into: videos, followed: Set(channels.map(\.id)), now: now())
        page("latest").read = requestedAt; latestStale = false; latestLacksChannel = false
    }

    @ObservationIgnored private var quietLatest: Task<Void, Never>?
    /// Latest read while another page is on screen, when you come back to the app: one request, at most every fifteen minutes, so
    /// the sidebar's order and Latest itself are current before Latest is opened. Beside the page's own request, never in its way,
    /// and only logged if it fails.
    func refreshLatestQuietly() {
        guard selection != .latest, quietLatest == nil, requests.page != "latest", latestStale || stale(lastRefresh),
              requests.backoff.allows("latest.quiet", now: now()), changingChannels.isEmpty, account.signedIn == true else { return }
        let revision = subscriptions.revision, since = latestReach, requestedAt = now()
        let resolver = requests.makeResolver()
        quietLatest = Task { [weak self] in
            let answer = await Result { try await RequestDemand.$current.withValue(RequestDemand(.background)) { try await resolver.subscriptionVideos(since: since) } }
            guard let self, !Task.isCancelled else { return }
            self.quietLatest = nil
            if case .failure(let error) = answer { FailureLog.note("Latest in the background", error) }
            guard let fresh = try? answer.get(), !fresh.isEmpty else { self.requests.backoff.recordFailure("latest.quiet", now: self.now()); return }
            self.requests.backoff.recordSuccess("latest.quiet")
            // Another account or changed subscriptions meanwhile: this answer is behind.
            guard self.subscriptions.isCurrent(revision) else { return }
            self.take(fresh, for: "latest", accept: { $0.subscriptions.isCurrent(revision) }) { $0.showLatest(fresh, requestedAt: requestedAt) }
            self.save()
        }
    }

    private func touchChannelPage(_ id: String) { Self.touch(id, in: &recentChannelPages).forEach(forgetChannel) }
    private func touchPlaylistPage(_ page: String) { Self.touch(page, in: &recentPlaylists).forEach(forgetPage) }
    /// `key` is the latest visited; returns those that are no longer among the kept.
    private static func touch(_ key: String, in recent: inout [String]) -> [String] {
        recent.removeAll { $0 == key }
        recent.insert(key, at: 0)
        defer { recent.removeLast(max(0, recent.count - recentPageLimit)) }
        return Array(recent.dropFirst(recentPageLimit))
    }

    /// Everything kept for a channel no longer among the last visited: its Videos page, its
    /// other tabs, its sorted lists and the page's paging state. Coming back reads them again, as an evicted page always did.
    private func forgetChannel(_ id: String) {
        channelPages.forget(id)
        forgetPage(id)
    }
    private func forgetPage(_ key: String) {
        // The page on screen keeps its state, emptied: a view holds it.
        if selectedPage == key { page(key).forgetAnswer() } else { pages[key] = nil }
    }

    func cancelRefresh() {
        cancelMore()
        requests.cancel()
    }

    /// The Keychain has answered after all: with the session these pages are of, or that there's none.
    func sessionRead() {
        noteSession()
        guard !signedOut else { invalidateAccount(); return }
        if isSameAccount() == false { forgetAccountPages() }
        refreshAfterConnecting()
    }

    func refreshAfterConnecting() {
        cancelRefresh()
        // Pages that failed for want of an account can load now.
        requests.backoff = RetryBackoff(); clearPageErrors()
        doubtAccountPages()
        refreshCurrent()
    }

    /// The page on screen, read again whatever its age.
    func refreshCurrent() {
        guard !signedOut else { return }
        switch selection {
        case .latest: refresh()
        case .home: refresh(recommended: true)
        case .watchLater: loadWatchLater(force: true)
        case .history: if historySource == .youtube { loadAccountHistory(force: true) }
        case .search: search(query: searchQuery, in: searchChannel)
        case .channels, .watch: break
        case .playlist: if let selectedPlaylist { loadPlaylist(selectedPlaylist) }
        case .channel(let id, _):
            if selectedChannel.map(channelPages.refreshShown) != true { refresh(channelID: id) }
        }
    }

    private func stale(_ date: Date?) -> Bool { Page.isStale(date, now: now()) }

    func loadSelectedPageIfNeeded() {
        guard !signedOut else { return }
        // A session with no channel list (its cache lost, or an account that never synced): Latest fills from the account while the
        // sidebar stays empty.
        subscriptions.syncIfMissing()
        let page = selectedPage, state = selectedPageState
        // One is waiting for the top of the page already; after a while it's old news itself.
        if let held = self.page(page).held, !stale(held.answered) { return }
        // A page that just failed shows its error and Retry; returning to it doesn't try again right away.
        guard requests.backoff.allows(page, now: now()) else { return }
        if let running = requests.page {
            if running == page { return }
            cancelRefresh()
        }
        switch selection {
        case .home: if !state.paginationInitialized || stale(state.read) { refresh(recommended: true) }
        case .latest: if latestStale || stale(lastRefresh) { refresh() }
        case .watchLater: loadWatchLater()
        case .history: if historySource == .youtube { loadAccountHistory() }
        // Emptied by a new sign-in (the last one's answers go with it): the same words asked again, as ⌘R would.
        case .search: if searching.needsAsking { search(query: searchQuery, in: searchChannel) }
        case .channels, .watch: break
        case .playlist:
            if let selectedPlaylist, !state.paginationInitialized || stale(state.read) { loadPlaylist(selectedPlaylist) }
        case .channel(let id, _):
            if state.read != nil { touchChannelPage(id) }
            if !state.paginationInitialized || stale(state.read) { refresh(channelID: id) }
        }
    }

    // MARK: Search

    /// What the Search page is searching for; `search` asks YouTube for it.
    let searching: SearchSession
    typealias SearchKey = SearchSession.Key
    var searchKey: SearchKey { searching.key }
    var searchQuery: String { searching.query }
    var searchChannel: Channel? { searching.channel }
    var searchFilter: SearchFilter { searching.filter }
    var searchExtras: (query: String, found: SearchExtras)? { searching.extras }

    /// `filter`, when given, replaces the filter a new query would otherwise start without (a link or route asking for one).
    func search(query: String, in channel: Channel? = nil, filter: SearchFilter? = nil) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        guard query.count <= 300 else { error = "Enter a search of 300 characters or fewer."; return }
        // Before anything changes: what the Search page showed, to tell whether this is a step of its own for Back.
        let wasSearch = selection == .search(), old = searchKey
        let returned = searching.start(query, in: channel, filter: filter)
        selection = .search()
        // Another search on the Search page is a step of its own for Back, as a new page is.
        if wasSearch, searchKey != old { onNavigate?() }
        guard !returned else {
            // The search being left may still be on its way: its answer would land on this one.
            if requests.page == "search" { cancelRefresh() }
            return
        }
        request(page: "search", message: "Searching YouTube…", load: { [requests, searching] resolver, requestID in
            if let channel { return try await resolver.channelSearchPage(channel: channel, query: query) }
            return try await resolver.searchPage(query: query, filter: searching.filter) { partial in
                guard requests.isCurrent(requestID), !partial.isEmpty else { return }
                searching.page.show(part: partial.filter(searching.admits))
            }
        }) { library, fresh in
            let searching = library.searching
            searching.page.replace(with: FeedPage(videos: fresh.videos.filter(searching.admits), more: fresh.more), read: library.now())
        }
    }

    func filterSearch(_ filter: SearchFilter) {
        guard filter != searchFilter else { return }
        // Through `search`, which clears the old results and makes the change a step Back returns to.
        search(query: searchQuery, in: searchChannel, filter: filter)
    }

    // MARK: Paging

    /// Next pages are fetched when the grid nears its end rather than eagerly: one at a time, and only for the page on screen.
    /// This is the page that asked last.
    @ObservationIgnored private var pagedLast: Page?
    var loadingMore: Bool { pagedLast?.loadingMore == true }
    /// Bumped when a read for a page not on screen ends: a list end refused a next page while it ran (`loadMore` waits for
    /// the one request at a time) and tries again.
    private(set) var requestsIdled = 0
    /// History's pages are the account's: none while this Mac's own history is shown under the same page.
    func hasMore(_ page: String) -> Bool { self.page(page).more != nil && (page != "history" || historySource == .youtube) }
    func loadMoreError(_ page: String) -> String? { self.page(page).moreError }
    private func cancelMore() { pagedLast?.cancelMore() }
    func loadMore(_ page: String, retry: Bool = false) {
        guard page == selectedPage, !loadingMore, requests.active == nil, hasMore(page) else { return }
        let state = self.page(page)
        pagedLast = state
        if page == "search" { state.loadMore(retry: retry, admits: searching.admits) } else { state.loadMore(retry: retry) }
    }

    // MARK: The account's lists

    func loadWatchLater(force: Bool = false) { loadAccountVideos(watchLater: true, force: force) }
    private func loadAccountHistory(force: Bool = false) { loadAccountVideos(watchLater: false, force: force) }

    private func loadAccountVideos(watchLater: Bool, force: Bool) {
        let page = watchLater ? "watchLater" : "history", state = self.page(page)
        // One kept from the last launch ends at what was saved, with no next page, however fresh.
        guard force || stale(state.read) || !state.paginationInitialized else { return }
        let revision = self.watchLater.revision
        request(page: page, message: watchLater ? "Loading Watch Later…" : "Loading YouTube history…",
                load: { [account] resolver, _ in
                    guard account.signedIn == true else { throw PremiumSession.missing }
                    return watchLater ? try await resolver.watchLaterPage() : try await resolver.accountHistory()
                },
                accept: { !watchLater || $0.watchLater.isCurrent(revision) },
                arrivals: \.videos) { library, fresh in
            // An authenticated empty playlist/history is valid and clears its cache. Both go further back as you scroll.
            library.page(page).replace(with: fresh, read: library.answeredAt)
        }
    }

    /// Watch Later and its changes on their way.
    let watchLater: WatchLater
    var changingWatchLater: Set<String> { watchLater.changing }
    func isInWatchLater(_ id: String) -> Bool { watchLater.contains(id) }
    func wantsInWatchLater(_ id: String) -> Bool { watchLater.wants(id) }
    @discardableResult func setWatchLater(video: FeedVideo, saved: Bool) -> WatchLater.Change { watchLater.set(video, saved: saved) }

    private func heard(_ event: WatchLater.Event) {
        switch event {
        case .changed: save()
        case .readAgain: if selection == .watchLater { loadWatchLater() }
        case .failed(let error): self.error = error.localizedDescription
        }
    }

    /// The channels followed.
    let subscriptions: Subscriptions
    var channels: [Channel] { subscriptions.channels }
    /// The followed channels with these words in their names, still alphabetical; all of them for none.
    func channels(named words: String) -> [Channel] { words.isEmpty ? channels : channels.filter { $0.title.localizedCaseInsensitiveContains(words) } }
    var syncingSubscriptions: Bool { subscriptions.syncing }
    var changingChannels: Set<String> { subscriptions.changing }
    func isFollowing(_ id: String) -> Bool { subscriptions[id] != nil }
    func wantsToFollow(_ id: String) -> Bool { subscriptions.wants(id) }
    func changeSubscription(_ channel: Channel, subscribed: Bool) { subscriptions.change(channel, subscribed: subscribed) }
    func syncSubscriptions() { subscriptions.sync() }
    /// Coming back to the app: subscriptions made on a phone or the web reach the sidebar, and Latest's fourteen days, without Manage
    /// Subscriptions.
    func syncSubscriptionsIfDue() { subscriptions.syncIfDue() }

    private func heard(_ event: Subscriptions.Event) {
        switch event {
        case .read(let left, let joined):
            if joined || !left.isEmpty { markLatestStale(lacksChannel: joined) }
            // A subscription sync must not eject a channel being browsed.
            if let shown = left.first(where: { $0.id == selection.channelID }) ?? selectedChannel, !isFollowing(shown.id) { browsedChannel = shown }
            let kept = Set(channels.map(\.id)).union(browsedChannel.map { [$0.id] } ?? [])
            for id in recentChannelPages where !kept.contains(id) { page(id).forgetAnswer() }
            recentChannelPages.removeAll { !kept.contains($0) }
            if let running = requests.page, Self.isChannelPage(running), !kept.contains(running) { cancelRefresh() }
            if let shown = selection.channelID, !kept.contains(shown) { selection = .latest }
            updateChannelFacts(); save()
        case .changed(let channel, subscribed: true):
            // The page's own details when it has them: its picture, for one.
            if channel.avatarURL == nil, let picture = page(channel.id).channel?.avatarURL {
                subscriptions.update(Channel(id: channel.id, title: channel.title, avatarURL: picture))
            }
            updateChannelFacts(); markLatestStale(lacksChannel: true); save()
        case .changed(let channel, subscribed: false):
            videos.removeAll { $0.channelID == channel.id }
            if selection.channelID == channel.id { browsedChannel = channel }
            else {
                page(channel.id).forgetAnswer()
                recentChannelPages.removeAll { $0 == channel.id }
                if requests.page == channel.id { cancelRefresh() }
            }
            markLatestStale(); save()
        case .settled: if latestStale { reloadLatestIfShown() }
        case .failed(let error): self.error = error.localizedDescription
        }
    }

    /// The channels followed changed: Latest is read again, now if it's the page on screen (once subscriptions settle), or
    /// when it's next opened.
    private func markLatestStale(lacksChannel: Bool = false) {
        latestStale = true
        if lacksChannel { latestLacksChannel = true }
        reloadLatestIfShown()
    }

    /// Next turn, so it runs after the change that asked for it (the subscription's revision bump, the channel list).
    private func reloadLatestIfShown() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.selection == .latest, self.changingChannels.isEmpty, self.requests.page != "latest" else { return }
            self.loadSelectedPageIfNeeded()
        }
    }

    // MARK: What's kept between launches

    /// Of each list, as much as a launch draws; the rest comes back as you scroll. Latest is kept whole (`FeedMerge.limit`).
    private static let savedVideos = 100, savedChannelVideos = 30

    /// What the last launch left, less what no longer holds.
    private func show(_ saved: FeedCache.Contents) {
        subscriptions.show(saved)
        latestStale = saved.latestStale; latestLacksChannel = saved.latestLacksChannel
        func fill(_ key: String, _ limit: Int) {
            guard let kept = saved.pages[key] else { return }
            let page = self.page(key)
            page.videos = Array(kept.videos.lazy.filter(\.isPlausible).prefix(limit)); page.read = kept.read
            page.channel = kept.channel; page.header = kept.header
        }
        fill("latest", FeedMerge.limit); fill("home", Self.savedVideos); fill("watchLater", Self.savedVideos); fill("history", Self.savedVideos)
        videos.sort { ($0.timestamp ?? 0) > ($1.timestamp ?? 0) }
        if let fresh = saved.pages["fresh"], let built = fresh.read, now().timeIntervalSince(built) < Self.freshShelfLife {
            freshVideos = Array(fresh.videos.filter(\.isPlausible).prefix(Self.freshSaved)); freshBuiltAt = built
        }
        recentChannelPages = saved.pages.compactMap { id, page in page.read.flatMap { subscriptions[id] == nil ? nil : (id, $0) } }
            .sorted { $0.1 > $1.1 }.prefix(Self.recentPageLimit).map(\.0)
        for id in recentChannelPages { fill(id, Self.savedChannelVideos) }
    }

    /// Hands everything as it is to the cache, which writes what changed.
    private func save() {
        var contents = FeedCache.Contents()
        subscriptions.save(in: &contents)
        // An answer still waiting for the top of the page isn't in `videos`: the next launch asks for it again.
        contents.latestStale = latestStale || page("latest").held != nil; contents.latestLacksChannel = latestLacksChannel
        func keep(_ key: String, _ limit: Int) {
            let page = self.page(key)
            contents.pages[key] = .init(videos: Array(page.videos.prefix(limit)), read: page.read, channel: page.channel, header: page.header)
        }
        keep("latest", FeedMerge.limit)
        for key in ["home", "watchLater", "history"] { keep(key, Self.savedVideos) }
        for id in recentChannelPages { keep(id, Self.savedChannelVideos) }
        if !freshVideos.isEmpty { contents.pages["fresh"] = .init(videos: Array(freshVideos.prefix(Self.freshSaved)), read: freshBuiltAt) }
        cache.save(contents)
    }
    /// Waits for what's been saved; called before quitting and by checks that reopen the file.
    func flush() { cache.flush() }
}

#if DEBUG || DEV_HARNESS
extension Library {
    func devSetPageError(_ message: String?) { selectedPageState.error = message.map { AppFailure(message: $0) } }
    /// A page request or a next page is under way, or a channel tab is loading: `redraws` waits for this to settle.
    var devBusy: Bool {
        requests.active != nil || loadingMore || channelPages.loading
    }
}
#endif
