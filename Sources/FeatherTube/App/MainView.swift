import SwiftUI
import TubeCore

private struct LookAheadKey: Equatable { let ids: [String]; let activation: Int }

/// The window: signing in, until someone has, and then the app.
struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Group { if app.library.signedOut { SignInWindow() } else { MainView() } }
            .overlay(alignment: .top) { ShortcutSheetLayer() }
            .onChange(of: app.session.revision) { _, _ in
                app.playback.stop()
                if app.session.connected { app.library.refreshAfterConnecting(); app.library.syncSubscriptions() }
                else { app.showingPalette = false; app.managingSubscriptions = false }
            }
            // Coming back to the app refreshes a page older than 15 minutes (the same rule as switching to it).
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                app.personal.retryLoading(with: app.playbackLibrary)
                app.retrySession()
                app.session.signIn.cameBack()
                guard !app.library.signedOut, !app.playback.fullScreenMode else { return }
                app.library.loadSelectedPageIfNeeded(); app.library.refreshLatestQuietly(); app.library.syncSubscriptionsIfDue()
            }
    }
}

/// Sidebar, detail column, and what floats over both.
private struct MainView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.bodies += 1
        let _ = DevHarness.drew("MainView")
        #endif
        @Bindable var app = app
        NavigationSplitView(columnVisibility: Binding(get: { app.sidebarVisible ? .all : .detailOnly }, set: { app.sidebarVisible = $0 != .detailOnly })) {
            SidebarView().toolbar(removing: .sidebarToggle).navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
                .background(SidebarWidthKeeper())
        } detail: {
            DetailColumn()
        }
        // No background here: under the split view it showed through the sidebar, which lost the material a Mac sidebar has.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in app.activations &+= 1 }
        // Apart, so what it reads (the page, Latest's videos, history, the activation count) doesn't redraw the window.
        .background(LookAhead())
        // A YouTube link from a browser, or text holding one, opens where it points. The app's own drags are left to their targets.
        .onDrop(of: DroppedItems.types, delegate: WindowLinkDrop(app: app))
        .onExitCommand { if app.playback.fullScreenMode { app.playback.toggleFullScreen() } }
        // The window out of sight (hidden, minimised, covered), with or without a video: its decoded pictures go.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            guard let window = note.object as? NSWindow, MainWindow.isMain(window), !window.occlusionState.contains(.visible) else { return }
            app.hoverPreview.stop()   // no one sees it
            releaseDecodedArtwork()
        }
        // The displays asleep (the screen locked or dimmed with the app still in front): a preview under a resting pointer stops.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in app.hoverPreview.stop() }
        .overlay(alignment: .top) { PaletteLayer() }
        .sheet(isPresented: $app.managingSubscriptions, onDismiss: app.library.loadSelectedPageIfNeeded) { SubscriptionManager(library: app.library).background { LetsAppQuit() } }
        .sheet(isPresented: Binding(get: { app.session.signIn.step != .idle && !app.library.signedOut }, set: { if !$0 { app.session.signIn.dismiss() } })) { SignInSheet().background { LetsAppQuit() } }
        .overlay(alignment: .top) { ErrorNotice() }
        .background { PlaybackAnnouncer(model: app.playback) }
        .overlay(alignment: .bottom) { ConfirmationNotice() }
        .overlay { SwipeIndicator() }
        .overlay { HeroHost(animator: app.hero).allowsHitTesting(false).ignoresSafeArea().accessibilityHidden(true) }
    }
}

/// Resolves the likeliest next clicks ahead of them. Its own view: the window doesn't follow what it reads.
private struct LookAhead: View {
    @Environment(AppModel.self) private var app

