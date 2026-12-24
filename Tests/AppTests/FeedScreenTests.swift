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

    /// The first page is made before it's measured, and lists nothing until it is.
    @Test func atLaunchAPageWithVideosNeverSaysItHasNone() async {
        let feeds = FakeFeeds(), app = AppModel.quiet(feeds: feeds)
        app.library.refreshCurrent()
        await until({ feeds.latest.isWaiting })
        feeds.latest.give((0..<30).map { .sample($0, channel: .sample($0)) })
        await until({ app.library.videos.count == 30 })
        FeedScreen.lastWidth = 0
        let said = DevHarness.redraws["EmptyFeed"], stage = PageStage(app)
        #expect(DevHarness.redraws["EmptyFeed"] == said)
        await stage.settled()
        #expect(stage.grid?.videos.count == 30)
    }
}

/// X on a page. The card's other ways to be dismissed are in `GridPointerTests`.
@MainActor @Suite struct DismissKeyTests {
    let feeds = FakeFeeds()

    /// A page with 30 videos, the ring on the third.
    private func page(_ route: Route, _ answer: KeyPath<FakeFeeds, Answer<[FeedVideo]>>) async -> PageStage {
        let app = AppModel.quiet(feeds: feeds)
        app.library.selection = route
        app.library.refreshCurrent()
        await until({ feeds[keyPath: answer].isWaiting })
        feeds[keyPath: answer].give((0..<30).map { .sample($0, channel: .sample($0)) })
        let stage = PageStage(app)
        await stage.settled()
        for _ in 0..<3 { stage.press(124) }
        #expect(stage.ringed == 2)
        return stage
    }

    @Test func aFeedLosesItsCardAndTheRingGoesToTheNext() async {
        let stage = await page(.latest, \.latest), app = stage.app
        stage.press(7, "x")
        #expect(app.playbackLibrary.dismissedIDs == [FeedVideo.sample(2).id] && app.ringed == FeedVideo.sample(3).id)
        await until({ stage.layOut(); return stage.grid?.videos.count == 29 })
        #expect(stage.ringed == 2, "where the other was")
    }

    @Test func yourOwnListKeepsBoth() async {
        let stage = await page(.watchLater, \.watchLater), app = stage.app
        stage.press(7, "x")
        #expect(app.playbackLibrary.dismissedIDs.isEmpty && stage.ringed == 2 && app.confirmation == nil)
    }

    @Test func withDismissedVideosShownTheRingStays() async {
        let stage = await page(.latest, \.latest), app = stage.app
        app.showDismissed = true
        stage.press(7, "x")
        #expect(app.playbackLibrary.dismissedIDs == [FeedVideo.sample(2).id] && stage.ringed == 2)
    }
}

/// When a list asks for its next page: as its end comes within a screen of view, however it got there.
@MainActor @Suite struct NextPageTests {
    let feeds = FakeFeeds(), next = Answer<FeedPage>()
    private func videos(_ numbers: Range<Int>) -> [FeedVideo] { numbers.map { .sample($0) } }

    /// Home with 100 videos and a page after them, in a window `size` big.
    private func home(_ size: CGSize) async -> PageStage {
        let next = next
        feeds.homeMore = { try await next() }
        let app = AppModel.quiet(feeds: feeds)
        app.library.selection = .home
        app.library.refreshCurrent()
        await until({ feeds.home.isWaiting })
        feeds.home.give(videos(0..<100))
        await until({ app.library.homeVideos.count == 100 })
        let stage = PageStage(app, size: size)
        await stage.settled()
        #expect(stage.grid?.endInView == false && next.asked == 0)
        return stage
    }
    /// Longer than anything here takes to ask.
    private func aMoment(_ stage: PageStage) async {
        for _ in 0..<10 { stage.layOut(); try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// On a big display a refreshed Home ends within a screen of view from its first half on, while its request still runs.
    @Test func aRefreshedListAsksOnceItsOwnRequestIsOver() async {
        let stage = await home(CGSize(width: 2340, height: 1388)), app = stage.app
        app.library.refreshCurrent()
        await until({ feeds.home.isWaiting })
        feeds.homePart?(videos(200..<235))
        await until({ stage.layOut(); return stage.grid?.videos.count == 35 })
        await aMoment(stage)
        #expect(stage.grid?.endInView == true && next.asked == 0, "one request at a time")
        feeds.home.give(videos(200..<270))
        await until({ stage.layOut(); return next.isWaiting }, "its end is still in view")
    }

    @Test func aListRefusedBecauseAVideoCoversItAsksWhenThatIsLeft() async {
        let stage = await home(CGSize(width: 1040, height: 800)), app = stage.app
        app.play(.sample(1))
        #expect(app.expandedPlayer)
        stage.scroll?.scrollPage(to: .greatestFiniteMagnitude)
        await aMoment(stage)
        #expect(stage.grid?.endInView == true && next.asked == 0, "nobody is reading it")
        app.goBack()
        await until({ stage.layOut(); return next.isWaiting })
    }

    @Test func aListRefusedBecauseAnotherPageIsReadAsksOnceThatIsOver() async {
        let stage = await home(CGSize(width: 1040, height: 800)), library = stage.app.library
        library.selection = .latest
        library.refreshCurrent()
        await until({ stage.layOut(); return feeds.latest.isWaiting })
        library.selection = .home
        await stage.settled()
        stage.scroll?.scrollPage(to: .greatestFiniteMagnitude)
        await aMoment(stage)
        #expect(stage.grid?.endInView == true && next.asked == 0, "one request at a time")
        feeds.latest.give([])
        await until({ stage.layOut(); return next.isWaiting })
    }

    /// In the scroll itself, one page at a time, and no further than a screen beyond view.
    @Test func aListIsReadAsFarAsItIsScrolled() async {
        let stage = await home(CGSize(width: 1040, height: 800)), next = next
        for from in [100, 200, 300] {
            let asked = next.asked
            stage.scroll?.scrollPage(to: .greatestFiniteMagnitude)
            #expect(stage.app.library.loadingMore)
            for _ in 0..<20 { stage.scroll?.scrollPage(to: stage.offset - 5); stage.layOut(); await Task.yield() }
            await until({ next.isWaiting })
            #expect(next.asked == asked + 1)
            next.give(FeedPage(videos: videos(from..<from + 100), more: { try await next() }))
            await until({ stage.layOut(); return stage.grid?.videos.count == from + 100 })
            await aMoment(stage)
            #expect(next.asked == asked + 1 && stage.grid?.endInView == false)
        }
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
