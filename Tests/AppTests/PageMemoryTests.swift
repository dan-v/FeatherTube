import AppKit
import SwiftUI
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// A whole page in a window that is never shown, with its keys. Its pictures are asked of nobody.
@MainActor final class PageStage {
    let app: AppModel, window: NSWindow

    init(_ app: AppModel, size: CGSize = CGSize(width: 1040, height: 800)) {
        self.app = app
        app.library.buildFresh = nil; app.library.searching.fetchExtras = nil
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let nobody = GridPictures(cached: { _, _ in nil }, load: { _, _, _ in nil }, prefetch: { _, _ in })
        window.contentView = NSHostingView(rootView: FeedScreen().environment(app).environment(\.gridPictures, nobody))
        layOut()
    }
    func layOut() { window.contentView?.layoutSubtreeIfNeeded() }
    /// The page has its cards, and is where it was left or at its top.
    func settled(sourceLocation: SourceLocation = #_sourceLocation) async {
        await until({ layOut(); return grid?.onScroll != nil }, "no cards", sourceLocation: sourceLocation)
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? { view as? T ?? view?.subviews.lazy.compactMap { self.find(type, in: $0) }.first }
    var grid: GridView? { find(GridView.self, in: window.contentView) }
    var scroll: NSScrollView? { find(NSScrollView.self, in: window.contentView) }
    var offset: CGFloat { scroll?.pageOffset ?? -1 }
    /// The card with the ring, by its place in the list.
    var ringed: Int? { app.ringed.flatMap { grid?.index(of: $0) } }

    func press(_ code: UInt16, _ characters: String = "", held: Bool = false) {
        layOut()
        find(GridKeys.KeyView.self, in: window.contentView)?.keyDown(with: PageKeysTests.press(code, characters, held: held))
    }
    /// Pressed, and held for five more.
    func hold(_ code: UInt16, _ characters: String = "") {
        press(code, characters)
        for _ in 0..<5 { press(code, characters, held: true) }
    }
}

/// What a page is like when you come back to it, or go from one of its lists to another.
@MainActor @Suite struct PageMemoryTests {
    let feeds = FakeFeeds()

    /// Latest with 300 videos, each from a channel of its own, or with those given.
    func latest(_ videos: [FeedVideo]? = nil) async -> PageStage {
        let app = AppModel.quiet(feeds: feeds), videos = videos ?? (0..<300).map { FeedVideo.sample($0, channel: .sample($0)) }
        app.library.refreshCurrent()
        await until({ feeds.latest.isWaiting })
        feeds.latest.give(videos)
        await until({ app.library.videos.count == videos.count })
        let stage = PageStage(app)
        await stage.settled()
        return stage
    }

    @Test func anArrowAfterScrollingLeavesThePageWhereItIs() async throws {
        let stage = await latest()
        stage.press(125)
        #expect(stage.ringed == 0 && stage.offset == 0)
        stage.scroll?.scrollPage(to: 5_000)
        stage.press(125)
        let first = try #require(stage.ringed)
        #expect(stage.offset == 5_000 && first > 0 && stage.grid?.layoutMap.start(at: stage.grid?.visible.minY ?? 0) == first)
    }

    @Test func backFromAChannelTheArrowsGoOnFromTheCardTheyWereOn() async throws {
        let stage = await latest()
        stage.scroll?.scrollPage(to: 5_000)
        for _ in 0..<4 { stage.press(125) }
        let card = try #require(stage.ringed), place = stage.offset
        stage.press(8, "c")
        #expect(stage.app.library.selection == .channel(Channel.sample(card).id))
        stage.layOut()
        #expect(stage.app.ringed == nil && stage.grid?.videos.count == 1)
        stage.app.goBack()
        await stage.settled()
        #expect(stage.app.ringed == nil, "the pointer starts in charge")
        stage.press(124)
        #expect(stage.ringed == card + 1 && stage.offset == place)
    }

