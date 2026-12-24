import AppKit
import UniformTypeIdentifiers
import Observation
import TubeCore

/// Everything the views share: the stores, where you are (`navigator`), and the actions that cross screens.
/// Views read only the properties they show, so a change re-renders only those views.
@MainActor @Observable
final class AppModel {
    let library: Library
    let playback: PlayerModel
    let hoverPreview = HoverPreview()
    let session: PremiumSession
    let playbackLibrary: PlaybackLibrary
    let personal: PersonalLibrary
    let edits: UndoableEdits
    let navigator: Navigator
    let gestures = NavigationGestures()
    @ObservationIgnored let hero = HeroAnimator()

    var sidebarVisible = true
    var showingQueue = false
    /// Counts app activations, so look-ahead work can run again when the user comes back.
    var activations = 0
    var showingPalette = false
    /// The `?` cheat sheet over the window (`ShortcutSheet`), also Help ▸ Keyboard Shortcuts (⌘/).
    var showingShortcuts = false
    /// The commands and channels last used from ⌘K, listed first when it opens and ranked a little higher. This Mac only.
    var paletteRecents: PaletteRecents = UserDefaults.standard.data(forKey: AppModel.paletteRecentsKey)
        .flatMap { try? JSONDecoder().decode(PaletteRecents.self, from: $0) } ?? PaletteRecents() {
        didSet { if let data = try? JSONEncoder().encode(paletteRecents) { UserDefaults.standard.set(data, forKey: Self.paletteRecentsKey) } }
    }
    static let paletteRecentsKey = "paletteRecents"
    var managingSubscriptions = false
    let suggester = SearchSuggester()
    /// Dismissed videos come back for this session from ⌘K ("Show Dismissed Videos").
    var showDismissed = false
    /// The card with the arrow keys' ring, a video or a channel; nil while the pointer drives. Where the arrows go on from after that is
    /// the page's to remember (`PageMemory.ring`).
    var ringed: String?
    /// The video with the ring while it's in sight, whatever page it's on: what ⌘K acts on, as the grid's keys do. The grid on show
    /// answers (`GridRing`).
    @ObservationIgnored var ringedVideo: () -> FeedVideo? = { nil }
    /// What a key just did where the card doesn't show it, said briefly at the foot of the window (`ConfirmationNotice`).
    private(set) var confirmation: (text: String, id: UUID)?
    func confirm(_ text: String) { confirmation = (text, UUID()) }
    func clearConfirmation(_ id: UUID) { if confirmation?.id == id { confirmation = nil } }
    /// The card under the pointer, which the grid's keys act on when no card has the ring.
    @ObservationIgnored var hoveredCard: String?
    var searchFocusRequest = 0
    /// ↓ from the search field onto its results: the grid takes the keys and its ring starts on the first card in view.
    var gridEntryRequest = 0
    /// Edit ▸ Select Videos: Latest starts (or stops) selecting.
    var selectVideosRequest = 0
    /// The watch page's player, in window points; its height is what the watch page last asked for.
    @ObservationIgnored var playerFrame: CGRect = .zero
    /// The watch page's stage has scrolled out of view: the mini picture shows the video in the corner.
    var stageScrolledAway = false
    /// Asks the watch page to scroll back up to the stage (a click on the mini picture while watching).
    var watchTopRequest = 0
    /// The detail column in window points, where the mini picture floats.
    @ObservationIgnored var detailFrame: CGRect = .zero
    /// The channel whose banner is under the toolbar now; nil once it's scrolled away.
    var bannerShown: String?

