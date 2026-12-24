import SwiftUI
import TubeCore

/// Every command that isn't about one card, once: its words, its symbol, its key, when it would do something and what it does. The
/// menu bar and ⌘K both draw from here, and a test holds the `?` sheet (`ShortcutCatalog`) to it, so none can say something else.
/// In the order ⌘K lists them. The names are what "recently used" is saved under, so they stay as they are.
enum AppCommand: String, CaseIterable {
    case refresh = "Refresh", back = "Back", shortcuts, sidebar, upNext, dismissed, forward = "Forward", selectVideos = "Select Videos"
    case clearQueue, shuffleQueue, subscriptions
    case playPause, showPlayer = "Show Player", floatingPlayer = "Floating Player", captions = "Captions", closeVideo = "Close Video"
    case audioOnly, stopAfter, mute, copyFrame, saveFrame, linkAtTime, nextInQueue = "Next in Queue"
    case fullScreen, back10, forward10, rewindWithCaptions, highlight, previousChapter, nextChapter, loop
    case search, openLink, largerCards, smallerCards, standardCards, palette

    // MARK: What it's called

    /// In the menu bar, where a command that's on or off keeps one name and has a checkmark.
    var name: String {
        switch self {
        case .refresh: "Refresh Feed"
        case .back: "Back"
        case .forward: "Forward"
        case .shortcuts: "Keyboard Shortcuts"
        case .sidebar: "Show Sidebar"
        case .upNext: "Up Next"
        case .dismissed: "Show Dismissed Videos"
        case .selectVideos: "Select Videos"
        case .clearQueue: "Clear Up Next"
        case .shuffleQueue: "Shuffle Up Next"
        case .subscriptions: "Manage Subscriptions…"
        case .playPause: "Play / Pause"
        case .showPlayer: "Show Player"
        case .floatingPlayer: "Floating Player"
        case .captions: "Captions"
        case .closeVideo: "Close Video"
        case .audioOnly: "Audio Only"
        case .stopAfter: "Stop After This Video"
        case .mute: "Mute"
        case .copyFrame: "Copy Frame"
        case .saveFrame: "Save Frame to Downloads"
        case .linkAtTime: "Copy Link at Current Time"
        case .nextInQueue: "Next Video"
        case .fullScreen: "Full Screen Video"
        case .back10: "Back 10 Seconds"
        case .forward10: "Forward 10 Seconds"
        case .rewindWithCaptions: "Rewind with Captions"
        case .highlight: "Jump to Highlight"
        case .previousChapter: "Previous Chapter"
        case .nextChapter: "Next Chapter"
        case .loop: "Loop from Here"
        case .search: "Search YouTube"
        case .openLink: "Open Video Link…"
        case .largerCards: "Larger Cards"
        case .smallerCards: "Smaller Cards"
        case .standardCards: "Default Card Size"
        case .palette: "Go To…"
        }
    }

    /// As it stands now: what pressing it would do. ⌘K's name for it.
    @MainActor func title(_ app: AppModel) -> String {
        let playback = app.playback
        return switch self {
        case .refresh: "Refresh"
        case .subscriptions: "Manage Subscriptions"
        case .openLink: "Open Video Link"
        case .sidebar: app.sidebarVisible ? "Hide Sidebar" : name
        case .dismissed: app.showDismissed ? "Hide Dismissed Videos" : name
        case .playPause: playback.isPlaying ? "Pause" : "Play"
        case .audioOnly: playback.audioOnly ? "Video, Not Audio Only" : name
        case .stopAfter: playback.stopsAfterThisVideo ? "Don’t Stop After This Video" : name
        case .mute: playback.muted ? "Unmute" : name
        case .captions: playback.captions.selected != nil ? "Turn Captions Off" : name
        case .fullScreen: playback.fullScreenMode ? "Exit Full Screen Video" : name
        case .loop: playback.loop.isOff ? name : playback.loop.range == nil ? "End Loop Here" : "Stop Looping"
        default: name
        }
    }

    @MainActor func symbol(_ app: AppModel) -> String {
        switch self {
        case .refresh: "arrow.clockwise"
        case .back: "chevron.backward"
        case .forward: "chevron.forward"
        case .shortcuts: "keyboard"
        case .sidebar: "sidebar.left"
        case .upNext: "list.bullet"
        case .dismissed: "eye.slash"
        case .selectVideos: "checkmark.circle"
        case .clearQueue: "xmark.circle"
        case .shuffleQueue: "shuffle"
        case .subscriptions: "person.2"
        case .playPause: app.playback.isPlaying ? "pause.fill" : "play.fill"
        case .showPlayer: "play.rectangle"
        case .floatingPlayer: "macwindow"
        case .captions: "captions.bubble"
        case .closeVideo: "xmark"
        case .audioOnly: "waveform"
        case .stopAfter: "stop.circle"
        case .mute: app.playback.muted ? "speaker.wave.2" : "speaker.slash"
        case .copyFrame: "camera"
        case .saveFrame: "square.and.arrow.down"
        case .linkAtTime, .openLink: "link"
        case .nextInQueue: "forward.end.fill"
        case .fullScreen: "arrow.up.left.and.arrow.down.right"
        case .back10: "gobackward.10"
        case .forward10: "goforward.10"
        case .rewindWithCaptions: "captions.bubble"
        case .highlight: "star"
        case .previousChapter: "backward.end"
        case .nextChapter: "forward.end"
        case .loop: "repeat"
        case .search, .palette: "magnifyingglass"
        case .largerCards: "plus.magnifyingglass"
        case .smallerCards: "minus.magnifyingglass"
        case .standardCards: "1.magnifyingglass"
        }
    }

