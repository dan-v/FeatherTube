import SwiftUI
import TubeCore

/// The browsing side of the window. This view doesn't read playback, so nothing here re-renders while a video plays.
struct FeedScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.drew("FeedScreen")
        #endif
        if app.library.selection == .channels {
            ChannelsView()
        } else {
            // A page has its own scroll view, so a new page starts at its own place rather than the last page's offset.
            // Each search is a page of its own too, with its own place to come back to.
            let search = app.library.selection == .search() ? app.library.searchKey : nil
            FeedPageView(route: app.library.selection, search: search)
                .id(app.library.selectedPage + (search.map { "\($0.hashValue)" } ?? ""))
                .transition(.opacity)
        }
    }
}

private struct FeedPageView: View {
    /// In page form, as the library holds it.
    let route: Route
    /// The key the library keeps this page's videos, paging and errors under.
    private var page: String { route.pageKey }
    /// The search this page shows, fixed when it was made: by the time it goes, the library already holds the next one.
    var search: Library.SearchKey? = nil
    @Environment(AppModel.self) private var app
    @AppStorage(PreferenceKey.cardWidth) private var cardWidth = CardSize.standard
    /// The page's width. Starts at the last page's width, so a page opening at the same width lays its grid out in its first pass instead of
    /// drawing empty at 0 and again once measured.
    @State private var width = Self.lastWidth
    @MainActor private static var lastWidth: CGFloat = 0
    /// Channel stacks opened in Latest, by day section; for this session only.
    @State private var expandedStacks: [String: Set<String>] = [:]
    @State private var grid = GridHandle()
    @State private var selecting = false
    @State private var selectedIDs: Set<String> = []
    /// Moves on at midnight and when the app comes back, so "Today" and "3 hours ago" are never yesterday's.
    @State private var day = 0
    /// A channel page's tab: its uploads, its Live tab (streams now and past broadcasts), its playlists or its About panel.
    @State private var channelTab = ChannelTab.videos
    /// The Videos tab's order, as its chips set it; Latest is the page's own feed.
    @State private var channelSort = ChannelSort.latest

    private var library: Library { app.library }
    private var channel: Channel? { library.selectedChannel }
    private var isLocalHistory: Bool { route == .history && library.historySource == .local }
    /// History's own toolbar search: what you type narrows it by title or channel as you type, here, with no request.
    /// Read only on History, so typing elsewhere doesn't redraw other pages.
    private var historyQuery: String { isLocalHistory ? app.navigator.searchText.trimmingCharacters(in: .whitespaces) : "" }
    private var anchorKey: String {
        page + (search.map { "\u{1F}\($0.query)\u{1F}\($0.channel ?? "")\u{1F}\($0.filter.hashValue)" } ?? "")
            // A channel's tabs and sorts are different lists, and so are the two histories: each keeps its own place (Popular's isn't Latest's).
            + (channel != nil ? "\u{1F}\(channelTab)\u{1F}\(channelSort)" : route == .history ? "\u{1F}\(library.historySource)" : "")
    }
    private var metrics: GridMetrics {
        let content = width - 2 * TubeStyle.gutter
        // A playlist is a numbered list, in its own order; everything else is cards.
        return route.playlistID != nil ? GridMetrics(tableWidth: content) : GridMetrics(width: content, minimumCard: cardWidth)
    }
    /// The channels and playlists YouTube put among these results: shown for a plain search (no filters, not inside a channel).
    private var searchExtras: SearchExtras? {
        guard route.isSearch, library.searchChannel == nil, library.searchFilter == SearchFilter(),
              let extras = library.searchExtras, extras.query == library.searchQuery, !extras.found.isEmpty else { return nil }
        return extras.found
    }
    /// The feed's columns, for playlist cards on a channel's Playlists tab.
    private var cardGrid: GridMetrics { GridMetrics(width: width - 2 * TubeStyle.gutter, minimumCard: cardWidth) }
    /// Latest's cards can be picked out in bulk, from Edit ▸ Select Videos or by ⌘-clicking one.
    private var canSelect: Bool { route == .latest }