    /// The likeliest next clicks: the newest unwatched videos at the top of Latest. Eight, about two rows: measured,
    /// clicks beyond the first four otherwise took 0.7-1.3 s; from the cache, 0.2-0.4 s. One resolve each, sequential.
    private static let lookAheadCount = 8
    private var lookAheadCandidates: [FeedVideo] {
        // Only as the account: with a session that can't be read, eight resolves on every activation would be eight more unaccounted
        // requests YouTube may answer with a bot check. A click or a hover still resolves at once.
        guard app.session.connected, app.library.selection == .latest, app.lookAheadIdle else { return [] }
        // A video a resolve found private, removed, members-only, age- or region-restricted isn't resolved again each activation.
        let dismissed = app.playbackLibrary.dismissedIDs, unavailable = UnavailableVideoStore.shared
        return Array(app.library.videos.lazy.filter { video in
            video.isPlausible && !dismissed.contains(video.id) && video.membersOnly != true && video.live != true
                && !unavailable.isKnownUnplayable(video.id)
                && !app.playbackLibrary.isWatched(video.id)
        }.prefix(Self.lookAheadCount))
    }

    var body: some View {
        Color.clear
            .task(id: LookAheadKey(ids: lookAheadCandidates.map(\.id), activation: app.activations)) { await app.resolveAhead(lookAheadCandidates) }
    }
}

/// The ⌘K palette and the dim behind it, built only while open.
private struct PaletteLayer: View {
    @Environment(AppModel.self) private var app
    /// Each opening is a new palette: one reopened while the last is still leaving starts empty instead of reviving it.
    @State private var openings = 0
    var body: some View {
        ZStack(alignment: .top) {
            if app.showingPalette {
                ModalPanel.scrim.ignoresSafeArea().onTapGesture { app.showingPalette = false }.transition(.opacity)
                palette.id(openings).padding(.top, ModalPanel.top).transition(Motion.notice)
                    .accessibilityAddTraits(.isModal)   // VoiceOver stays in it, not the grid behind
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.snappy, value: app.showingPalette)
        .onChange(of: app.showingPalette) { _, showing in
            guard !showing else { return }
            openings += 1
            app.returnKeysFromPalette()
        }
    }

    private var palette: some View {
        let library = app.library
        func keys(_ id: String) -> String? { ShortcutCatalog.keys(id) }
        // Only what would do something here, as the menus have it enabled. A fixed ID for a title that flips, so it keeps its
        // "recently used" place either way.
        var commands = Route.goPages.map { page, key in PaletteCommand(page.name ?? "", page.symbol, { app.navigator.selectPage(page) }, keys: "⌘\(key)") }
        commands += AppCommand.allCases.filter { $0 != .palette && $0.applies(app) }.map { command in
            PaletteCommand(command.title(app), command.symbol(app), { command.perform(app) }, id: "cmd:" + command.rawValue, keys: command.keys)
        }
        // The selected card's actions, by name and key, as the grid's keys and the card's menu have them.
        if app.keyboardActive, let id = app.keyboardSelection, !app.expandedPlayer, let video = app.loadedVideos.first(where: { $0.id == id }) {
            let queued = app.playbackLibrary.isQueued(id)
            let detail = "Selected video"
            commands += [
                PaletteCommand("Play “\(video.title)”", "play.fill", { app.play(video) }, id: "sel:play", detail: detail, keys: "↩"),
                PaletteCommand("Play Next", "text.line.first.and.arrowtriangle.forward", { app.triage(video, .playNext) }, id: "sel:playNext", detail: detail, keys: keys("playNext")),
                PaletteCommand(queued ? "Remove from Up Next" : "Add to Up Next", "text.line.last.and.arrowtriangle.forward", { app.triage(video, .queue) },
                               id: "sel:queue", detail: detail, keys: "Q"),
                PaletteCommand(app.library.wantsInWatchLater(id) ? "Remove from Watch Later" : "Save to Watch Later", "bookmark", { app.triage(video, .watchLater) },
                               id: "sel:watchLater", detail: detail, keys: "W"),
                PaletteCommand(app.playbackLibrary.isWatched(id) ? "Mark as Unwatched" : "Mark as Watched", "checkmark", { app.triage(video, .watched) },
                               id: "sel:watched", detail: detail, keys: "E"),
                PaletteCommand("Dismiss", "xmark", { app.triage(video, .dismiss) }, id: "sel:dismiss", detail: detail, keys: "X"),
                PaletteCommand("Copy Link", "link", { app.copy(video.url) }, id: "sel:copyLink", detail: detail, keys: "Y"),
            ]
            if let open = app.channelAction(for: video) {
                commands.append(PaletteCommand("Open \(video.channelTitle)", "person.crop.circle", open, id: "sel:channel", detail: detail, keys: "C"))
            }
        }
        let contents = PaletteContents(channels: library.channels, videos: app.loadedVideos, recents: app.playbackLibrary.history.map(\.video),
                                       used: app.paletteRecents, recentSearches: app.suggester.recent, commands: commands)
        return CommandPalette(contents: contents,
                              playVideo: { app.play($0) }, queueVideo: { app.edits.enqueue([$0]) },
                              openInFloatingPlayer: { app.playInFloatingPlayer($0) },
                              toggleWatchLater: { app.toggleWatchLater($0) }, isInWatchLater: { app.library.wantsInWatchLater($0) },
                              isQueued: { app.playbackLibrary.isQueued($0) },
                              copyLink: { app.copy($0) },
                              openChannel: { app.navigator.browseChannel($0) }, openLink: { _ = app.followLink($0) },
                              search: { app.navigator.searchText = $0; app.hidePlayer(); app.suggester.remember($0); library.search(query: $0) },
                              used: { app.paletteRecents = $0 },
                              close: { app.showingPalette = false })
    }
}

/// A two-finger swipe's way back or forward: a chevron sliding in from that edge as the fingers travel, settling and
/// darkening once lifting would move. Its own view, so the swipe's updates redraw nothing else.
private struct SwipeIndicator: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        let progress = app.gestures.progress, amount = min(1, abs(progress)), back = progress > 0, ready = amount >= 1
        ZStack {
            if progress != 0 {
                Image(systemName: back ? "chevron.backward" : "chevron.forward")
                    .font(.system(size: 17, weight: ready ? .bold : .semibold))
                    .frame(width: 40, height: 40)
                    .floatingSurface(in: Circle())
                    .elevation(.float, in: Circle())
                    .scaleEffect(ready ? 1.08 : 0.8 + 0.2 * amount)
                    .opacity(min(1, amount * 1.6))
                    .offset(x: (back ? 1 : -1) * (-44 + 60 * amount))
                    .padding(.horizontal, Space.s8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: back ? .leading : .trailing)
                    .accessibilityHidden(true)
            }
        }
        .animation(Motion.reduced ? nil : Motion.snappy, value: ready)
        .allowsHitTesting(false)
    }
}

