import AppKit
import SwiftUI
import TubeCore
@testable import FeatherTube

/// The app's whole window, never shown: from a key or a click to the rows it changes, as `RootView` draws them. What the window server
/// then does with it only shows on screen.
/// Nobody is asked for anything: every page is in its cache, and the pictures' addresses are ones the app doesn't load.
@MainActor final class PageBench {
    private struct Someone: LibraryAccount {
        var signedIn: Bool? { true }
        var key: String? { "bench" }
        var fingerprint: String? { "bench" }
        let announcements = NotificationCenter()
        func setWatchLater(videoID: String, saved: Bool) async throws { throw CancellationError() }
        func changeSubscription(channelID: String, subscribe: Bool) async throws { throw CancellationError() }
    }
    private final class NoAnswer: FeedResolving {
        func cancel() {}
        func channelFeed(for channel: Channel) async throws -> ChannelFeed { throw CancellationError() }
        func subscriptionVideos() async throws -> [FeedVideo] { throw CancellationError() }
        func accountHistory() async throws -> FeedPage { throw CancellationError() }
        func watchLaterPage() async throws -> FeedPage { throw CancellationError() }
        func channelSearchPage(channel: Channel, query: String) async throws -> FeedPage { throw CancellationError() }
        func accountSubscriptions() async throws -> [Channel] { throw CancellationError() }
        func playlistPage(id: String) async throws -> FeedPage { throw CancellationError() }
        func homePage(progress: @escaping @MainActor ([FeedVideo]) -> Void) async throws -> FeedPage { throw CancellationError() }
        func searchPage(query: String, filter: SearchFilter, progress: @escaping @MainActor ([FeedVideo]) -> Void) async throws -> FeedPage { throw CancellationError() }
    }

    let app: AppModel
    private let window: NSWindow, host: NSHostingView<AnyView>