    init(library: Library, playback: PlayerModel, session: PremiumSession, playbackLibrary: PlaybackLibrary, personal: PersonalLibrary,
         undoManager: @escaping @MainActor () -> UndoManager? = AppModel.windowUndoManager) {
        self.library = library; self.playback = playback; self.session = session
        self.playbackLibrary = playbackLibrary; self.personal = personal
        edits = UndoableEdits(playbackLibrary: playbackLibrary, personal: personal, library: library, undoManager: undoManager)
        navigator = Navigator(library: library)
        navigator.uncover = { [weak self] in self?.closePanels(); self?.hidePlayer() }
        navigator.pageHolds = { [weak self] in self?.pageHolds($0) ?? false }
        gestures.ways = { [weak self] in
            guard let self, !self.playback.fullScreenMode, !self.showingPalette else { return nil }
            return (self.expandedPlayer || self.navigator.canGoBack, !self.expandedPlayer && self.navigator.canGoForward)
        }
        gestures.goBack = { [weak self] in self?.goBack() }
        gestures.goForward = { [weak self] in self?.goForward() }
        playback.library = playbackLibrary
        playback.leaveWatchPage = { [weak self] in self?.goBack() }
        library.updateChannelFacts()
        library.channelPages.fetchStreams = { try await PublicChannel.streams(for: $0) }
        library.channelPages.fetchPlaylists = { try await PublicChannel.playlists(for: $0) }
        library.channelPages.fetchAbout = { try await PublicChannel.about(for: $0) }
        library.channelPages.fetchSortedUploads = { try await PublicChannel.sortedUploads(for: $0, sort: $1) }
        library.buildFresh = { [weak library, weak playbackLibrary, weak personal] in
            guard let library, let playbackLibrary, let personal else { throw CancellationError() }
            let history = playbackLibrary.history
            return try await FreshPicksStore.build(.init(
                history: history, followed: Set(library.channels.map(\.id)),
                excluded: Set(history.map(\.id)).union(playbackLibrary.dismissedIDs),
                hiddenChannels: Set(personal.state.hiddenChannels.map(\.id))))
        }
        library.searching.fetchExtras = { try await PublicChannel.searchExtras(query: $0) }
        playback.overlayOpen = { [weak self] in self.map { $0.showingShortcuts || $0.showingPalette } ?? false }
        playback.showShortcuts = { [weak self] in self?.showingShortcuts = true }
        playback.toggleUpNext = { [weak self] in self?.showingQueue.toggle() }
        playback.focusSearch = { [weak self] in self?.focusSearch() }
        playback.playNextInQueue = { [weak self] in self?.playNext() ?? false }
        playback.signIn = { [weak self] in
            guard let self else { return }
            // The sheet is the window's, which full screen covers.
            if self.playback.fullScreenMode { self.playback.toggleFullScreen() }
            MainWindow.front { self.session.openSignIn() }
        }
        library.connectionTrouble = { [weak self] trouble in self?.feedNeedsNetwork(trouble) }
        library.accountChanged = { [weak self] same in
            self?.edits.forget()
            if !same { self?.navigator.forget() }
        }
        let cleaner = WatchLaterCleaner(library: library, edits: edits)
        playback.onWatchFinished = { cleaner.finished($0, reachedEnd: $1, position: $2) }
    }

    /// Before a backup replaces this Mac's lists: what's playing stops, and ⌘Z keeps nothing that would put the old ones back.
    func prepareForRestore() { playback.stop(); edits.forget() }

    /// Held only while a feed page has failed for want of the network.
    @ObservationIgnored private var feedNetworkWait: NetworkWait?
    @ObservationIgnored var networkPath = NetworkWait.system
    private func feedNeedsNetwork(_ trouble: Bool) {
        guard trouble else { feedNetworkWait = nil; return }
        guard feedNetworkWait == nil else { return }
        feedNetworkWait = NetworkWait(path: networkPath, delay: { 1 }, returned: { [weak self] in
            self?.feedNetworkWait = nil
            self?.library.retryAfterConnectionReturned()
        })
    }