/// What a key just did, when the card doesn't show it: a quiet capsule at the foot of the window for a moment, said to VoiceOver too.
private struct ConfirmationNotice: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        ZStack {
            if let confirmation = app.confirmation {
                HStack(spacing: Space.s8) {
                    Image(systemName: "checkmark").font(Icon.small).foregroundStyle(.secondary)
                    Text(confirmation.text).tubeFont(.body).lineLimit(1)
                }
                .padding(.horizontal, Space.s16).frame(height: 32)
                .floatingSurface(in: Capsule())
                .elevation(.float, in: Capsule())
                .padding(.bottom, Space.float)
                .transition(Motion.notice)
                .id(confirmation.id)
                .task {
                    AccessibilityNotification.Announcement(confirmation.text).post()
                    try? await Task.sleep(for: .seconds(1.8))
                    app.clearConfirmation(confirmation.id)
                }
            }
        }
        .animation(Motion.snappy, value: app.confirmation?.id)
        .allowsHitTesting(false)
    }
}

/// Errors are a notice at the top, not a modal that blocks the window. A playback error leaves on its own; the rest wait to be dismissed.
private struct ErrorNotice: View {
    @Environment(AppModel.self) private var app
    @State private var dismissal: Task<Void, Never>?

    private func clear() {
        if let file = app.unsavedNotice { NSWorkspace.shared.activateFileViewerSelecting([file]) } else { app.dismissNotice() }
    }