    /// The videos the library holds for this page, or for the channel's tab and order.
    private var source: [FeedVideo] {
        switch route {
        case .home: return library.homeVideos
        case .search: return library.searchResults
        case .watchLater: return library.watchLaterVideos
        case .history: return isLocalHistory ? app.playbackLibrary.history.map(\.video) : library.accountHistoryVideos
        case .latest: return library.videos
        case .playlist: return library.videos(forPlaylistPage: page)
        default:
            switch channelTab {
            case .videos where channelSort != .latest: return library.channelPages.uploads(of: page, by: channelSort).videos
            case .videos: return library.videos(forChannelID: page)
            case .live: return library.channelPages.streams(of: page).videos
            case .playlists, .about: return []
            }
        }
    }

    private func listing(columns: Int) -> FeedListing {
        let known = app.playbackLibrary
        return FeedListing(route: route, source: source, columns: columns, showsDismissed: app.showDismissed, dismissed: known.dismissedIDs,
                           gone: UnavailableVideoStore.shared.goneIDs, isHidden: app.personal.isHidden, state: known.state, watched: isLocalHistory,
                           resumable: known.resumableIDs, query: historyQuery, expanded: expandedStacks, fresh: library.showsFresh ? library.freshVideos : [])
    }

    var body: some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.drew("FeedPageView")
        #endif
        ScrollViewReader { reader in
            ScrollView {
                content
                    // Never wider than the page: rows of placeholder cards are as wide as the last measure, and as a minimum that held
                    // the page there when the window got narrower, pushing the sidebar out of it.
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
                    // Clear of the floating selection bar, so the last row can still be reached under it.
                    .padding(.horizontal, TubeStyle.gutter).padding(.top, GridMetrics.topInset - 1).padding(.bottom, selecting ? 32 + Self.selectionBarClearance : 32)
                    // Over the padding too, so the top is the top.
                    .overlay(alignment: .top) { Color.clear.frame(height: 1).id("feed-top") }
            }
            .scrollContentBackground(.hidden)
            .coordinateSpace(name: "feed-scroll")
            .onAppear {
                // A Home shown from the saved copy, with no refresh yet, still gets its Fresh row.
                if route == .home, !library.homeVideos.isEmpty { library.refreshFresh() }
            }
            .onDisappear {
                if selecting, library.selection == route {
                    library.setFeedSelecting(false)
                }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { measured in
                Self.lastWidth = measured
                if measured != width { width = measured }
            }
            .onChange(of: app.navigator.topRequest) { _, _ in withAnimation(Motion.scroll) { reader.scrollTo("feed-top", anchor: .top) } }
        }
        .overlay(alignment: .top) { if !selecting { updatesPill } }
        .overlay(alignment: .bottom) {
            ZStack {
                if selecting { selectionBar.transition(Motion.reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity)) }
            }.animation(Motion.snappy, value: selecting)
        }
        .onChange(of: app.selectVideosRequest) { _, _ in
            guard canSelect, library.selection == route else { return }
            if selecting { endSelection() } else { beginSelection() }
        }
        .background(GridKeys(handle: handleKey))
        .onChange(of: app.gridEntryRequest) { _, _ in app.keyboardSelection = nil; app.ringIndex = nil; moveFocus(.down) }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in day += 1 }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in day += 1 }
    }

    /// The grid's single keys (`TubeCore.GridKey`): arrows or h j k l move a selection, Return or O plays it; Q queue (⇧Q
    /// next), W Watch Later, E watched, X dismiss, C channel, Y copy link, U Up Next, / search, ? the cheat sheet.
    private func handleKey(_ event: NSEvent) -> Bool {
        // Under the cheat sheet or ⌘K the grid is behind a dim: its keys would move, play or dismiss cards you can't see.
        guard !app.showingShortcuts, !app.showingPalette else { return false }
        if selecting, !app.expandedPlayer, event.keyCode == GridKey.Code.escape {
            endSelection()
            return true
        }
        // Selecting, Space picks the selected card out, as Return does.
        if selecting, !app.expandedPlayer, event.keyCode == GridKey.Code.space, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
           let video = keyTarget {
            toggleSelection(video)
            return true
        }
        // Space on a "+N" card shows the rest of that channel's day, as its badge does; anywhere else it's the page's.
        if !selecting, !app.expandedPlayer, event.keyCode == GridKey.Code.space, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
           let video = keyTarget {
            if grid.view?.content.card(video).more != nil { expand(video); return true }
        }
        if !app.expandedPlayer, let view = grid.view, let turn = PageTurn(event) { view.turn(turn); return true }
        guard !app.expandedPlayer,
              let key = GridKey.action(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                       shift: event.modifierFlags.contains(.shift),
                                       commandLike: !event.modifierFlags.isDisjoint(with: [.command, .control, .option])) else { return false }
        switch key {
        case .move(let direction): return moveFocus(direction)
        case .toggleUpNext: app.showingQueue.toggle(); return true
        case .search: app.focusSearch(); return true
        case .shortcuts: app.showingShortcuts.toggle(); return true
        case .clearSelection: return app.clearNoticeOrRing()
        default: break
        }
        guard let video = keyTarget else { return false }
        if selecting {
            if key == .play { toggleSelection(video); return true }
            return false
        }
        switch key {
        case .play: app.play(video)
        case .openChannel:
            guard let open = app.channelAction(for: video) else { return false }
            open()
        case .copyLink: app.copy(video.url)
        case .menu:
            // At the card, as a right-click would put it: below its picture's left edge.
            guard NSApp.keyWindow?.contentView != nil else { return false }
            VideoActions.popUp(for: video, app: app, below: grid.view?.pictureInWindow(video.id)?.offsetBy(dx: Space.s8, dy: 0))
        case .queue, .playNext, .watchLater, .watched, .dismiss: triage(video, key)
        default: return false
        }
        return true
    }

    /// The card a key acts on: never one that doesn't show it (the last one clicked is remembered for the arrows to start from).
    /// The ringed card; with the ring on a card that's no longer shown, the one under the pointer, whose buttons name the keys.
    private var keyTarget: FeedVideo? {
        GridKey.target(selection: app.keyboardSelection, active: app.keyboardActive, hovered: app.hoveredCard).flatMap(grid.video)
            ?? app.hoveredCard.flatMap(grid.video)
    }

    /// New videos arrived while you're scrolled down: they wait here rather than move what you're reading.
    private var updatesPill: some View {
        ZStack {
            if library.page(page).hasNews {
                Button { app.navigator.topRequest &+= 1; library.applyHeldUpdate() } label: {
                    Label("New Videos", systemImage: "arrow.up").font(TubeStyle.bodyEmphasis).padding(.horizontal, Space.s16).frame(height: 32).floatingSurface(in: Capsule()).elevation(.float, in: Capsule())
                }.buttonStyle(.plain).padding(.top, Space.float).transition(Motion.notice)
            }
        }.animation(Motion.snappy, value: library.page(page).hasNews)
    }

    @ViewBuilder private var content: some View {
        let _ = day
        let metrics = metrics, listing = width > 0 ? listing(columns: metrics.columns) : FeedListing()
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 1)
            if let channel { channelHeader(channel).padding(.bottom, Space.s24) }
            if let playlist = library.selectedPlaylist { PlaylistHeader(playlist: playlist, loaded: listing.videos).padding(.bottom, Space.s24) }
            if route.isSearch { SearchFilters().padding(.bottom, Space.s16) }
            if let found = searchExtras { SearchExtrasRows(found: found, grid: cardGrid).padding(.bottom, GridMetrics.rowSpacing) }
            // Over videos already showing, a banner; with nothing to show, the empty state says it alone.
            if let error = library.pageError, !listing.isEmpty { errorBanner(error).padding(.bottom, GridMetrics.rowSpacing) }
            if let channel, channelTab == .playlists { channelPlaylists(channel) }
            else if let channel, channelTab == .about { channelAbout(channel) }
            else if listing.isEmpty {
                empty(state, metrics: metrics)
                if channelTab == .videos, channelSort == .latest, let more, !library.refreshing, library.pageError == nil { continuationControl(more) }
            }
            else {
                FeedGrid(content: gridContent(listing, metrics: metrics), hooks: hooks, handle: grid, placeKey: anchorKey, scrolled: scrolled, settled: settled)
                if let more { moreFooter(more).padding(.top, metrics.rowGap) }
            }
        }
    }

    private static let selectionBarHeight: CGFloat = 44, selectionBarMargin: CGFloat = Space.float
    private static var selectionBarClearance: CGFloat { selectionBarHeight + selectionBarMargin }

    /// Floats over the grid only while selecting, so browsing Latest carries no bar and no inset for one.
    private var selectionBar: some View {
        let videos = layoutVideos
        var seen = Set<String>()
        let selected = videos.filter { selectedIDs.contains($0.id) && seen.insert($0.id).inserted }
        let dismissible = selected.filter { !app.playbackLibrary.isDismissed($0.id) }
        let queueable = selected.filter { !app.playbackLibrary.isQueued($0.id) }
        return HStack(spacing: 8) {
            Text("\(selected.count) selected").font(TubeStyle.control).foregroundStyle(.secondary).padding(.trailing, 8)
            Button("Select All Shown") { selectedIDs = Set(videos.map(\.id)) }
            Button("Add to Up Next") {
                app.edits.enqueue(queueable)
                endSelection()
            }.disabled(queueable.isEmpty)
            Button("Dismiss") {
                app.edits.dismiss(dismissible)
                endSelection()
            }.disabled(dismissible.isEmpty)
            Button("Done", action: endSelection).primaryButton()
        }
        // The app's own pills and float elevation, as the other floating capsules have.
        .pageButtons()
        .padding(.horizontal, Space.s12).frame(height: Self.selectionBarHeight)
        .floatingSurface(in: Capsule())
        .elevation(.float, in: Capsule())
        .padding(.bottom, Self.selectionBarMargin)
    }

    private func beginSelection(with video: FeedVideo? = nil) {
        if let video { selectedIDs.insert(video.id) }
        guard !selecting else { return }
        selecting = true
        library.setFeedSelecting(true)
    }

    private func toggleSelection(_ video: FeedVideo) {
        if !selectedIDs.insert(video.id).inserted { selectedIDs.remove(video.id) }
    }

    private func endSelection() {
        selectedIDs.removeAll()
        selecting = false
        library.setFeedSelecting(false)
    }

    /// What the grid shows, and how each card reads on this page.
    private func gridContent(_ listing: FeedListing, metrics: GridMetrics) -> GridContent {
        let app = app, stacks = listing.stacks, picked = selecting ? selectedIDs : nil, watchDates = isLocalHistory
        let showsDate = route != .history, showsChannel = channel == nil, table = metrics.table
        // Latest and History are about when; Home, search and a channel keep the views.
        let showsViews = route != .latest && route != .history
        // A playlist's numbers: each video's place in the list as shown, from 1.
        let numbers = table ? Dictionary(listing.videos.enumerated().map { ($1.id, $0 + 1) }, uniquingKeysWith: { first, _ in first }) : [:]
        return GridContent(sections: listing.sections.map { .init(title: $0.title, videos: $0.videos) }, card: { video in
            var card = GridCard(video, app: app, watched: watchDates ? app.playbackLibrary.state.record(for: video.id)?.updatedAt : nil,
                                showsDate: showsDate, showsChannel: showsChannel, showsViews: showsViews, avatar: !table)
            card.more = picked == nil ? stacks[video.id] : nil
            card.number = numbers[video.id]
            card.picked = picked.map { $0.contains(video.id) }
            return card
        }, shape: table ? GridShape(rowWidth: metrics.cardWidth) : GridShape(cardWidth: metrics.cardWidth), columns: metrics.columns, picks: selecting)
    }

    private var hooks: GridHooks {
        GridHooks(expand: expand, toggle: toggleSelection, beginPicking: canSelect ? { beginSelection(with: $0) } : nil,
                  picked: { layoutVideos.filter { selectedIDs.contains($0.id) } },
                  refresh: { if library.canRefreshSelection, !library.refreshing { library.refreshCurrent() } },
                  resize: metrics.table ? nil : { cardWidth = CardSize.step(cardWidth, by: $0) })
    }

    private func scrolled(_ view: GridView) {
        let away = view.pageOffset > 120
        guard library.selection == route, away != grid.away else { return }
        grid.away = away
        library.setFeedScrolled(away)
    }

    /// The page is where it was left, or at its top: where that is says whether a refresh held for the way back goes in.
    private func settled() {
        guard library.selection == route else { return }
        // Said of the list before it, if there was one on this page.
        grid.away = nil
        library.scrollSettled(away: (grid.view?.pageOffset ?? 0) > 120)
    }

    /// Opens the stack a card stands for, in its own day.
    private func expand(_ video: FeedVideo) {
        guard let section = grid.view?.content.sections.first(where: { $0.videos.contains { $0.id == video.id } }) else { return }
        expandedStacks[section.title, default: []].insert(video.channelID)
    }

    private var layoutVideos: [FeedVideo] { grid.videos }

    /// A list with a next page, and how it's asked for: the page's own, or a channel's videos in another order.
    private struct More {
        let list: Page
        /// `retry`: after a failure, or a page that added nothing.
        let load: (_ retry: Bool) -> Void
    }
    private var more: More? {
        guard channelTab == .videos else { return nil }
        guard channelSort == .latest else {
            let list = library.channelPages.uploads(of: page, by: channelSort)
            return list.more == nil ? nil : More(list: list) { list.loadMore(retry: $0) }
        }
        return library.hasMore(page) ? More(list: library.page(page)) { library.loadMore(page, retry: $0) } : nil
    }

    /// The next page is fetched when the grid's end comes within a screen of view, so it's usually there before you are.
    @ViewBuilder private func moreFooter(_ more: More) -> some View {
        if more.list.moreError != nil || more.list.manualContinuation {
            continuationControl(more)
        } else {
            // The shape of what's coming, so the next page settles into place instead of replacing a spinner.
            skeletonRow
                .onGeometryChange(for: Bool.self, of: { proxy in
                    proxy.frame(in: .named("feed-scroll")).minY < 2 * (proxy.bounds(of: .named("feed-scroll"))?.height ?? 0)
                }) { near in if near && !app.expandedPlayer { more.load(false) } }
                // Asked of the grid, not this view, whose last geometry can be from before a page arrived: trusting that loaded a big
                // channel page after page, to its first video.
                .onChange(of: more.list.loadingMore) { _, busy in
                    guard !busy else { return }
                    DispatchQueue.main.async { loadIfEndInView(more) }   // after the new rows' layout
                }
                .onChange(of: library.requestsIdled) { _, _ in loadIfEndInView(more) }
        }
    }
    private func loadIfEndInView(_ more: More) {
        if grid.view?.endInView == true && !app.expandedPlayer { more.load(false) }
    }

    @ViewBuilder private var skeletonRow: some View {
        let metrics = metrics
        Group {
            if metrics.table {
                HStack(spacing: Space.s12) {
                    Color.clear.frame(width: GridShape.number, height: 1)
                    Radius.shape(Radius.control).fill(TubeStyle.placeholder).frame(width: GridShape.listPicture.width, height: GridShape.listPicture.height)
                    VStack(alignment: .leading, spacing: 6) {
                        Radius.shape(Radius.chip).fill(TubeStyle.placeholder).frame(width: 260, height: 12)
                        Radius.shape(Radius.chip).fill(TubeStyle.placeholder.opacity(0.7)).frame(width: 140, height: 10)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: GridMetrics.spacing) {
                    ForEach(0..<metrics.columns, id: \.self) { _ in PlaceholderCard(width: metrics.cardWidth) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement().accessibilityLabel("Loading more videos")
    }

    @ViewBuilder private func continuationControl(_ more: More) -> some View {
        if more.list.loadingMore {
            InlineProgress(text: "Loading more videos…")
                .frame(maxWidth: .infinity, minHeight: 40)
        } else if let message = more.list.moreError {
            InlineBanner(text: message) { if library.pageNeedsAccount { reconnectButton } else { Button("Try Again") { more.load(true) } } }
        } else {
            Button("Load More Videos") { more.load(true) }.pageButtons()
                .frame(maxWidth: .infinity, minHeight: 40)
        }
    }

    /// What stands where the cards would: the page's own, or the channel tab's or order's.
    private var state: EmptyFeed {
        if channel != nil, channelTab == .live || channelSort != .latest {
            let live = channelTab == .live
            let list = live ? library.channelPages.streams(of: page) : library.channelPages.uploads(of: page, by: channelSort)
            return .list(loading: list.refreshing || list.read == nil, failure: list.error?.localizedDescription,
                         failed: live ? "Couldn’t load live streams" : "Couldn’t load videos", none: live ? EmptyFeed.noStreams : EmptyFeed.noUploads)
        }
        return .page(route, loading: library.refreshing,
                     failure: library.pageError.map { .init(message: $0, needsAccount: library.pageNeedsAccount) },
                     unknownChannel: route.channelID != nil && library.selectedChannel == nil,
                     search: .init(query: library.searchQuery, inChannel: library.searchChannel != nil, filtered: library.searchFilter != SearchFilter()),
                     historyQuery: historyQuery, localHistory: library.historySource == .local)
    }

    @ViewBuilder private func empty(_ state: EmptyFeed, metrics: GridMetrics) -> some View {
        switch state {
        case .loading:
            if metrics.table {
                VStack(alignment: .leading, spacing: metrics.rowGap + Space.s16) { ForEach(0..<6, id: \.self) { _ in skeletonRow } }.padding(.top, Space.s8)
            } else {
                LoadingGrid(metrics: metrics)
            }
        case .message(let message):
            PageMessage(symbol: message.symbol, title: message.title, detail: message.detail) {
                ForEach(message.actions, id: \.self) { action in
                    switch action {
                    case .signInAgain: reconnectButton.primaryButton()
                    case .tryAgain: Button("Try Again", action: tryAgain).disabled(library.refreshing).pageButtons()
                    case .clearFilters: Button("Clear Filters") { library.filterSearch(SearchFilter()) }.pageButtons()
                    case .load: Button("Load Videos", action: library.refreshCurrent).disabled(library.refreshing).primaryButton()
                    }
                }
            }
            // In the middle of the page, unless there's something above it.
            .pageCentered(channel == nil && library.selectedPlaylist == nil && searchExtras == nil)
        }
    }

    /// The tab or order on screen, or the page.
    private func tryAgain() {
        guard let channel, channelTab != .videos || channelSort != .latest else { app.retryPage(); return }
        if channelTab == .videos { library.channelPages.load(channelSort, of: channel, force: true) }
        else { library.channelPages.load(channelTab, of: channel, force: true) }
    }

    private var reconnectButton: some View {
        Button(app.session.connecting ? "Signing In…" : "Sign In Again…") { app.session.openSignIn() }
            .disabled(app.session.connecting)
    }

    private func errorBanner(_ error: String) -> some View {
        InlineBanner(text: library.pageErrorSummary ?? error, dismiss: library.dismissPageError) {
            if library.pageNeedsAccount {
                reconnectButton
            } else {
                Button("Try Again", action: app.retryPage).disabled(library.refreshing)
            }
        }
    }

    /// A channel's playlists in the feed's columns; each opens the playlist page.
    @ViewBuilder private func channelPlaylists(_ channel: Channel) -> some View {
        let grid = cardGrid
        if let playlists = library.channelPages.playlists.values[channel.id], !playlists.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) { ForEach(stride(from: 0, to: playlists.count, by: grid.columns).map { $0 }, id: \.self) { start in
                HStack(alignment: .top, spacing: GridMetrics.spacing) {
                    ForEach(playlists[start..<min(start + grid.columns, playlists.count)]) { PlaylistCard(playlist: $0, width: grid.cardWidth) }
                }
                .padding(.bottom, grid.rowGap)
            } }
        } else {
            let tab = library.channelPages.playlists
            empty(.list(loading: tab.loading.contains(channel.id) || tab.values[channel.id] == nil, failure: tab.errors[channel.id],
                        failed: "Couldn’t load playlists", none: EmptyFeed.noPlaylists), metrics: grid)
        }
    }

    @ViewBuilder private func channelAbout(_ channel: Channel) -> some View {
        if let about = library.channelPages.about.values[channel.id] {
            ChannelAboutText(page: about)
        } else if let message = library.channelPages.about.errors[channel.id] {
            PageMessage(failed: "Couldn’t load this channel’s details", message) {
                Button("Try Again") { library.channelPages.load(.about, of: channel, force: true) }.pageButtons()
            }
        } else {
            InlineProgress(text: "Loading…").frame(maxWidth: .infinity, minHeight: 320)
        }
    }

    /// The banner, the avatar and what YouTube says of the channel, then its tabs and, on Videos, the order chips.
    private func channelHeader(_ channel: Channel) -> some View {
        ChannelHeaderView(channel: channel, header: library.header(forChannelID: channel.id), width: max(0, width - 2 * TubeStyle.gutter),
                          freshness: FeedFreshness.label(updated: library.lastUpdated(for: page), failed: library.pageError != nil, refreshing: library.refreshing),
                          tab: $channelTab, sort: $channelSort)
            .onChange(of: channelTab, initial: true) { _, tab in
                app.navigator.channelViews[channel.id] = (tab, channelSort)
                library.channelPages.shownTab = tab == .videos ? nil : (channel.id, tab)
                library.channelPages.load(tab, of: channel)
            }
            .onChange(of: channelSort, initial: true) { _, sort in
                app.navigator.channelViews[channel.id] = (channelTab, sort)
                library.channelPages.shownSort = sort == .latest ? nil : (channel.id, sort)
                library.channelPages.load(sort, of: channel)
            }
            // A link or route that names a tab (`Route.channel(id, tab:)`) opens the channel there.
            .onChange(of: app.navigator.channelTabRequest, initial: true) { _, request in
                guard let request, request.channel == channel.id else { return }
                channelTab = request.tab
                if let sort = request.sort { channelSort = sort }
                app.navigator.channelTabRequest = nil
            }
            #if DEV_HARNESS
            // `channeltab TAB [latest|popular|oldest]`.
            .onReceive(NotificationCenter.default.publisher(for: DevHarness.channelTabNotification)) { note in
                let words = (note.object as? String ?? "").split(separator: " ").map(String.init)
                channelTab = words.first.flatMap(ChannelTab.init(rawValue:)) ?? .videos
                if let sort = words.dropFirst().first.flatMap(ChannelSort.init(rawValue:)) { channelSort = sort }
            }
            #endif
    }

    /// False where there are no cards to move between.
    @discardableResult
    private func moveFocus(_ direction: GridKey.Direction) -> Bool {
        guard let view = grid.view, !view.videos.isEmpty else { return false }
        app.keyboardActive = true
        let videos = view.videos, current = app.keyboardSelection.flatMap(view.index(of:))
        let next: Int?
        // The ring's card has gone (dismissed): the one that took its place.
        if current == nil, app.keyboardSelection != nil, let index = app.ringIndex { next = min(index, videos.count - 1) }
        else { next = view.layoutMap.move(direction, from: current) }
        guard let next else { return true }
        if videos[next].id != app.keyboardSelection { app.keyboardSelection = videos[next].id }
        app.ringIndex = next
        return true
    }

    /// Only Dismiss removes a card, so the selection moves on to the card that takes its place (⌘Z brings it back); the
    /// others toggle.
    private func triage(_ video: FeedVideo, _ key: GridKey) {
        let action: AppModel.Triage
        switch key {
        case .queue: action = .queue
        case .playNext: action = .playNext
        case .watchLater: action = .watchLater
        case .watched: action = .watched
        case .dismiss: action = .dismiss
        default: return
        }
        if action == .dismiss {
            app.keyboardSelection = GridFocus.selection(after: video.id, in: layoutVideos.map(\.id), current: app.keyboardSelection)
        }
        guard app.triage(video, action) else { return }
        // The card stays: the queue and watched chips say what happened, Watch Later and Play Next don't.
        switch action {
        case .watchLater: app.confirm((app.library.wantsInWatchLater(video.id) ? "Saved to Watch Later" : "Removed from Watch Later") + " · ⌘Z undoes it")
        case .playNext: app.confirm("Plays next · ⌘Z undoes it")
        case .dismiss: app.confirm("Dismissed · ⌘Z brings it back")
        default: break
        }
    }
}