    /// `expandedPlayer`, a moment late for what doesn't need to move with the page: toolbar, title and the sidebar's selection.
    /// Their relayout is the costliest part of opening or leaving a video, so it waits until the transition is over.
    var chromeExpanded = false
    /// While watching, no sidebar row is current. Later again than the toolbar.
    var sidebarSelectionCleared = false
    var expandedPlayer: Bool { playback.hasSelection && playback.showingPlayer }

    /// The playing video's suggestions as "More to watch" and the end screen offer them: no hidden channel, nothing queued
    /// (it shows above), nothing dismissed unless dismissed videos are being shown.
    var relatedToOffer: [RelatedVideo] {
        let queue = playbackLibrary
        return playback.related.filter {
            !personal.isHidden($0.video.channelID) && !queue.isQueued($0.video.id) && (showDismissed || !queue.dismissedIDs.contains($0.video.id))
        }
    }

    /// The main window's, which the Edit menu's Undo is.
    static func windowUndoManager() -> UndoManager? {
        let manager = MainWindow.window?.undoManager
        // Unlimited by default, and a clear or shuffle keeps the whole queue: a long session's worth is plenty at 100.
        if let manager, manager.levelsOfUndo == 0 { manager.levelsOfUndo = 100 }
        return manager
    }

    // MARK: Navigation

    /// Goes wherever a route points, with its details: a page, or a video at its time.
    func open(_ route: Route) {
        guard route.isWatch else { navigator.open(route); return }
        navigator.dropLink()
        if let url = route.watchURL { playback.open(url.absoluteString) }
    }

    /// A line from the search field or the palette: a YouTube link goes where it points. Anything else comes back as the words to search for.
    func followLink(_ text: String) -> String? {
        if case .shorts = VideoLink.searchInput(text) { playback.error = "Shorts aren’t supported."; return nil }
        guard let route = Route(youTubeLink: text) else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if case .search(let query, _) = route {
            // A channel's handle or custom link opens the channel, as YouTube does; only YouTube knows which channel it is.
            if navigator.openChannelLink(text, otherwise: query) { return nil }
            // A results link is words to search for, like typing them.
            return query
        }
        open(route)
        return nil
    }

    /// Out of full screen, then off the watch page, then back through the pages.
    func goBack() {
        closePanels()
        if playback.fullScreenMode { playback.toggleFullScreen() }
        else if expandedPlayer {
            hidePlayer()
            library.loadSelectedPageIfNeeded()
        }
        else { navigator.goBack() }
    }

    func goForward() {
        if !expandedPlayer && !playback.fullScreenMode { navigator.goForward() }
    }

    /// ⌘K and the shortcuts, when a menu's key moves on to something behind them.
    private func closePanels() {
        if showingPalette { showingPalette = false }
        if showingShortcuts { showingShortcuts = false }
    }

    private var mainWindowResponder: NSResponder? { MainWindow.window?.firstResponder }

    /// The palette's field still holds the keys as it fades: they go to the video, or to no one, which is the page (`GridKeys`).
    func returnKeysFromPalette() {
        let window = MainWindow.window
        guard expandedPlayer else { window?.makeFirstResponder(nil); return }
        func video(in view: NSView) -> PlayerContainer? { view as? PlayerContainer ?? view.subviews.lazy.compactMap(video).first }
        if let view = window?.contentView.flatMap(video) { window?.makeFirstResponder(view) }
    }

    /// The page isn't under a video or ⌘K.
    var pageInView: Bool { !expandedPlayer && !showingPalette }
    /// Unless you've gone on to type somewhere (keys in the grid act on the selected video), or are arrowing through the sidebar or
    /// between History's two lists.
    var canFocusGrid: Bool {
        pageInView && !(mainWindowResponder is NSText) && !(mainWindowResponder is NSTableView) && !(mainWindowResponder is NSSegmentedControl)
    }
    var searchesPage: Bool { navigator.searchesPage }
    /// Whether a page narrowed to these words has anything left on it.
    func pageHolds(_ words: String) -> Bool {
        let words = words.trimmingCharacters(in: .whitespaces)
        return library.selection == .channels ? !library.channels(named: words).isEmpty
            : playbackLibrary.history.contains { FeedListing.matches($0.video, words) }
    }