    /// A burst of seven from one channel leads the day, among others.
    @Test func aStackOpenedStaysOpenAndKeepsYourPlace() async throws {
        let burst = (0..<7).map { FeedVideo.sample($0, channel: .sample(500)) }, others = (7..<300).map { FeedVideo.sample($0, channel: .sample($0)) }
        let stage = await latest(burst + others)
        #expect(stage.grid?.videos.count == 294)
        stage.press(125); stage.press(49, " ")
        await until({ stage.layOut(); return stage.grid?.videos.count == 300 })
        // The second row is all of it.
        stage.scroll?.scrollPage(to: 330)
        let place = try #require(stage.grid?.place)
        #expect(burst.dropFirst().contains { $0.id == place.video })
        stage.app.navigator.browseChannel(.sample(20))
        stage.layOut()
        stage.app.goBack()
        await stage.settled()
        #expect(stage.grid?.videos.count == 300 && stage.grid?.place == place)
        // Dismissing the card it was opened from doesn't fold the others behind the next.
        stage.app.edits.dismiss([burst[0]])
        await until({ stage.layOut(); return stage.grid?.videos.count == 299 })
    }

    /// Two searches are one page to the library.
    @Test func anotherListStartsAfresh() async throws {
        let app = AppModel.quiet(feeds: feeds), stage = PageStage(app)
        func search(_ words: String, from first: Int) async {
            app.library.search(query: words)
            await until({ feeds.search.isWaiting })
            feeds.search.give((first..<first + 100).map { FeedVideo.sample($0) })
            await until({ stage.layOut(); return stage.grid?.videos.first?.id == FeedVideo.sample(first).id })
            await stage.settled()
        }
        await search("lathes", from: 0)
        stage.scroll?.scrollPage(to: 3_000)
        stage.press(125)
        let ringed = try #require(app.ringed)
        await search("looms", from: 50)   // half of them in both
        #expect(app.ringed == nil && stage.offset == 0)
        stage.press(125)
        #expect(stage.ringed == 0 && stage.offset == 0)
        app.navigator.goBack()
        await stage.settled()
        #expect(stage.offset == 3_000 && app.ringed == nil)
        stage.press(123); stage.press(124)
        #expect(app.ringed == ringed)
    }

    /// This Mac's and YouTube's. What the library knows of the page's place is that of the one on show.
    @Test func eachOfHistorysTwoListsHasItsOwnPlace() async throws {
        let app = AppModel.quiet(feeds: feeds), page = app.library.page("history")
        for n in 0..<90 { app.playbackLibrary.recordWatch(.sample(n), seconds: 60) }
        app.navigator.selectPage(.history)
        let stage = PageStage(app)
        await stage.settled()
        stage.scroll?.scrollPage(to: 2_000)
        #expect(page.defersUpdates)
        app.library.selectHistorySource(.youtube)
        await until({ feeds.history.isWaiting })
        feeds.history.give((0..<90).map { FeedVideo.sample($0) })
        func show(_ source: Library.HistorySource) async {
            let last = stage.grid
            app.library.selectHistorySource(source)
            await until({ stage.layOut(); return stage.grid !== last && stage.grid?.onScroll != nil })
        }
        await until({ stage.layOut(); return stage.grid?.videos.first?.id == FeedVideo.sample(0).id && stage.grid?.onScroll != nil })
        #expect(stage.offset == 0 && !page.defersUpdates, "the other's place isn't this one's")
        stage.scroll?.scrollPage(to: 700)
        await show(.local)
        #expect(stage.offset == 2_000 && page.defersUpdates)
        await show(.youtube)
        #expect(stage.offset == 700)
    }

