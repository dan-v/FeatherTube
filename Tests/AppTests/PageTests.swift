import Foundation
import Observation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

@MainActor @Suite struct PageTests {
    let page = Page()

    // MARK: Paging

    func next(_ numbers: [Int], more: Bool = true) -> FeedPage {
        FeedPage(videos: numbers.map { .sample($0) }, more: more ? { @MainActor in FeedPage(videos: [], more: nil) } : nil)
    }

    @Test func aNextPageAddsWhatIsNotHere() {
        page.videos = [.sample(1), .sample(2)]
        page.append(next([2, 3, 3, 4]))
        #expect(page.videos == [1, 2, 3, 4].map { .sample($0) } && page.more != nil && !page.manualContinuation)
        page.append(next([5], more: false))
        #expect(page.videos.count == 5 && page.more == nil && !page.manualContinuation)
    }

    @Test func onlyRepeatsIsTheEnd() {
        page.videos = [.sample(1)]
        page.append(next([1]))
        #expect(page.more == nil && !page.manualContinuation)
    }

    @Test func anEmptyOrFilteredPageWaitsForLoadMore() {
        page.videos = [.sample(1)]
        page.append(next([]))
        #expect(page.more != nil && page.manualContinuation)
        page.append(next([2])) { _ in false }
        #expect(page.videos.count == 1 && page.more != nil && page.manualContinuation)
        page.append(next([], more: false))
        #expect(page.more == nil && !page.manualContinuation)
    }

    @Test func aCancelledNextPageIsDroppedAndTheOneAfterItCounts() async {
        let old = Answer<FeedPage>(), new = Answer<FeedPage>()
        page.more = { try await old() }
        page.loadMore(); page.loadMore()
        await until({ old.isWaiting })
        page.cancelMore()
        #expect(!page.loadingMore && old.asked == 1)
        page.more = { try await new() }
        page.loadMore()
        await until({ new.isWaiting })
        old.fail()
        try? await Task.sleep(for: .milliseconds(5))
        #expect(page.loadingMore && page.moreError == nil, "the new list's page is still on its way")
        new.give(next([1], more: false))
        await until({ !page.loadingMore })
        #expect(page.videos == [.sample(1)])
    }

    // MARK: Its place

    @Test func aPageIsAwayWhenScrolledOrBeingPickedFrom() {
        #expect(!page.defersUpdates)
        page.setScrolled(true); #expect(page.defersUpdates)
        page.setScrolled(false); #expect(!page.defersUpdates)
        page.setSelecting(true); #expect(page.defersUpdates)
        page.returnToTop(); #expect(page.defersUpdates, "still picking")
        page.setSelecting(false); #expect(!page.defersUpdates)
    }

    /// Back shows the page at its top first and then scrolls it: that first report isn't its place.
    @Test func untilItSettlesTheTopIsNotItsPlace() {
        page.appear(settles: true)
        page.setScrolled(false); #expect(page.defersUpdates)
        page.setScrolled(true); page.setScrolled(false); #expect(!page.defersUpdates, "scrolled, then back at the top")
        page.appear(settles: true)
        page.settle(away: false); #expect(!page.defersUpdates, "it had nowhere to go")
        page.setScrolled(true); page.settle(away: false)
        #expect(page.defersUpdates, "settling is over: only a scroll moves it")
    }

    @Test func aHeldAnswerIsTakenOnce() {
        page.hold(.init(apply: { _ in }, answered: Date()), news: true)
        #expect(page.hasNews && page.held != nil)
        #expect(page.takeHeld() != nil && !page.hasNews && page.takeHeld() == nil)
    }

    // MARK: In a library

    @Test func onePagesAnswerDoesNotRedrawAnother() async {
        let feeds = FakeFeeds(), library = Library(cacheURL: TestMedia.folder.appending(path: "\(UUID())"), account: FakeAccount(), makeResolver: { feeds })
        nonisolated(unsafe) var latest = false, home = false
        withObservationTracking { _ = (library.videos, library.page("latest").refreshing) } onChange: { latest = true }
        withObservationTracking { _ = library.homeVideos } onChange: { home = true }
        library.refresh(recommended: true)
        await until({ feeds.home.isWaiting })
        feeds.home.give([.sample(1)])
        await until({ !library.refreshing && library.homeVideos.count == 1 })
        #expect(home && !latest)
    }
}