    var body: some View {
        ZStack {
            if let message = app.notice, !app.showingPalette {
                HStack(alignment: .center, spacing: Space.s8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(Icon.regular).foregroundStyle(TubeStyle.warning)
                    Text(FailureMessage.summary(message)).help(FailureMessage.summary(message)).tubeFont(.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if PremiumSession.unreadable != nil, message == app.session.error { Button("Try Again", action: app.retrySession).pageButtons() }
                    Button(action: clear) { Image(systemName: app.unsavedNotice != nil ? "folder" : "xmark") }
                        .buttonStyle(QuietButtonStyle(font: Icon.small)).help(app.unsavedNotice != nil ? "Show in Finder" : "Dismiss")
                        .accessibilityLabel(app.unsavedNotice != nil ? "Show the file in Finder" : "Dismiss message")
                }
                .padding(.leading, Space.s16).padding(.trailing, Space.s6).padding(.vertical, Space.s4)
                .frame(minHeight: 36)
                .frame(maxWidth: 560)
                .floatingSurface(in: Capsule())
                .elevation(.float, in: Capsule())
                .padding(.top, Space.float)
                .transition(Motion.notice)
            }
        }
        .animation(Motion.snappy, value: app.notice)
        .onChange(of: app.notice, initial: true) { _, message in
            guard let message else { return }
            AccessibilityNotification.Announcement(message).post()
            dismissal?.cancel()
            dismissal = Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                if !Task.isCancelled, app.notice == message, app.playback.error == message { app.playback.error = nil }
            }
        }
    }
}

/// The feed, always mounted, and the watch page over it. The one view here that follows `expandedPlayer` at once.
private struct DetailPages: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.drew("DetailPages")
        #endif
        let expanded = app.expandedPlayer, library = app.library
        ZStack(alignment: .bottom) {
            // The feed stays mounted under the watch page, so Back returns instantly to the same scroll
            // position with its thumbnails still decoded; while watching it's hidden from view, pointer and VoiceOver.
            FeedScreen()
                // The last row can scroll clear of the mini picture.
                .safeAreaPadding(.bottom, app.playback.hasSelection ? MiniPictureMetrics.height(aspect: app.playback.videoAspectRatio) + Space.float : 0)
                .opacity(expanded ? 0 : 1).allowsHitTesting(!expanded).accessibilityHidden(expanded)
                // Out of Tab's reach too: an unseen button pressed with Space could change the account.
                .disabled(expanded)
            WatchPage()
                .background(TubeStyle.canvas)
                .opacity(expanded ? 1 : 0)
                // The hero animates the picture separately. A second fade over Watch
                // can dim a video that is already playing.
                .animation(expanded ? nil : Motion.fade, value: expanded)
                .allowsHitTesting(expanded).accessibilityHidden(!expanded)
                .disabled(!expanded)
            // Mounted for the whole video and faded in and out, so each Back doesn't build it.
            if app.playback.hasSelection {
                MiniPictureLayer()
                    .transition(Motion.reduced ? .opacity : .opacity.combined(with: .scale(scale: Motion.enterScale, anchor: .bottomTrailing)))
            }
        }
        .animation(Motion.fade, value: expanded)
        .animation(Motion.snappy, value: app.playback.hasSelection)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(TubeStyle.canvas)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { app.detailFrame = $0 }
        .task(id: expanded) {
            guard app.chromeExpanded != expanded else { return }
            try? await Task.sleep(for: .milliseconds(Motion.chromeDelay))
            if Task.isCancelled { return }
            app.chromeExpanded = expanded
            // Apart from the toolbar, so the two make two ordinary frames rather than one long one.
            try? await Task.sleep(for: .milliseconds(Motion.sidebarDelay))
            if !Task.isCancelled { app.sidebarSelectionCleared = expanded }
        }
        .background(AccessibleWindowTitle(title: expanded ? app.playback.currentVideo?.title ?? "FeatherTube" : library.selectedChannel?.title ?? library.selectedPlaylist?.title))
    }
}

/// The toolbar and title over the pages. They don't follow `expandedPlayer` directly.
private struct DetailColumn: View {
    @Environment(AppModel.self) private var app
    @FocusState private var searchFocused: Bool

