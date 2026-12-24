import AppKit
import SwiftUI
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Moving between pages, by the sidebar, Back and Forward, a swipe, and what's typed or pasted into the search field.
extension NavigationTests {
    @Test func eachMoveIsAStepBackReturnsTo() {
        let app = app()
        #expect(app.library.selection == .latest && app.navigator.history.current.route == .latest)
        app.navigator.selectPage(.history); app.navigator.selectPage(.search()); app.navigator.selectPage(.channels)
        #expect(app.library.selection == .channels && app.navigator.history.back.map(\.route) == [.latest, .history, .search()])
        app.navigator.selectPage(.channels)
        #expect(app.navigator.history.back.count == 3, "the page you're on isn't a step")
        app.navigator.goBack(); app.navigator.goBack()
        #expect(app.library.selection == .history && app.navigator.history.forward.map(\.route) == [.channels, .search()])
        app.goForward()
        #expect(app.library.selection == .search() && app.navigator.history.back.map(\.route) == [.latest, .history])
        app.open(.channels)
        #expect(app.library.selection == .channels && app.navigator.history.forward.isEmpty, "a new place drops what was ahead")
        app.open(.latest)
        #expect(app.library.selection == .latest && app.navigator.searchText.isEmpty)
    }

    @Test func whatTheSearchFieldMakesOfALink() {
        let app = app()
        #expect(app.followLink("  plain words ") == "plain words")
        #expect(app.followLink("https://www.youtube.com/results?search_query=swift+routes") == "swift routes")
        #expect(app.followLink("https://www.youtube.com/shorts/00000000001") == nil && app.playback.error == "Shorts aren’t supported.")
        #expect(app.library.selection == .latest, "none of those leaves the page")
    }

    /// A handle or a custom address, at the tab it names. It takes a lookup, not made here.
    @Test func aChannelsLinkNamesTheChannelAndItsTab() throws {
        #expect(try #require(Navigator.channelLink("https://www.youtube.com/@apple")) == ("https://www.youtube.com/@apple", nil))
        #expect(Navigator.channelLink("youtube.com/@apple/streams")?.tab == .live)
        #expect(try #require(Navigator.channelLink("https://m.youtube.com/c/Apple/playlists")) == ("https://www.youtube.com/c/Apple", .playlists))
        #expect(Navigator.channelLink("https://www.youtube.com/user/apple")?.link == "https://www.youtube.com/user/apple")
        #expect(Navigator.channelLink("https://www.youtube.com/results?search_query=a") == nil && Navigator.channelLink("@apple") == nil)
    }

    /// It opens where the link said, and a name no channel has becomes a search. Going elsewhere before the answer drops it.
    @Test func aChannelsLinkOpensItOnceItIsKnown() async {
        let navigator = app().navigator, library = navigator.library
        var answer: CheckedContinuation<Channel, any Error>?
        navigator.lookUpChannel = { _ in try await withCheckedThrowingContinuation { answer = $0 } }
        #expect(!navigator.openChannelLink("https://www.youtube.com/results?search_query=a", otherwise: "a") && library.selection == .latest)
        func ask() async {
            answer = nil
            #expect(navigator.openChannelLink("https://www.youtube.com/@sample/streams", otherwise: "@sample"))
            await until({ answer != nil })
        }
        await ask()
        navigator.selectPage(.history)
        answer?.resume(returning: .sample(3))
        await ask()
        #expect(library.selection == .history, "left before the first answer")
        answer?.resume(returning: .sample(4))
        await until({ library.selection.channelID == Channel.sample(4).id })
        #expect(navigator.channelTabRequest?.tab == .live && navigator.history.back.map(\.route) == [.latest, .history])
        await ask()
        answer?.resume(throwing: URLError(.badServerResponse))
        await until({ library.selection == .search() })
        #expect(library.searchQuery == "@sample" && navigator.searchText == "@sample")
    }

    /// Nothing says it's being looked up, so whatever you go on to meanwhile isn't taken away again.
    @Test func aChannelsLinkIsDroppedByWhatYouDoNext() async throws {
        let app = app(), navigator = app.navigator, library = app.library
        var answer: CheckedContinuation<Channel, any Error>?
        navigator.lookUpChannel = { _ in try await withCheckedThrowingContinuation { answer = $0 } }
        navigator.open(.search(query: "one"))
        let link = try #require(Route(youTubeLink: "https://youtu.be/00000000001"))
        for (what, next) in [("another search", { library.search(query: "two") }), ("other filters", { library.filterSearch(SearchFilter(uploaded: .week)) }),
                             ("Back", app.goBack), ("a video", { app.play(.sample(1)) }), ("a video's link", { app.open(link) })] as [(String, () -> Void)] {
            answer = nil
            #expect(app.followLink("https://www.youtube.com/@sample") == nil)
            await until({ answer != nil })
            next()
            answer?.resume(returning: .sample(3))
            try await Task.sleep(for: .milliseconds(20))
            #expect(library.selection == .search(), "\(what)")
        }
        #expect(app.expandedPlayer)
        app.playback.stop()
    }