    /// Return in the search field. A page the words have narrowed stays, unless nothing on it has them: then they're for YouTube.
    func submitSearch() {
        guard let query = followLink(navigator.searchText) else { navigator.searchText = ""; return }
        // Return in an empty field: nothing to search for, so the page (or the video) stays.
        guard !query.isEmpty, !(searchesPage && pageHolds(query)) else { return }
        // Results are on the page under the video; when that's already the search page, nothing else would uncover it.
        hidePlayer()
        suggester.remember(query)
        library.search(query: query, in: library.selectedChannel ?? (library.selection == .search() ? library.searchChannel : nil))
    }

    func focusSearch() {
        closePanels()
        if playback.fullScreenMode { playback.toggleFullScreen() }
        hidePlayer()
        // Hiding the native responder can make AppKit choose a default control; focus after that transaction.
        DispatchQueue.main.async { [self] in if !playback.showingPlayer { searchFocusRequest &+= 1 } }
    }

    /// One you follow or have open, or, by its last video's word, one you've watched.
    func channel(forID id: String) -> Channel? {
        library.channel(forID: id) ?? playbackLibrary.history.lazy.map(\.video).first { $0.channelID == id && !$0.channelTitle.isEmpty }
            .map { Channel(id: id, title: $0.channelTitle, avatarURL: $0.avatarURL) }
    }

    func channelAction(for video: FeedVideo) -> (() -> Void)? {
        guard Channel.isValidID(video.channelID) else { return nil }
        return { [self] in navigator.browseChannel(library.channel(forID: video.channelID) ?? Channel(id: video.channelID, title: video.channelTitle)) }
    }

    // MARK: Playback and its transitions

    static let lookAheadKey = "resolveLatestAhead"
    /// Look-ahead works only for someone looking at the app. The harness's `frontmost on` stands in for that.
    private static var appActive: Bool {
        #if DEV_HARNESS
        if DevHarness.pretendFrontmost { return true }
        #endif
        return NSApp.isActive
    }

    /// Resolves the newest few videos in Latest while nothing else is happening, so the likeliest clicks start
    /// from the stream and index caches (about 0.2 s to a frame instead of 0.7 s). No media or disk writes.
    func resolveAhead(_ videos: [FeedVideo]) async {
        guard UserDefaults.standard.object(forKey: Self.lookAheadKey) as? Bool ?? true, !videos.isEmpty else { return }
        WarmResolver.shared.warm()
        do {
            // Let the feed settle and the first frame of anything just clicked win the network.
            try await Task.sleep(for: .seconds(1.5))
            for video in videos {
                try Task.checkCancellation()
                let height = playback.maxHeight, av1 = playback.allowsAV1(video.url)
                if Resolver.cachedPlayback(Resolver.playbackCacheKey(video.url, height: height, av1: av1)) != nil { continue }
                guard Self.appActive, session.connected, lookAheadIdle, playback.canPrefetch(video) else { return }
                let epoch = PremiumSession.generation
                do {
                    // The start indexes too (two small range reads), so the click skips straight to buffering.
                    if let stream = try await PlaybackPrefetch.resolveSubscription(video.url, height: height, av1: av1),
                       Self.appActive, lookAheadIdle { await IndexedMedia.warm(stream) }
                } catch {
                    try Task.checkCancellation()
                    try PremiumSession.check(epoch)
                    if FailureMessage.isConnectionFailure(error) { return }
                }
                try await Task.sleep(for: .milliseconds(700))
            }
        } catch {
            return
        }
    }

    /// Nothing is playing, loading or about to play, so look-ahead work cannot compete with it.
    var lookAheadIdle: Bool {
        !expandedPlayer && !playback.loading && !playback.isPlaying
            && !(playback.hasSelection && playback.wantsToPlay)
    }