    private var library: Library { app.library }
    private var channel: Channel? { library.selectedChannel }
    /// Channels and playlists title themselves in the page and can be stepped back from.
    private var hasOwnHeading: Bool { channel != nil || library.selectedPlaylist != nil }
    private var searchPrompt: String {
        if app.searchesPage { return library.selection == .channels ? "Search Channels" : "Search History" }
        return channel.map { "Search \($0.title)" } ?? (library.selection == .search() ? library.searchChannel.map { "Search \($0.title)" } : nil) ?? "Search YouTube"
    }
    private var pageTitle: String {
        channel?.title ?? (library.selection == .search() && !library.searchQuery.isEmpty ? library.searchQuery : library.selection.name) ?? (library.selection.channelID != nil ? "Channel" : "Latest")
    }
    private var pageSubtitle: String {
        FeedFreshness.label(updated: library.lastUpdated(for: library.selectedPage), failed: library.pageError != nil, refreshing: library.refreshing) ?? ""
    }

    var body: some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.drew("Toolbar")
        #endif
        @Bindable var app = app
        DetailPages()
        // Watching and channel pages carry their own headings; VoiceOver still gets a window name.
        .navigationTitle(app.chromeExpanded || hasOwnHeading ? "" : pageTitle)
        .navigationSubtitle(app.chromeExpanded || hasOwnHeading ? "" : pageSubtitle)
        .toolbar { toolbar(expanded: app.chromeExpanded) }
        // A channel's banner runs up under the toolbar; while it's there the toolbar draws only its glass.
        .toolbarBackgroundVisibility(app.bannerShown != nil && app.bannerShown == channel?.id && !app.chromeExpanded ? .hidden : .automatic, for: .windowToolbar)
        // The system toolbar search field: native sizing, clear button and glass styling.
        .searchable(text: Bindable(app.navigator).searchText, placement: .toolbar, prompt: searchPrompt)
        .searchSuggestions {
            // Empty: what you searched for before. Typing: YouTube's completions. Choosing one searches for it.
            // None on History or Channels: the page itself is the answer.
            if app.searchesPage {
                EmptyView()
            } else if app.navigator.searchText.isEmpty {
                if !app.suggester.recent.isEmpty {
                    Section("Recent searches") {
                        ForEach(app.suggester.recent.prefix(8), id: \.self) { query in
                            Label { Text(query) } icon: { Image(systemName: "clock.arrow.circlepath").font(Icon.small).foregroundStyle(.secondary) }
                                .searchCompletion(query)
                        }
                    }
                }
            } else {
                // What you typed, then the completion in semibold. Your own past searches that start the same way come first, at
                // once and offline; YouTube's follow a moment later, without the ones already listed.
                let typed = app.navigator.searchText, folded = typed.lowercased()
                let mine = app.suggester.recent.filter { $0.lowercased().hasPrefix(folded) && $0.count > typed.count }.prefix(3)
                ForEach(Array(mine), id: \.self) { query in
                    Label { Text(query) } icon: { Image(systemName: "clock.arrow.circlepath").font(Icon.small).foregroundStyle(.secondary) }
                        .searchCompletion(query)
                }
                ForEach(app.suggester.suggestions.filter { suggestion in !mine.contains { $0.lowercased() == suggestion.lowercased() } }, id: \.self) { suggestion in
                    Label {
                        if suggestion.lowercased().hasPrefix(typed.lowercased()), suggestion.count > typed.count {
                            Text("\(Text(suggestion.prefix(typed.count)))\(Text(suggestion.dropFirst(typed.count)).fontWeight(.semibold))")
                        } else { Text(suggestion) }
                    } icon: { Image(systemName: "magnifyingglass").font(Icon.small).foregroundStyle(.secondary) }
                        .searchCompletion(suggestion)
                }
            }
        }
        .onChange(of: app.navigator.searchText) { _, text in if !app.searchesPage { app.suggester.update(for: text) } }
        .searchFocused($searchFocused)
        // ↓ from the field onto the results, as in Mail and Music: once the search has been made (what's typed is what the page
        // shows), so while you're still typing ↓ stays with the suggestions. History and Channels have none, and are narrowed already.
        .background(SearchDownArrow { window in
            let results = library.selection == .search() && !library.searchQuery.isEmpty && app.navigator.searchText == library.searchQuery
                && !library.searchResults.isEmpty
            guard results || app.searchesPage && app.pageHolds(app.navigator.searchText.trimmingCharacters(in: .whitespaces)), app.pageInView else { return false }
            window.makeFirstResponder(nil)   // the page takes them (`GridKeys`)
            app.gridEntryRequest &+= 1
            return true
        })
        .onChange(of: app.searchFocusRequest) { _, _ in
            searchFocused = true
        }
        .onSubmit(of: .search) { app.submitSearch() }
        .onChange(of: library.selection) { old, _ in
            // History's (or Channels') words narrowed that page; carried to the next page they'd read as its search. Not to a
            // search, whose words Back, Forward or ⌘K have already put there.
            if old == .history || old == .channels, library.selection != .search() { app.navigator.searchText = "" }
            // A new page starts with the pointer in charge: a ring left on (on nothing) would leave every key dead.
            app.keyboardSelection = nil; app.keyboardActive = false; app.ringIndex = nil
            app.hidePlayer()
            library.loadSelectedPageIfNeeded()
        }
    }

    /// The toolbar keeps one shape while videos open and close. AppKit sizes a toolbar item from its SwiftUI content, and that
    /// content's width depends on where the item sits in its glass capsule (alone, first, inner, last). When opening or closing
    /// a video added Back to the sidebar's capsule, AppKit re-laid the toolbar inside its own layout pass: a new position gave
    /// a new width, which gave a new position, and some transitions never settled until AppKit
    /// aborted (`_postWindowNeedsUpdateConstraints`, a few in a hundred open/back cycles). So no item is ever added or removed
    /// (what a page doesn't use is hidden, which keeps its viewer), Back stays beside the sidebar button and is only disabled,
    /// and the items that come and go each have a capsule of their own, so hiding one never moves another within a capsule.
    @ToolbarContentBuilder private func toolbar(expanded: Bool) -> some ToolbarContent {
        // Sidebar and Back share one glass capsule on the left (the system toggle is replaced so they sit together).
        ToolbarItem(placement: .navigation) {
            Button { withAnimation(Motion.snappy) { app.sidebarVisible.toggle() } } label: {
                Label(app.sidebarVisible ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left").fontWeight(.medium)
            }.help(app.sidebarVisible ? "Hide sidebar (⌃⌘S)" : "Show sidebar (⌃⌘S)")
        }
        // One Back: to the page under the video while watching, else back through channel and playlist pages; disabled when
        // there's nowhere to go.
        ToolbarItem(placement: .navigation) {
            let destination = library.selection == .search() ? "Search" : pageTitle
            let label = expanded ? "Back to \(destination)" : "Back"
            Button { if expanded { app.goBack() } else { app.navigator.goBack() } } label: {
                Label(label, systemImage: "chevron.backward").fontWeight(.medium)
            }
            .labelStyle(.iconOnly)
            // As in Safari and Finder: Back is there whenever there's somewhere to go back to, ⌘[ and this alike.
            .disabled(!(expanded || app.navigator.canGoBack))
            .help(expanded ? label : "Back (⌘[)")
            .accessibilityLabel(label)
        }
        ToolbarItem(placement: .primaryAction) {
            Picker("History source", selection: Binding(get: { library.historySource }, set: { library.selectHistorySource($0) })) {
                Text("This Mac").tag(Library.HistorySource.local); Text("YouTube").tag(Library.HistorySource.youtube)
            }.pickerStyle(.segmented).fixedSize().help("Choose which watch history to show")
        }
        .hidden(expanded || library.selection != .history)
        // Feeds refresh on their own (on launch, on return, when stale); ⌘R remains for "check now".
        ownCapsule(hidden: expanded || !library.refreshing)
        ToolbarItem(placement: .primaryAction) {
            Button { library.cancelRefresh() } label: { ProgressView().controlSize(.small) }
                .help((library.progress.isEmpty ? "Refreshing" : library.progress) + " — click to cancel")
                .accessibilityLabel("Cancel refresh")
        }
        .hidden(expanded || !library.refreshing)
        ownCapsule(hidden: false)
        ToolbarItem(placement: .primaryAction) { QueueToolbarButton() }
    }

    /// Ends the glass capsule before the next item, hidden along with it.
    private func ownCapsule(hidden: Bool) -> some ToolbarContent {
        ToolbarSpacer(.fixed, placement: .primaryAction).hidden(hidden)
    }
}