    /// Settings lists every channel with a speed of its own, and you needn't follow one to give it that.
    @Test func aChannelYouOnlyWatchedHasItsName() {
        let app = app(), video = FeedVideo.sample(1, channel: .sample(7))
        #expect(app.channel(forID: video.channelID) == nil)
        app.playbackLibrary.recordWatch(video, seconds: 60)
        #expect(app.channel(forID: video.channelID)?.title == Channel.sample(7).title)
    }

    /// With made-up trackpad events in a window that's never shown.
    @Test(.enabled(if: NSEvent.isSwipeTrackingFromScrollEventsEnabled)) func twoFingersSidewaysGoBackAndForward() throws {
        let app = app()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(MainWindow.id)
        func fingers(_ dx: Double, _ dy: Double) throws {
            for step in 0..<7 {
                let phase: Int64 = step == 0 ? 1 : step == 6 ? 4 : 2, moving = step != 0 && step != 6
                // The scroll's own direction is the content's: opposite to the fingers sideways, the same up and down.
                let x = moving ? -dx / 5 : 0, y = moving ? dy / 5 : 0
                let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0))
                scroll.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                scroll.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                scroll.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: y)
                scroll.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: x)
                scroll.location = CGPoint(x: 400, y: 300)
                app.gestures.track(try #require(NSEvent(cgEvent: scroll)), in: window)
            }
        }
        app.navigator.selectPage(.history); app.navigator.selectPage(.channels)
        try fingers(200, 0)
        #expect(app.library.selection == .history && app.gestures.progress == 0)
        try fingers(-200, 0)
        #expect(app.library.selection == .channels)
        try fingers(60, 0); try fingers(40, 200)
        #expect(app.library.selection == .channels, "a short swipe and a scroll down stay")
    }

    /// The picture's own sideways swipe scrubs, from its top edge to its bottom one.
    @Test func aSwipeOverThePictureTurnsNoPage() {
        struct Picture: NSViewRepresentable {
            func makeNSView(context: Context) -> PlayerContainer { PlayerContainer() }
            func updateNSView(_ view: PlayerContainer, context: Context) {}
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: VStack(spacing: 0) { Picture().frame(height: 420); Color.gray }.ignoresSafeArea())
        window.contentView?.layoutSubtreeIfNeeded()
        func mayStart(below top: Double) -> Bool { NavigationGestures.mayStart(in: window, at: NSPoint(x: 400, y: window.frame.height - top)) }
        #expect([5, 210, 415].allSatisfy { !mayStart(below: $0) })
        #expect([425, 595].allSatisfy(mayStart), "under it, the page turns")
    }

    @Test func theGoMenusPagesAreInTheSidebarsOrder() {
        #expect(Route.goPages.map(\.page) == [.latest, .home, .watchLater, .history, .channels] && Route.goPages.map(\.key) == ["1", "2", "3", "4", "5"])
    }

    /// Beside the details from 932 pt under the picture.
    @Test(arguments: [(1172.0, 352.0), (1480, 440), (2000, 440), (1000, 340), (932, 340), (931, nil)] as [(CGFloat, CGFloat?)])
    func theWatchPagesSideColumn(width: CGFloat, column: CGFloat?) {
        #expect(WatchLayout.sideColumn(width: width) == column)
    }

    /// A feed that lost its connection listens for it once, however many pages failed, and only until it's back.
    @Test func aLostConnectionIsListenedForUntilItReturns() async {
        let app = app(), network = FakeNetwork(online: false)
        app.networkPath = network.source
        app.library.connectionTrouble(true); app.library.connectionTrouble(true)
        #expect(network.listening == 1)
        app.library.connectionTrouble(false)
        #expect(network.listening == 0, "a page that loaded ends it")
        app.library.connectionTrouble(true)
        network.report(true)
        await until({ network.listening == 0 })
    }
}

/// ⌘Z takes back one change to the queue, leaving what has happened since; ⇧⌘Z makes it again.
@MainActor @Suite struct QueueUndoTests {
    let app: AppModel, undo = UndoManager()
    var queue: PlaybackLibrary { app.playbackLibrary }
    var titles: [String] { queue.queue.map(\.title) }