    static var playbackInputTime: TimeInterval? {
        #if DEBUG || DEV_HARNESS
        let event = DevHarness.dispatchedInput ?? NSApp?.currentEvent
        #else
        let event = NSApp?.currentEvent
        #endif
        return event.flatMap { [.leftMouseUp, .keyDown].contains($0.type) ? $0.timestamp : nil }
    }

    func play(_ video: FeedVideo, previewOwner: UUID? = nil, feedHoverEnteredAt: TimeInterval? = nil, pressPreparationAt: TimeInterval? = nil, fromFeedCard: Bool = false) {
        let inputTime = Self.playbackInputTime
        navigator.dropLink()
        // Return on the ring's own card keeps it, for coming back to. Any other way of playing puts the pointer in charge.
        if ringed != video.id { ringed = nil }
        let sourceFrame = !expandedPlayer && !playback.floatingPlayerOpen ? hero.cardFrame?(video.id) : nil
        // A preview carries on where it is only for a video that starts from the beginning: not one with a position here or, signed in, on the account.
        let resumes = AccountResume.start(localResume: playbackLibrary.resumePosition(for: video.id), account: playback.accountStart(video.id),
                                          record: playbackLibrary.state.record(for: video.id), duration: video.duration) != nil
        // Unless the preview was scrubbed: that point was chosen.
        let preview: HoverPreview.Handoff? = if let previewOwner, !resumes || hoverPreview.wasScrubbed(owner: previewOwner) {
            hoverPreview.handoff(owner: previewOwner, capturePicture: sourceFrame != nil, carrying: !expandedPlayer && playback.canCarry(video))
        } else {
            nil
        }
        if let from = sourceFrame {
            let contents: Any?
            if let picture = preview?.picture { contents = picture }
            else { contents = Thumbnail.primaryURL(videoID: video.id, listing: video.thumbnailURL).flatMap { cachedArtwork($0, pixels: 320) } }
            if let contents {
                // With the preview playing on there's nothing to hurry for: the flight goes all the way.
                hero.fly(contents: contents, live: preview?.carried, from: from, to: playerTargetFrame, fromRadius: 10, toRadius: WatchLayout.cornerRadius, toStage: true, revealOnReady: preview?.carried == nil)
            }
        }
        let hoverSeconds = fromFeedCard ? feedHoverEnteredAt.map { max(0, (inputTime ?? ProcessInfo.processInfo.systemUptime) - $0) } ?? 0 : nil
        let pressLead = pressPreparationAt.flatMap { pressedAt -> Double? in
            guard NSApp?.currentEvent?.type == .leftMouseUp, let inputTime,
                  (0...2).contains(inputTime - pressedAt) else { return nil }
            return inputTime - pressedAt
        }
        playback.openVideo(video, startAt: preview?.seconds, preview: preview?.carried,
                           origin: StartOrigin(inputTime: inputTime, hoverPreviewPosition: preview?.seconds, hoverSeconds: hoverSeconds, pressLeadSeconds: pressLead))
    }

    /// The one way to the queue's next video (`PlayerControls.perform(.next)`): the ⏭ discs, ⇧N, the Playback menu and the media key.
    /// It plays where the current one is (the watch page, full screen, the mini picture or the Floating Player), as the queue's own
    /// step at the end of a video does; with nothing open, as a click on it would. False when there's none.
    private func playNext() -> Bool {
        guard !library.signedOut, let next = playbackLibrary.nextVideo else { return false }
        playback.noteChoice()
        if playback.hasSelection { playback.openVideo(next, revealPlayer: false, trigger: .queue) } else { play(next) }
        return true
    }

    /// The picture's own rectangle on the watch page at 16:9, before the page has laid out.
    private var playerTargetFrame: CGRect {
        guard !detailFrame.isEmpty else { return .zero }
        return WatchLayout.fit(aspect: playback.videoAspectRatio, in: WatchLayout.stageFrame(in: detailFrame, aspect: playback.videoAspectRatio))
    }

