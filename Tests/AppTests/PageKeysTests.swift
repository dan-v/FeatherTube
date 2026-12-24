import AppKit
import SwiftUI
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The keys of pages without cards, and what Return and Escape do on a page.
@MainActor @Suite struct PageKeysTests {
    let feeds = FakeFeeds()

    /// Signed in and following Alpha to Kilo, on the Channels page.
    func following() async -> AppModel {
        let app = AppModel.quiet(feeds: feeds)
        let names = ["Alpha", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf", "Hotel", "India", "Juliett", "Kilo"]
        app.library.syncSubscriptions()
        await until({ feeds.subscriptions.isWaiting })
        feeds.subscriptions.give(names.enumerated().map { Channel(id: Channel.sample($0 + 1).id, title: $1) })
        await until({ app.library.channels.count == names.count })
        app.navigator.selectPage(.channels)
        return app
    }

    static func press(_ code: UInt16, _ characters: String = "", held: Bool = false, in window: NSWindow? = nil) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: held, keyCode: code)!
    }

    @Test func theArrowsGoFromChannelToChannelAndReturnOpensOne() async throws {
        let app = await following()
        // Four to a row: 1000 less the gutters.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChannelsView().environment(app))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        await until({ window.firstResponder is GridKeys.KeyView })
        let keys = try #require(window.firstResponder as? GridKeys.KeyView)
        func chosen() -> String? { app.library.channels.first { $0.id == app.ringed }?.title }
        // Every session hears what another suite's says of the account, and Escape would put that away first.
        while app.dismissNotice() {}

        keys.keyDown(with: Self.press(125)); #expect(chosen() == "Alpha")
        keys.keyDown(with: Self.press(124)); #expect(chosen() == "Bravo")
        keys.keyDown(with: Self.press(125)); #expect(chosen() == "Foxtrot", "a row down")
        keys.keyDown(with: Self.press(0, "k")); #expect(chosen() == "Bravo")
        keys.keyDown(with: Self.press(53)); #expect(chosen() == nil)
        // Narrowed: Bravo, Echo, Foxtrot… The arrows start from where the ring was.
        app.navigator.searchText = "o"
        keys.keyDown(with: Self.press(124))
        #expect(chosen() == "Echo")
        keys.keyDown(with: Self.press(36, "\r"))
        #expect(app.library.selectedChannel?.title == "Echo")
    }

    /// Return narrows no further, so with nothing left on the page the words are for YouTube.
    @Test func returnSearchesYouTubeWhenThePageHasNothing() async {
        let app = await following()
        app.navigator.searchText = "golf"
        app.submitSearch()
        #expect(app.library.selection == .channels)
        app.navigator.searchText = "lathes"
        app.submitSearch()
        #expect(app.library.selection == .search() && app.library.searchQuery == "lathes")

        app.playbackLibrary.recordWatch(.sample(1), seconds: 60)
        app.navigator.selectPage(.history)
        app.navigator.searchText = "Video 1"
        app.submitSearch()
        #expect(app.library.selection == .history)
        app.navigator.searchText = "lathes again"
        app.submitSearch()
        #expect(app.library.selection == .search() && app.library.searchQuery == "lathes again")
    }

    /// The page under it is dimmed, and its own list is longer than the sheet.
    @Test func whatScrollsAPageScrollsTheShortcutsWhileTheyAreOpen() throws {
        let app = AppModel.quiet()
        app.showingShortcuts = true
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(MainWindow.id)
        window.contentView = NSHostingView(rootView: ShortcutSheetLayer().environment(app))
        func layOut() { window.contentView?.layoutSubtreeIfNeeded() }
        layOut()
        func scrolls(in view: NSView?) -> [NSScrollView] { view.map { ($0 as? NSScrollView).map { [$0] } ?? $0.subviews.flatMap(scrolls) } ?? [] }
        let list = try #require(scrolls(in: window.contentView).first)
        func after(_ code: UInt16, _ characters: String = "") -> CGFloat { NSApp.sendEvent(Self.press(code, characters, in: window)); return list.pageOffset }
        #expect(list.lastOffset > 200)
        #expect(after(125) == 60 && after(126) == 0, "the arrows")
        #expect(after(49, " ") > 100 && after(116) == 0, "Space and Page Up")
        #expect(after(119) == list.lastOffset && after(115) == 0, "End and Home")
        #expect(after(0, "j") == 0 && app.showingShortcuts)
        _ = after(53)
        #expect(!app.showingShortcuts)
        layOut()
    }

    @Test func escapePutsTheNoticeAwayThenTheRing() {
        let app = AppModel.quiet()
        while app.dismissNotice() {}
        app.playbackLibrary.error = "Something"; app.library.error = "Something else"
        app.ringed = "a card"
        #expect(app.notice == "Something else" && app.clearNoticeOrRing())
        #expect(app.notice == "Something" && app.clearNoticeOrRing() && app.notice == nil && app.ringed != nil)
        #expect(app.clearNoticeOrRing() && app.ringed == nil && !app.clearNoticeOrRing())
    }
}