private struct QueueToolbarButton: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        let count = app.playbackLibrary.queue.count
        // The symbol Music and Podcasts use for what plays next. No count over it: nothing here asks to be cleared.
        Button { app.showingQueue.toggle() } label: {
            Label {
                Text("Up Next")
            } icon: {
                Image(systemName: "list.bullet").fontWeight(.medium)
            }
        }
            .help("Up Next (U, ⌘U)")
            .accessibilityLabel("Up Next").accessibilityValue(count == 0 ? "Empty" : count == 1 ? "1 video" : "\(count) videos")
            // A video dropped on the button joins the end of the queue; the open popover takes drops too.
            .videoDropTarget { app.queueDropped($0) }
            .popover(isPresented: $app.showingQueue, arrowEdge: .bottom) {
                QueuePanel(library: app.playbackLibrary, playback: app.playback, resolve: app.linkedVideo(id:),
                           play: { video in app.showingQueue = false; app.play(video) }, clear: app.edits.clearQueue, arrange: app.edits.arrangeQueue,
                           remove: app.edits.removeFromQueue, move: app.edits.moveInQueue, enqueue: { app.edits.enqueue($0) })
                    .frame(width: 360, height: 480)
            }
    }
}

/// In a sheet: Quit works while it's up. By default a sheet refuses it, from the menu, the Dock and logging out alike.
struct LetsAppQuit: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Marker() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Marker: NSView {
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); window?.preventsApplicationTerminationWhenModal = false }
    }
}