    /// Leaves the watch page; the paused picture shrinks into the mini player.
    func hidePlayer() {
        guard playback.showingPlayer else { return }
        // Full screen stands on the watch page: going elsewhere leaves it, or its window would stay up without its keys.
        if playback.fullScreenMode { playback.toggleFullScreen() }
        // A video that failed has nothing to keep playing: leaving its page closes it, rather than shrinking an empty
        // picture into the mini player and repeating its message as a notice over the page you went to.
        if playback.phase == .failed {
            playback.stop()
            playback.error = nil
            return
        }
        // The stage's real place, in case the page has scrolled; off screen, there's nothing to shrink.
        let from = WatchLayout.fit(aspect: playback.videoAspectRatio, in: playerFrame)
        playback.showingPlayer = false
        // Not a finished video: the last frame is usually black.
        let still = playback.hasSelection && !playback.audioOnlyInstalled && playback.phase != .ended ? playback.surfaces.host?.currentStill() : nil
        hero.miniStill?.show(still)
        if from.maxY > detailFrame.minY, let still {
            hero.fly(contents: still, from: from, to: miniPictureFrame, fromRadius: WatchLayout.cornerRadius, toRadius: Radius.card, gravity: .resizeAspect)
        }
    }

    /// Back to the watch page from the mini player; the same picture grows out of it.
    func showPlayer() {
        guard playback.hasSelection, !playback.showingPlayer else { return }
        if let still = playback.surfaces.host?.currentStill() {
            hero.fly(contents: still, from: miniPictureFrame, to: playerTargetFrame, fromRadius: Radius.card, toRadius: WatchLayout.cornerRadius, toStage: true, gravity: .resizeAspect)
        }
        playback.showingPlayer = true
        // After the mini picture has gone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in if self?.expandedPlayer == true { self?.hero.miniStill?.show(nil) } }
    }

    /// The mini picture's place: the stage shrinks into it and grows out of it.
    private var miniPictureFrame: CGRect { MiniPictureMetrics.frame(in: detailFrame, aspect: playback.videoAspectRatio) }

    // MARK: Sleep and quitting

    /// The Mac is going to sleep, with the main window open or not (Audio Only and the Floating Player play without it).
    func prepareForSleep() {
        playback.pauseForSleep()
        flush()
    }

    /// Everything stops. True when YouTube still has to be told of a watch or of a change to one of the account's lists, which is worth a
    /// moment (`QuitWait`): `done` then says when to go.
    func quit(done: @escaping @MainActor () -> Void) -> Bool {
        stop()
        return quitWait.begin(while: { [self] in
            playback.reportsWatch || !library.changingWatchLater.isEmpty || !library.changingChannels.isEmpty
        }, done: done)
    }
    @ObservationIgnored var quitWait = QuitWait()

    /// The last position is written as playback stops, and must be on disk before the app exits.
    func stop() {
        library.cancelRefresh()
        playback.stop()
        flush()
    }

    /// Waits for what's on its way to disk.
    func flush() { library.flush(); playbackLibrary.flush() }

    // MARK: Playlists

    /// Play All, Shuffle and Continue from #N: that video now, then the rest of the playlist (shuffled, for Shuffle), then
    /// what was already queued, within the queue's limit. ⌘Z puts the queue back as it was. A long playlist takes a while to read: whatever
    /// is chosen meanwhile stands, closing the player too.
    func playPlaylist(_ page: String, startingAt videoID: String? = nil, shuffle: Bool = false) async {
        let choice = playback.noteChoice(), limit = playbackLibrary.state.queueLimit
        let loaded = library.videos(forPlaylistPage: page)
        let start = videoID.flatMap { id in loaded.firstIndex { $0.id == id } } ?? 0
        var seen = Set<String>()
        var videos = await library.loadEntirePlaylist(page, limit: start + limit + 1).filter { seen.insert($0.id).inserted }
        guard library.selectedPage == page, playback.choice == choice else { return }
        if shuffle { videos = PlaylistTotals.shuffled(videos, seed: UInt64.random(in: 0...UInt64.max)) }
        let index = videoID.flatMap { id in videos.firstIndex { $0.id == id } } ?? 0
        guard let order = PlaylistTotals.playOrder(videos, from: index, queued: playbackLibrary.queue, limit: limit) else { return }
        edits.arrangeQueue(order.queue, name: shuffle ? "Shuffle Playlist" : "Play Playlist")
        ringed = nil
        play(order.first)
    }

