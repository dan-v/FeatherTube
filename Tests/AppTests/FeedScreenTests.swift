import AppKit
import SwiftUI
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The browsing page as a view: what it asks of the window around it.
@MainActor @Suite struct FeedScreenTests {
    /// The placeholder cards are as wide as the page last measured. As the page's minimum width they kept it from getting narrower
    /// with its window, and the split view put it over the sidebar instead.
    @Test func aPageOfPlaceholdersGetsNarrowerWithItsWindow() async {
        let app = AppModel.quiet()
        app.library.refreshCurrent()
        let host = NSHostingController(rootView: FeedScreen().environment(app))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1400, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host.view
        host.view.frame = CGRect(x: 0, y: 0, width: 1400, height: 800)
        host.view.layoutSubtreeIfNeeded()
        // The placeholders come in after a moment, so a quick load shows none.
        try? await Task.sleep(for: .milliseconds(Motion.dwellSkeleton + 400))
        host.view.layoutSubtreeIfNeeded()
        #expect(app.library.refreshing)
        #expect(host.sizeThatFits(in: CGSize(width: 700, height: 600)).width <= 700)
        window.close()
    }

    /// This Mac's history and YouTube's are two lists on one page: each keeps its place, and says when it's scrolled.
    @Test func eachHistoryKeepsItsOwnPlace() async throws {
        let feeds = FakeFeeds(), app = AppModel.quiet(feeds: feeds), library = app.library
        for n in 1...60 { app.playbackLibrary.markWatched(.sample(n)) }
        library.selection = .history
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FeedScreen().environment(app))
        defer { window.close() }
        func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? { view as? T ?? view?.subviews.lazy.compactMap { find(type, in: $0) }.first }
        func grid() -> GridView? { window.contentView?.layoutSubtreeIfNeeded(); return find(GridView.self, in: window.contentView) }
        func scroll(to offset: CGFloat) async throws {
            await until({ grid()?.onScroll != nil })
            try #require(grid()?.enclosingScrollView).scrollPage(to: offset)
            await until({ library.page("history").defersUpdates })
        }

        await until({ grid()?.videos.count == 60 })
        try await scroll(to: 900)
        library.selectHistorySource(.youtube)
        await until({ feeds.history.isWaiting })
        feeds.history.give((101...160).map { .sample($0) })
        await until({ grid()?.videos.first == .sample(101) })
        #expect(grid()?.pageOffset == 0 && !library.page("history").defersUpdates)
        try await scroll(to: 600)
        library.selectHistorySource(.local)
        await until({ grid()?.videos.first?.id != FeedVideo.sample(101).id && grid()?.pageOffset == 900 })
    }
}

/// What a failed page looks like: the network's symbol only when the network failed.
@MainActor @Suite struct FailedPageTests {
    @Test func theSymbolFollowsWhatWentWrong() {
        #expect(PageMessage(failed: "", "The Internet connection appears to be offline.") {}.symbol == "wifi.slash")
        #expect(PageMessage(failed: "", SessionRejected().localizedDescription) {}.symbol == "person.crop.circle.badge.exclamationmark")
        #expect(PageMessage(failed: "", "ERROR: [youtube:tab] x: Unable to extract data") {}.symbol == "exclamationmark.triangle")
    }

    /// Nothing a person reads names a status code or an account's plumbing.
    @Test func anErrorHasNoCodes() {
        for said in [HTTPFailure(status: 403).localizedDescription, SessionRejected().localizedDescription]
            + ["sabr", "drm", "forbidden", "logged_out", "solve", "new"].map(PremiumHealth.describe) {
            #expect(!said.contains("40") && !said.contains("HTTP") && !said.contains("SABR") && !said.contains("solver") && !said.contains("session"), "\(said)")
        }
    }
}