/// Names the window for VoiceOver while the toolbar shows no title (setting the window's own
/// title would draw it there, and hiding title display moves the toolbar items).
private struct AccessibleWindowTitle: NSViewRepresentable {
    let title: String?
    func makeNSView(context: Context) -> TitleView { TitleView() }
    func updateNSView(_ view: TitleView, context: Context) { view.title = title }

    final class TitleView: NSView {
        var title: String? { didSet { if title != oldValue { apply() } } }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }
        // nil restores the window's default, its visible title.
        private func apply() { window?.setAccessibilityTitle(title) }
    }
}


/// Restores the sidebar's width: the split view opens at its minimum and doesn't reopen where you left it.
private struct SidebarWidthKeeper: NSViewRepresentable {
    func makeNSView(context: Context) -> KeeperView { KeeperView() }
    func updateNSView(_ view: KeeperView, context: Context) {}

    final class KeeperView: NSView {
        private static let key = "sidebarWidth"
        private var observer: NSObjectProtocol?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard observer == nil, window != nil else { return }
            // After this layout pass: the split view is still settling its first size.
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }
        private func attach() {
            var ancestor = superview
            while let view = ancestor, !(view is NSSplitView) { ancestor = view.superview }
            guard let split = ancestor as? NSSplitView, observer == nil else { return }
            let saved = UserDefaults.standard.double(forKey: Self.key)
            split.setPosition(saved >= 190 && saved <= 300 ? saved : 220, ofDividerAt: 0)
            observer = NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: .main) { [weak split] _ in
                MainActor.assumeIsolated {
                    // Only a width you're dragging it to: hiding and showing pass through every width on their way.
                    guard NSEvent.pressedMouseButtons & 1 == 1, let width = split?.arrangedSubviews.first?.frame.width, width >= 190 else { return }
                    UserDefaults.standard.set(width, forKey: Self.key)
                }
            }
        }
        isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

/// ↓ pressed in the main window's toolbar search field. A field SwiftUI makes for `searchable` takes no key handlers of its
/// own, so this watches the window's keys while it's up and hands ↓ over when `enter` takes it.
private struct SearchDownArrow: NSViewRepresentable {
    let enter: (NSWindow) -> Bool
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.enter = enter }
    static func dismantleNSView(_ view: Watcher, coordinator: ()) { view.stop() }

    final class Watcher: NSView {
        var enter: ((NSWindow) -> Bool)?
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, event.keyCode == 125,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, editor.delegate is NSSearchField,
                      self.enter?(window) == true else { return event }
                return nil
            }
        }
        func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