    /// How far into a playlist Add All to Up Next reads.
    private static let playlistLimit = 500
    /// Add All to Up Next: as far as the queue has room, as one change ⌘Z takes back.
    func queuePlaylist(_ page: String) async {
        let fresh = await library.loadEntirePlaylist(page, limit: Self.playlistLimit).filter { !playbackLibrary.isQueued($0.id) }
        let whole = library.playlistLoaded(page, limit: Self.playlistLimit)
        let room = max(0, playbackLibrary.state.queueLimit - playbackLibrary.queue.count)
        let adding = Array(fresh.prefix(room))
        edits.enqueue(adding, name: "Add Playlist to Up Next")
        // Said, since it may be fewer than the playlist holds and the page may have been left meanwhile.
        confirm(Self.queuedPlaylistSummary(added: adding.count, full: fresh.count > room, whole: whole))
    }

    static func queuedPlaylistSummary(added: Int, full: Bool, whole: Bool) -> String {
        let count = added == 1 ? "1 video" : "\(added) videos"
        var parts = [added == 0 ? "Nothing added to Up Next" : "Added \(count) to Up Next"]
        if full { parts.append("Up Next is full") } else if !whole { parts.append("the rest didn’t load") }
        if added > 0 { parts.append("⌘Z undoes it") }
        return parts.joined(separator: " · ")
    }

    // MARK: A session that couldn't be read

    /// The Keychain didn't answer: asked again. A page's Try Again and coming back to the app.
    func retrySession(comingBack: Bool = false) {
        guard PremiumSession.unreadable != nil else { return }
        // Closing the Keychain's own question brings the app to the front too: a declined one would be up again at once.
        if comingBack, PremiumSession.answered.duration(to: .now) < .seconds(5) { return }
        session.retryUnreadable()
        if PremiumSession.unreadable == nil { library.sessionRead() }
    }
    func retryPage() { if PremiumSession.unreadable != nil { retrySession() } else { library.refreshCurrent() } }

    // MARK: The notice at the top of the window

    /// A playback failure on the watch page is said by the stage; a notice over it would say it twice.
    private var playbackNotice: String? { expandedPlayer && playback.playbackFailure != nil ? nil : playback.error }
    /// Said once: not over a page that failed for the same reason.
    private var sessionNotice: String? { session.error == library.pageError ? nil : session.error }
    /// What one of the stores or the player has to say, until it's dismissed; then what stays for as long as it lasts.
    private var passingNotice: String? {
        playbackNotice ?? (managingSubscriptions ? nil : library.error) ?? sessionNotice ?? playbackLibrary.error ?? personal.error
    }
    /// A store that couldn't read its file doesn't save to it (that would overwrite it): said for as long as it lasts, so a
    /// later message or a dismissal can't leave the session's changes quietly unsaved.
    var unsavedNotice: URL? { passingNotice == nil ? playbackLibrary.unreadableFile : nil }
    var notice: String? {
        passingNotice ?? unsavedNotice.map { "Changes aren’t being saved: \($0.lastPathComponent) couldn’t be read. The file is kept as it was; it’s tried again when you come back to the app." }
    }