    @Test func eachOfAChannelsOrdersHasItsOwnPlace() async {
        let app = AppModel.quiet(feeds: feeds), id = Channel.sample(3).id, page = app.library.page(id)
        func videos(_ numbers: Range<Int>) -> [FeedVideo] { numbers.map { .sample($0, channel: .sample(3)) } }
        app.library.channelPages.fetchSortedUploads = { _, _ in FeedPage(videos: videos(200..<300), more: nil) }
        app.navigator.open(.channel(id))
        await until({ feeds.channel.isWaiting })
        feeds.channel.give(ChannelFeed(channel: .sample(3), videos: videos(0..<100)))
        let stage = PageStage(app)
        await stage.settled()
        func show(_ sort: ChannelSort) async {
            let last = stage.grid
            app.navigator.channelTabRequest = .init(channel: id, tab: .videos, sort: sort)
            await until({ stage.layOut(); return stage.grid !== last && stage.grid?.onScroll != nil })
        }
        stage.scroll?.scrollPage(to: 900)
        await show(.popular)
        #expect(stage.grid?.videos.first == videos(200..<201).first && stage.offset == 0 && !page.defersUpdates)
        stage.scroll?.scrollPage(to: 600); stage.scroll?.scrollPage(to: 0)
        await show(.latest)
        #expect(stage.offset == 900 && page.defersUpdates)
        stage.scroll?.scrollPage(to: 0)
        #expect(!page.defersUpdates, "nor is where the other was last seen")
    }

    // MARK: Pages that aren't cards

    /// SwiftUI can have laid out all of a page by the time it puts it in the window, at its top.
    @Test func aListGoesBackOnceItIsInTheWindow() {
        let page = PageMemory(), list = GridStage.Page(frame: CGRect(x: 0, y: 0, width: 400, height: 2_000)), keeper = ListPlace.Keeper(page: page)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        page.offset = 500
        keeper.frame = list.bounds; list.addSubview(keeper)
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        scroll.documentView = list
        scroll.layoutSubtreeIfNeeded()
        #expect(scroll.pageOffset == 0 && page.offset == 500)
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
        #expect(scroll.pageOffset == 500)
    }

    /// Channels, following 300, four to a row of 56 pt.
    func channels() async -> PageStage {
        let app = AppModel.quiet(feeds: feeds)
        app.library.syncSubscriptions()
        await until({ feeds.subscriptions.isWaiting })
        feeds.subscriptions.give((100..<400).map { Channel.sample($0) })
        await until({ app.library.channels.count == 300 })
        app.navigator.selectPage(.channels)
        let stage = PageStage(app)
        await until({ stage.layOut(); return stage.scroll?.lastOffset ?? 0 > 3_000 }, "no channels")
        return stage
    }

    /// The sidebar's list runs under the whole window, so it's the taller of the two.
    @Test func whatTurnsAPageTurnsChannelsAndNotTheSidebar() async throws {
        let stage = await channels(), list = try #require(stage.scroll), window = try #require(stage.window.contentView)
        let sidebar = NSScrollView(frame: window.bounds)
        sidebar.documentView = GridStage.Page(frame: CGRect(x: 0, y: 0, width: 200, height: 2_000))
        window.addSubview(sidebar)
        #expect(sidebar.frame.height > list.frame.height)
        stage.press(49, " ")
        #expect(list.pageOffset > 400 && sidebar.pageOffset == 0)
        stage.press(115)
        #expect(list.pageOffset == 0)
    }

    @Test func channelsComesBackAsItWasLeft() async throws {
        let stage = await channels(), app = stage.app
        func ringed() -> Int? { app.library.channels.firstIndex { $0.id == app.ringed } }
        stage.scroll?.scrollPage(to: 2_000)
        stage.press(125)
        #expect(ringed() == 36 * 4 && stage.offset == 2_000, "the first whole row in view")
        for _ in 0..<20 { stage.press(125) }
        let place = stage.offset
        #expect(ringed() == 56 * 4 && place > 2_000)
        stage.press(36)
        #expect(app.library.selectedChannel == app.library.channels[56 * 4])
        stage.layOut()
        app.goBack()
        await until({ stage.layOut(); return stage.offset == place }, "where it was left")
        stage.press(124)
        #expect(ringed() == 56 * 4 + 1 && stage.offset == place)
        // Chosen in the sidebar while it's shown: its top, as any page.
        app.navigator.selectPage(.channels)
        await until({ stage.layOut(); return stage.offset == 0 })
    }