    init() { undo.groupsByEvent = false; app = .quiet(undo: undo) }
    func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }

    @Test func anAddComesOutAloneAndGoesBackWhereItWas() {
        step { app.edits.toggleQueued(.sample(1)) }
        step { app.edits.toggleQueued(.sample(2)) }
        queue.confirmQueuedPlayback(id: FeedVideo.sample(1).id)   // played meanwhile
        queue.enqueue(.sample(3))
        undo.undo()
        #expect(titles == ["Video 3"])
        undo.redo()
        #expect(titles == ["Video 2", "Video 3"])
    }

    /// What's said ("Plays next · ⌘Z undoes it") goes by the answer: with nothing changed, ⌘Z would undo something older.
    @Test func onlyWhatChangedSomethingCanBeUndone() {
        undo.groupsByEvent = true
        let first = FeedVideo.sample(1)
        #expect(app.triage(first, .dismiss) && !app.triage(first, .dismiss))
        #expect(app.triage(first, .playNext) && !app.triage(first, .playNext), "already first")
        queue.replaceQueue((2...501).map { .sample($0) })
        #expect(!app.triage(first, .queue) && !app.triage(first, .playNext) && !app.edits.enqueue([first]), "full")
        #expect(app.edits.enqueue([.sample(2)]), "one already there needs no room")
    }

    /// As the queue's panel, its button and the grid's selection add them.
    @Test func droppedVideosComeOutTogether() {
        queue.enqueue(.sample(1))
        step { app.queueDropped([.sample(1), .sample(2), .sample(3)]) }
        #expect(titles == ["Video 1", "Video 2", "Video 3"])
        undo.undo(); #expect(titles == ["Video 1"])
    }

    @Test func aRestoredCardAndAHiddenChannelGoBothWays() {
        let video = FeedVideo.sample(1), channel = Channel.sample(3)
        queue.dismiss([video.id])
        step { app.edits.restoreToFeeds(video) }
        #expect(!queue.isDismissed(video.id))
        undo.undo(); #expect(queue.isDismissed(video.id))
        step { app.edits.setHidden(channel, true) }
        #expect(undo.undoActionName == "Hide Channel")
        undo.undo(); #expect(!app.personal.isHidden(channel.id))
        undo.redo(); #expect(app.personal.isHidden(channel.id))
    }

    /// Everything that shows the queue is drawn again, and the file written, for a change to it.
    @Test func aWholePlaylistIsOneChange() {
        var changes = 0
        queue.onQueueChange = { changes += 1 }
        queue.enqueue(.sample(1))
        step { app.edits.enqueue((1...50).map { .sample($0) }) }
        #expect(changes == 2 && queue.queue == (1...50).map { .sample($0) })
        undo.undo()
        #expect(changes == 3 && queue.queue == [.sample(1)])
        undo.redo()
        #expect(changes == 4 && queue.queue == (1...50).map { .sample($0) })
    }

    @Test func aMoveARemovalAndAClearComeBack() {
        queue.enqueue(.sample(2)); queue.enqueue(.sample(3))
        step { app.edits.moveInQueue(.sample(3), to: 0) }
        step { app.edits.removeFromQueue(.sample(2)) }
        #expect(titles == ["Video 3"])
        undo.undo(); #expect(titles == ["Video 3", "Video 2"], "back in its place")
        undo.undo(); #expect(titles == ["Video 2", "Video 3"])
        undo.redo(); #expect(titles == ["Video 3", "Video 2"])
        step { app.edits.clearQueue() }
        undo.undo(); #expect(titles == ["Video 3", "Video 2"])
        undo.redo(); #expect(titles.isEmpty)
    }

    /// Back exactly as it was: how far in you were, or nothing in History at all.
    @Test func aWatchedMarkAndAHistoryEntryComeBack() {
        let known = FeedVideo.sample(1), new = FeedVideo.sample(2)
        queue.recordWatch(known, seconds: 33)
        let before = queue.state.record(for: known.id)
        for video in [known, new] { step { app.edits.toggleWatched(video) } }
        #expect(queue.isWatched(known.id) && queue.isWatched(new.id))
        undo.undo(); #expect(queue.state.record(for: new.id) == nil)
        undo.undo(); #expect(queue.state.record(for: known.id) == before)
        undo.redo(); #expect(queue.isWatched(known.id))
        undo.undo()
        step { app.removeFromHistory(known) }
        #expect(queue.state.record(for: known.id) == nil && !app.edits.removeFromHistory(known), "nothing left to remove")
        undo.undo(); #expect(queue.state.record(for: known.id) == before)
    }

    @Test func aDismissalComesBack() {
        let video = FeedVideo.sample(5)
        step { app.edits.dismiss([video]) }
        #expect(queue.isDismissed(video.id))
        undo.undo(); #expect(!queue.isDismissed(video.id))
        undo.redo(); #expect(queue.isDismissed(video.id))
    }

    @Test func addingAPlaylistSaysHowMuchAndWhyNotAll() {
        #expect(AppModel.queuedPlaylistSummary(added: 12, full: false, whole: true) == "Added 12 videos to Up Next · ⌘Z undoes it")
        #expect(AppModel.queuedPlaylistSummary(added: 1, full: false, whole: false) == "Added 1 video to Up Next · the rest didn’t load · ⌘Z undoes it")
        #expect(AppModel.queuedPlaylistSummary(added: 3, full: true, whole: false) == "Added 3 videos to Up Next · Up Next is full · ⌘Z undoes it")
        #expect(AppModel.queuedPlaylistSummary(added: 0, full: true, whole: true) == "Nothing added to Up Next · Up Next is full")
    }
}