    // MARK: Its keys

    struct Shortcut {
        let key: Character, modifiers: EventModifiers
        init(_ key: Character, _ modifiers: EventModifiers = .command) { self.key = key; self.modifiers = modifiers }
        /// In the order menus draw them.
        var caps: String {
            let held: [(EventModifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            return held.filter { modifiers.contains($0.0) }.map(\.1).joined() + (key == "-" ? "−" : key.uppercased())
        }
    }

    /// The menu item's key equivalent, which works wherever the keys are.
    var shortcut: Shortcut? {
        switch self {
        case .refresh: Shortcut("r")
        case .back: Shortcut("[")
        case .forward: Shortcut("]")
        case .shortcuts: Shortcut("/")
        case .upNext: Shortcut("u")
        case .subscriptions: Shortcut("m", [.command, .shift])
        case .playPause: Shortcut("p")
        case .floatingPlayer: Shortcut("f", [.command, .option])
        case .closeVideo: Shortcut(".")
        case .copyFrame: Shortcut("c", [.command, .shift])
        case .saveFrame: Shortcut("s", [.command, .shift])
        case .nextInQueue: Shortcut("n", [.command, .shift])
        case .search: Shortcut("f")
        case .openLink: Shortcut("l")
        case .largerCards: Shortcut("+")
        case .smallerCards: Shortcut("-")
        case .standardCards: Shortcut("0")
        case .palette: Shortcut("k")
        default: nil
        }
    }

    /// A key of the grid's or the video's own. No menu equivalent: that would take the letter (and ⌥← a word's jump) from every
    /// text field. The system's own Show Sidebar has the sidebar's.
    var surfaceKey: String? {
        switch self {
        case .sidebar: "⌃⌘S"
        case .shortcuts: "?"
        case .upNext: "U"
        case .captions: "C"
        case .audioOnly: "A"
        case .mute: "M"
        case .fullScreen: "F"
        case .back10: "J"
        case .forward10: "L"
        case .rewindWithCaptions: "⇧J"
        case .highlight: "H"
        case .previousChapter: "⌥←"
        case .nextChapter: "⌥→"
        case .loop: "R"
        default: nil
        }
    }

    /// What ⌘K draws at the row's end.
    var keys: String? { shortcut?.caps ?? surfaceKey }

    // MARK: When, and what

    /// Whether it would do anything now. ⌘K leaves out one that wouldn't, and its menu item is grey.
    @MainActor func applies(_ app: AppModel) -> Bool {
        // Until someone has signed in there's only that to do, and the Help menu.
        guard !app.library.signedOut else { return self == .shortcuts }
        let playback = app.playback, selected = playback.hasSelection
        return switch self {
        case .refresh: !app.library.refreshing && app.library.canRefreshSelection
        // Back leaves the video (or full screen) first; with neither, it needs somewhere to go back to.
        case .back: app.expandedPlayer || playback.fullScreenMode || app.navigator.canGoBack
        case .forward: app.navigator.canGoForward && !app.expandedPlayer && !playback.fullScreenMode
        // Full screen covers the window they open in.
        case .shortcuts, .palette, .upNext: !playback.fullScreenMode
        case .selectVideos: app.library.selection == .latest && !app.expandedPlayer
        case .clearQueue, .shuffleQueue: !app.playbackLibrary.queue.isEmpty
        case .playPause, .showPlayer, .closeVideo, .audioOnly, .stopAfter, .mute, .back10, .forward10, .rewindWithCaptions, .loop: selected
        case .floatingPlayer, .copyFrame, .saveFrame, .fullScreen: selected && !playback.audioOnlyInstalled
        case .captions: selected && !playback.captions.tracks.isEmpty
        case .linkAtTime: selected && playback.currentVideo != nil
        case .highlight: playback.communityMarks.highlight != nil
        case .previousChapter, .nextChapter: selected && !playback.chapters.isEmpty
        case .nextInQueue: app.playbackLibrary.nextVideo != nil
        case .largerCards: CardSize.current < CardSize.steps.last!
        case .smallerCards: CardSize.current > CardSize.steps.first!
        case .standardCards: CardSize.current != CardSize.standard
        case .sidebar, .dismissed, .search, .openLink, .subscriptions: true
        }
    }

    /// Something else has its key just now: ⌘. is Cancel in ⌘K, the shortcuts and a sheet, and ⌘P isn't the video's under one.
    @MainActor func yieldsItsKey(_ app: AppModel) -> Bool {
        switch self {
        case .playPause: app.managingSubscriptions
        case .closeVideo: app.managingSubscriptions || app.showingPalette || app.showingShortcuts || app.session.signIn.step != .idle
        default: false
        }
    }

    /// On or off, for a checkmark; nil for a command that's neither.
    @MainActor func isOn(_ app: AppModel) -> Bool? {
        switch self {
        case .captions: app.playback.captions.selected != nil
        case .stopAfter: app.playback.stopsAfterThisVideo
        case .mute: app.playback.muted
        case .audioOnly: app.playback.audioOnly
        default: nil
        }
    }

    @MainActor func perform(_ app: AppModel) {
        let playback = app.playback, controls = PlayerControls(model: playback)
        switch self {
        case .refresh: app.library.refreshCurrent()
        case .back: app.goBack()
        case .forward: app.goForward()
        case .shortcuts: MainWindow.front { app.showingShortcuts.toggle() }
        case .palette: MainWindow.front { app.showingPalette.toggle() }
        case .sidebar: withAnimation(Motion.snappy) { app.sidebarVisible.toggle() }
        case .upNext: MainWindow.front { app.showingQueue.toggle() }
        case .dismissed: app.showDismissed.toggle()
        case .selectVideos: app.selectVideosRequest &+= 1
        case .clearQueue: app.edits.clearQueue()
        case .shuffleQueue: app.edits.arrangeQueue(app.playbackLibrary.queue.shuffled(), name: "Shuffle Up Next")
        case .subscriptions: MainWindow.front { app.managingSubscriptions = true }
        // Links play from the search field, as in a browser's.
        case .search, .openLink: MainWindow.front(app.focusSearch)
        case .playPause: controls.perform(.playPause)
        case .showPlayer: MainWindow.front(app.showPlayer)
        case .floatingPlayer: controls.perform(.floatingPlayer)
        case .captions: controls.perform(.captions)
        case .closeVideo: controls.perform(.close)
        case .audioOnly: playback.setAudioOnly(!playback.audioOnly)
        case .stopAfter: playback.stopsAfterThisVideo.toggle()
        case .mute: controls.perform(.mute)
        case .copyFrame: playback.copyFrame()
        case .saveFrame: playback.saveFrame()
        case .linkAtTime: if let video = playback.currentVideo { app.copy(app.linkAtCurrentTime(video)) }
        case .nextInQueue: controls.perform(.next)
        case .fullScreen: controls.perform(.fullScreen)
        case .back10: controls.perform(.back10)
        case .forward10: controls.perform(.forward10)
        case .rewindWithCaptions: playback.rewindWithCaptions()
        case .highlight: playback.jumpToHighlight()
        case .previousChapter: _ = playback.jumpChapter(forward: false)
        case .nextChapter: _ = playback.jumpChapter(forward: true)
        case .loop: playback.markLoop()
        case .largerCards: CardSize.current = CardSize.step(CardSize.current, by: 1)
        case .smallerCards: CardSize.current = CardSize.step(CardSize.current, by: -1)
        case .standardCards: CardSize.current = CardSize.standard
        }
    }
}

/// A command in the menu bar. A view each, so one that enables or changes its name redraws alone.
struct CommandItem: View {
    let command: AppCommand
    let app: AppModel
    init(_ command: AppCommand, _ app: AppModel) { self.command = command; self.app = app }
    /// Read for the card sizes' items, which grey out at either end.
    @AppStorage(PreferenceKey.cardWidth) private var cardWidth = CardSize.standard

    var body: some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.drew("CommandItem")
        #endif
        let _ = cardWidth
        item.keyboardShortcut(command.shortcut.map { KeyboardShortcut(KeyEquivalent($0.key), modifiers: $0.modifiers) })
            .disabled(!command.applies(app) || command.yieldsItsKey(app))
    }

    @ViewBuilder private var item: some View {
        if let on = command.isOn(app) {
            Toggle(command.name, isOn: Binding(get: { on }, set: { _ in command.perform(app) }))
        } else {
            Button(title) { command.perform(app) }
        }
    }

    private var title: String {
        switch command {
        case .fullScreen, .loop: command.title(app)
        // Named with their keys, which can't be menu equivalents (`surfaceKey`).
        case .previousChapter, .nextChapter: "\(command.name)  \(command.surfaceKey ?? "")"
        default: command.name
        }
    }
}

extension CardSize {
    static var current: Double {
        get { (UserDefaults.standard.object(forKey: PreferenceKey.cardWidth) as? NSNumber)?.doubleValue ?? Double(standard) }
        set { UserDefaults.standard.set(newValue, forKey: PreferenceKey.cardWidth) }
    }
}