    @Test func theWordsThatNarrowedAPageComeBackWithIt() async {
        let stage = await channels(), app = stage.app
        app.navigator.searchText = "Channel 1"   // a hundred of them
        await until({ stage.layOut(); return stage.scroll?.lastOffset ?? .infinity < 1_000 })
        stage.scroll?.scrollPage(to: 500)
        app.navigator.browseChannel(.sample(120))
        #expect(app.navigator.searchText.isEmpty)
        stage.layOut()
        app.goBack()
        #expect(app.navigator.searchText == "Channel 1")
        await until({ stage.layOut(); return stage.offset == 500 }, "where it was left")
        // From the sidebar it's all of them, from the top.
        app.navigator.selectPage(.latest); stage.layOut(); app.navigator.selectPage(.channels)
        #expect(app.navigator.searchText.isEmpty)
        await until({ stage.layOut(); return stage.scroll?.lastOffset ?? 0 > 3_000 && stage.offset == 0 })
    }

    @Test func wordsNothingHereHasDont() async {
        let stage = await channels(), app = stage.app
        stage.scroll?.scrollPage(to: 2_000)
        app.navigator.searchText = "lathes"
        await until({ stage.layOut(); return stage.scroll == nil }, "no channel has them")
        app.navigator.searchText = "Channel"
        await until({ stage.layOut(); return stage.scroll?.lastOffset ?? 0 > 3_000 })
        #expect(stage.offset == 0, "another list")
        app.navigator.searchText = "lathes"; app.submitSearch()
        #expect(app.library.selection == .search())
        app.goBack()
        #expect(app.library.selection == .channels && app.navigator.searchText.isEmpty, "they went to YouTube")
        app.navigator.searchText = "https://www.youtube.com/channel/\(Channel.sample(120).id)"; app.submitSearch()
        #expect(app.library.selectedChannel?.id == Channel.sample(120).id)
        app.goBack()
        #expect(app.library.selection == .channels && app.navigator.searchText.isEmpty, "a link was followed")
    }

    @Test func historysWordsAreItsOwn() {
        let app = AppModel.quiet(feeds: feeds)
        app.playbackLibrary.recordWatch(.sample(1), seconds: 60)
        app.navigator.selectPage(.history)
        app.navigator.searchText = "Video 1"
        app.goBack()
        #expect(app.navigator.searchText.isEmpty)
        app.goForward()
        #expect(app.library.selection == .history && app.navigator.searchText == "Video 1")
    }

    @Test func aChannelsPlaylistsComeBackAsTheyWereLeft() async throws {
        let app = AppModel.quiet(feeds: feeds)
        app.library.channelPages.fetchPlaylists = { _ in (0..<60).map { Playlist(id: "PLmadeup\($0)", title: "Playlist \($0)") } }
        app.navigator.open(.channel(Channel.sample(3).id, tab: .playlists))
        let stage = PageStage(app)
        await until({ stage.layOut(); return stage.scroll?.lastOffset ?? 0 > 2_000 }, "no playlists")
        stage.scroll?.scrollPage(to: 1_500)
        app.navigator.openPlaylist(Playlist(id: "PLmadeup20", title: "Playlist 20"))
        stage.layOut()
        app.goBack()
        await until({ stage.layOut(); return stage.offset == 1_500 }, "where they were left")
        app.navigator.channelTabRequest = .init(channel: Channel.sample(3).id, tab: .live)
        await until({ stage.layOut(); return stage.offset == 0 })
        app.navigator.channelTabRequest = .init(channel: Channel.sample(3).id, tab: .playlists)
        await until({ stage.layOut(); return stage.offset == 1_500 }, "nor does another tab lose it")
    }
}