    /// `videos`: Latest's. Watch Later holds the last hundred of them, and History all, newest watch first.
    init(_ videos: [FeedVideo], in folder: URL, stream: (@MainActor (URL) async throws -> FeatherTube.Stream)? = nil) {
        require(AppFolders.usesDevelopmentHome, "Run it through scripts/yt bench: a folder of its own, and no account")
        _ = NSApplication.shared
        let feeds = folder.appending(path: "feeds.sqlite"), history = HistoryStore(folder: folder)
        var contents = FeedCache.Contents()
        contents.channels = (0..<40).map { Channel(id: "UC" + String(format: "%022d", $0), title: "Channel \($0)") }
        contents.pages["latest"] = .init(videos: videos, read: Date())
        contents.pages["watchLater"] = .init(videos: videos.suffix(100).reversed(), read: Date())
        do { let cache = FeedCache(url: feeds); cache.save(contents); cache.flush() }
        let playback = PlayerModel(details: WatchDetails(.init(related: { _ in [] }, marks: { _ in nil }, knownMarks: { _ in nil }, storyboard: { _ in nil })),
                                   streamLoader: stream ?? { _ in throw CancellationError() }, sessions: NotificationCenter(), takesMediaKeys: false)
        playback.muted = true; playback.sponsorBlockEnabled = false
        let store = PlaybackLibrary(store: history)
        store.adopt(PlaybackState(history: videos.enumerated().map { WatchRecord(video: $1, seconds: 60, completed: false, updatedAt: Date(timeIntervalSinceNow: -Double($0) * 3000)) }))
        app = AppModel(library: Library(cacheURL: feeds, account: Someone(), makeResolver: { NoAnswer() }), playback: playback, session: PremiumSession(),
                       playbackLibrary: store, personal: PersonalLibrary(store: history))
        app.library.buildFresh = nil; app.library.searching.fetchExtras = nil
        let size = CGSize(width: 1440, height: 900)
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: AnyView(RootView().environment(app)))
        window.contentView = host
        window.setContentSize(size)
    }

    /// Lets the app do what it has to, and what that leaves to be laid out and drawn.
    func turn(waiting milliseconds: Int = 2) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
        host.layoutSubtreeIfNeeded()
        CATransaction.flush()
    }
    /// Until `condition`, which has to come: a page that never appears is no result.
    func until(_ what: String, within seconds: Double = 10, _ condition: () -> Bool) async {
        let limit = Date(timeIntervalSinceNow: seconds)
        host.layoutSubtreeIfNeeded()
        while !condition() { require(Date() < limit, "it never came: \(what). The page has \(app.library.videos.count) videos, its grids \(views(GridView.self, in: host).map { "\($0.videos.count) videos, \($0.cells.count) cells, \($0.cells.values.count { $0.drawn != nil }) drawn, \($0.visibleRect)" })"); await turn() }
    }
    /// Nothing left over from one measurement is counted in the next.
    func rest(_ seconds: Double = 0.4) async { let end = Date(timeIntervalSinceNow: seconds); while Date() < end { await turn(waiting: 20) } }

    private func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] { ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) } }
    /// The page begins with these, with a screen of their cards drawn. `whole`: and has them all, as every page but Latest does,
    /// where a channel's videos are stacked.
    func shows(_ videos: [FeedVideo], whole: Bool = true) -> Bool {
        views(GridView.self, in: host).contains { grid in
            (whole ? grid.videos.count == videos.count : grid.videos.count >= 8) && grid.videos.first?.id == videos.first?.id && grid.cells.count >= min(videos.count, 8) && grid.cells.values.allSatisfy { $0.drawn != nil }
        }
    }
    var field: NSTextField? { views(NSTextField.self, in: host).first { $0.isEditable && !($0 is NSSearchField) } }
    /// The height of ⌘K's list: each row is 32 points.
    var listed: CGFloat { field == nil ? 0 : views(NSScrollView.self, in: host).filter { $0.frame.width < 600 && $0.frame.width > 400 }.compactMap { $0.documentView?.frame.height }.max() ?? 0 }

    func type(_ text: String) {
        guard let field else { fatalError("⌘K has no field") }
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        guard let editor = field.currentEditor() as? NSTextView else { fatalError("the field can't be typed in") }
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    }

    /// Milliseconds from the input to what it changes, medians.
    func measureAll(_ videos: [FeedVideo]) async -> [String: Double] {
        let saved = Array(videos.suffix(100).reversed()), named = videos.filter { $0.title.contains("number 1") }
        var reached: [String: Double] = [:]
        reached["page_change_ms"] = await feel { odd in
            self.app.navigator.selectPage(odd ? .watchLater : .latest)
            await self.until("the other page") { self.shows(odd ? saved : videos, whole: odd) }
        }
        app.navigator.selectPage(.history)
        await until("History") { shows(videos) }
        reached["search_letter_ms"] = await feel { odd in
            self.app.navigator.searchText = odd ? "number 1" : ""
            await self.until("what matches") { self.shows(odd ? named : videos) }
        }
        reached["palette_open_ms"] = await feel { odd in
            self.app.showingPalette = odd
            await self.until(odd ? "⌘K" : "the page without ⌘K") { odd == (self.field != nil) }
        }
        app.showingPalette = true
        await until("⌘K") { field != nil }
        reached["palette_letter_ms"] = await feel { odd in
            let before = self.listed
            self.type(odd ? "number 29" : "zzqx")
            await self.until("⌘K's results") { self.listed != before }
        }
        app.showingPalette = false
        app.navigator.selectPage(.latest)
        await until("Latest") { shows(videos, whole: false) }
        return reached
    }

    /// `body` goes there and back in turn; only the ways there count.
    private func feel(runs: Int = 20, _ body: (_ odd: Bool) async -> Void) async -> Double {
        var times: [Double] = []
        for run in 1...2 * runs + 2 {
            await rest(0.2)
            let there = !run.isMultiple(of: 2), began = ProcessInfo.processInfo.systemUptime
            await body(there)
            if run > 2, there { times.append((ProcessInfo.processInfo.systemUptime - began) * 1000) }
            if CommandLine.arguments.contains("--every") { print(there ? "there" : "back", Int((ProcessInfo.processInfo.systemUptime - began) * 1000)) }
        }
        return times.sorted()[runs / 2]
    }
}