    /// The ×, or Escape on the page. False when there's nothing to put away.
    @discardableResult
    func dismissNotice() -> Bool {
        guard passingNotice != nil else { return false }
        if playbackNotice != nil { playback.error = nil }
        else if !managingSubscriptions, library.error != nil { library.error = nil }
        else if sessionNotice != nil { session.error = nil }
        else if playbackLibrary.error != nil { playbackLibrary.error = nil }
        else { personal.error = nil }
        return true
    }

    /// Escape on a page: the notice over it goes first, then the ring.
    func clearNoticeOrRing() -> Bool {
        if dismissNotice() { return true }
        defer { ringed = nil }
        return ringed != nil
    }

    // MARK: Card actions

    enum Triage { case queue, playNext, watchLater, watched, dismiss }

    /// One of a card's actions, from its keys (Q ⇧Q W E X), its menu (the ••• on the picture, a right click) or ⌘K. They toggle, as the menu's
    /// items do; each can be undone with ⌘Z. False when nothing changed.
    @discardableResult
    func triage(_ video: FeedVideo, _ action: Triage) -> Bool {
        switch action {
        case .queue: return edits.toggleQueued(video)
        case .playNext: return edits.playNext(video)
        case .watchLater: toggleWatchLater(video); return true
        case .watched: edits.toggleWatched(video); return true
        case .dismiss: return edits.dismiss([video])
        }
    }

    /// Dismiss is for where the card goes with it: the feeds, and the videos beside one that's playing.
    func canDismiss(_ video: FeedVideo) -> Bool {
        !playbackLibrary.isDismissed(video.id) && (expandedPlayer || !FeedListing.keepsDismissed(library.selection))
    }

    func changeSubscription(_ channel: Channel, subscribed: Bool) { edits.setSubscribed(channel, subscribed) }

    /// Saved or removed. What it is now: true for saved.
    @discardableResult
    func toggleWatchLater(_ video: FeedVideo) -> Bool {
        let saved = !library.wantsInWatchLater(video.id)
        edits.setWatchLater(video, saved: saved)
        return saved
    }

    func removeFromHistory(_ video: FeedVideo) {
        if edits.removeFromHistory(video) { confirm("Removed from History · ⌘Z undoes it") }
    }

    /// ⌘↩ in the palette: the video plays in the Floating Player, and the window stays on the page you were on.
    func playInFloatingPlayer(_ video: FeedVideo) {
        playback.openVideo(video, revealPlayer: false, origin: StartOrigin(inputTime: Self.playbackInputTime))
        // Shown, never toggled: a second ⌘↩ while it's still opening would otherwise send it back to the main window.
        playback.showFloatingPlayer()
    }

    func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    /// The video where you are, for sharing or for what stays on the website.
    func linkAtCurrentTime(_ video: FeedVideo) -> URL {
        // Live, the position is in a window hours into the stream: as `t=` it would name nothing on YouTube or the replay.
        guard !playback.isLiveStream else { return video.url }
        let seconds = playback.player.currentTime().seconds
        guard seconds.isFinite, seconds >= 1, var parts = URLComponents(url: video.url, resolvingAgainstBaseURL: false) else { return video.url }
        parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "t", value: "\(Int(seconds))")]
        return parts.url ?? video.url
    }

    func loadedVideo(id: String) -> FeedVideo? { loadedVideos.first { $0.id == id } ?? playbackLibrary.state.record(for: id)?.video }

    /// The videos already in memory, for the palette and for links dropped on the queue; of History, the latest two thousand.
    var loadedVideos: [FeedVideo] {
        library.videos + library.homeVideos + library.watchLaterVideos + library.searchResults
            + playbackLibrary.queue + playbackLibrary.history.prefix(2_000).map(\.video) + playback.related.map(\.video)
            + (library.selectedChannel.map { library.videos(forChannelID: $0.id) } ?? [])
            + (library.selectedPlaylist.map { library.videos(forPlaylistPage: $0.page) } ?? [])
    }
}
