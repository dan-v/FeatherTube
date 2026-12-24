import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// ⌘Z and ⇧⌘Z over the account's own lists, with writes answered by hand, and what ends them.
@MainActor @Suite struct AccountUndoTests {
    let app: AppModel, feeds = FakeFeeds(), account = FakeAccount(), undo = UndoManager()
    let video = FeedVideo.sample(1)
    var library: Library { app.library }

    init() { undo.groupsByEvent = false; app = .quiet(feeds: feeds, account: account, undo: undo) }
    func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }
    /// YouTube takes what was just asked of Watch Later.
    func taken(_ count: Int = 1) async {
        for _ in 0..<count { await until({ account.watchLaterWrites.isWaiting }); account.watchLaterWrites.give(()) }
        await until({ library.changingWatchLater.isEmpty })
    }

    /// YouTube refuses what was just asked of Watch Later.
    func refused() async {
        await until({ account.watchLaterWrites.isWaiting })
        account.watchLaterWrites.fail()
        await until({ library.changingWatchLater.isEmpty })
    }

    // MARK: Watch Later

    /// W on a card.
    @Test func aSaveGoesBackAndForthUnderItsOwnName() async {
        step { app.triage(video, .watchLater) }
        await taken()
        #expect(library.isInWatchLater(video.id) && undo.undoActionName == "Save to Watch Later")
        undo.undo(); await taken()
        #expect(!library.isInWatchLater(video.id) && undo.redoActionName == "Save to Watch Later")
        undo.redo(); await taken()
        #expect(library.isInWatchLater(video.id) && account.writes.map(\.added) == [true, false, true])
    }

    /// Those already listed stay as they are, and one on its way out is wanted after all.
    @Test func droppedVideosAreSavedAndTakenOutTogether() async {
        let leaving = FeedVideo.sample(2), new = FeedVideo.sample(3)
        library.page("watchLater").videos = [video, leaving]
        library.setWatchLater(video: leaving, saved: false)
        step { app.saveToWatchLater([video, leaving, new]) }
        await taken(3)
        #expect(library.watchLaterVideos.map(\.title).sorted() == ["Video 1", "Video 2", "Video 3"])
        undo.undo(); await taken(2)
        #expect(library.watchLaterVideos == [video])
    }

    // MARK: Watch Later cleans itself

    /// `watched` to its end, or to `position`.
    func finish(_ watched: FeedVideo? = nil, reachedEnd: Bool = true, position: Double = 600, enabled: Bool = true, signedIn: Bool = true) {
        WatchLaterCleaner(library: library, edits: app.edits, enabled: { enabled }, signedIn: { signedIn }, developmentSession: { false })
            .finished(watched ?? video, reachedEnd: reachedEnd, position: position)
    }

    @Test func aFinishedVideoLeavesAndCanComeBack() async {
        library.page("watchLater").videos = [video]
        step { finish() }
        finish(reachedEnd: false, position: 599)
        await taken()
        #expect(account.writes.map(\.added) == [false] && undo.undoActionName == "Remove from Watch Later", "the end and then leaving in the outro: one removal")
        undo.undo(); await taken()
        #expect(library.watchLaterVideos == [video])
        undo.redo(); await taken()
        #expect(library.watchLaterVideos.isEmpty && account.writes.map(\.added) == [false, true, false])
    }

    @Test func whatStaysInTheList() {
        library.page("watchLater").videos = [video]
        finish(enabled: false)
        finish(signedIn: false)
        finish(reachedEnd: false, position: 100)
        #expect(library.changingWatchLater.isEmpty && !undo.canUndo, "turned off, signed out, or not finished")
    }

    /// What YouTube has of the list after its first page, a video a page; `read` hears of each that's asked for.
    func below(_ videos: ArraySlice<Int>, read: @escaping @MainActor (Int) -> Void) -> (@MainActor () async throws -> FeedPage)? {
        guard let first = videos.first else { return nil }
        return { read(first); return FeedPage(videos: [.sample(first)], more: below(videos.dropFirst(), read: read)) }
    }

    @Test func aFinishedVideoIsLookedForBelowWhatsLoaded() async {
        library.page("watchLater").videos = [.sample(5)]
        var read: [Int] = []
        feeds.watchLaterMore = below([1, 6]) { #expect(RequestDemand.lane == .background); read.append($0) }
        undo.beginUndoGrouping()
        finish(); finish()
        await until({ feeds.watchLater.isWaiting })
        feeds.watchLater.give([.sample(5)])
        await taken()
        undo.endUndoGrouping()
        #expect(account.writes == [.init(id: video.id, added: false)] && read == [1], "no further than the video")
        undo.undo(); await taken()
        #expect(library.isInWatchLater(video.id) && !undo.canUndo)
    }

    /// The list is read once, not for every video that ends.
    @Test func aFinishedVideoThatIsNotInTheListChangesNothing() async {
        var read: [Int] = []
        feeds.watchLaterMore = below([6, 7]) { read.append($0) }
        undo.beginUndoGrouping()
        finish()
        await until({ feeds.watchLater.isWaiting })
        feeds.watchLater.give([.sample(5)])
        finish(.sample(2)); finish(.sample(6))
        await taken()
        #expect(account.writes.map(\.id) == [FeedVideo.sample(6).id] && read == [6, 7] && feeds.watchLater.asked == 1)
        // Gone from what was read, too.
        finish(.sample(6)); finish(.sample(7))
        await taken()
        undo.endUndoGrouping()
        #expect(account.writes.map(\.id) == [6, 7].map { FeedVideo.sample($0).id } && read == [6, 7] && feeds.watchLater.asked == 1)
    }

    /// No answer, the list changed or another account signed in meanwhile: nothing is known of the video, and it stays.
    @Test func aLookThatComesToNothingRemovesNothing() async {
        func look(for finished: FeedVideo, _ meanwhile: () async -> Void) async {
            finish(finished)
            await until({ feeds.watchLater.isWaiting })
            await meanwhile()
        }
        await look(for: video) { await feeds.watchLater.failLate() }
        await look(for: video) {
            step { app.triage(video, .watchLater) }   // saved again, whatever became of it at its end
            await taken()
            await feeds.watchLater.giveLate([video])
        }
        let another = FeedVideo.sample(2)
        await look(for: another) {
            account.key = "another"; account.fingerprint = "another session"
            account.announcements.post(name: .sessionChanged, object: nil)
            await feeds.watchLater.giveLate([another])
        }
        #expect(account.writes.map(\.added) == [true] && feeds.watchLater.asked == 3)
    }

    @Test func aListWithoutAnEndIsNotReadForever() async {
        var read = 0
        func more() -> FeedPage { read += 1; return FeedPage(videos: [.sample(100 + read)], more: { more() }) }
        feeds.watchLaterMore = { more() }
        finish()
        await until({ feeds.watchLater.isWaiting })
        feeds.watchLater.give([.sample(5)])
        await until({ read == 29 })
        undo.beginUndoGrouping()
        finish(.sample(5))
        await taken()
        undo.endUndoGrouping()
        #expect(read == 29 && account.writes.count == 1)
    }

    @Test func aRemovalYouTubeRefusedLeavesNothingToPutBack() async {
        library.page("watchLater").videos = [video]
        step { finish() }
        await refused()
        undo.undo()
        #expect(library.changingWatchLater.isEmpty && account.writes.count == 1)
    }

    /// Saved long ago, below what's loaded, and the save that failed added nothing: taking it back would remove what was there before.
    @Test func aSaveYouTubeRefusedIsntTakenBack() async {
        step { app.triage(video, .watchLater) }
        await refused()
        undo.undo()
        #expect(library.changingWatchLater.isEmpty && account.writes.map(\.added) == [true] && !undo.canRedo)
    }

    /// ⌘Z before YouTube answered waits for the answer, and goes with the change it was to take back. So does what it would redo.
    @Test func whatWaitedForARefusedSaveIsDroppedWithIt() async {
        step { app.triage(video, .watchLater) }
        undo.undo()
        await refused()
        undo.redo()
        #expect(library.changingWatchLater.isEmpty && account.writes.map(\.added) == [true])
    }

    /// Removed, then ⌘Z, and by then the list was full.
    @Test func aVideoThatCouldntBePutBackIsntRemovedAgain() async {
        library.page("watchLater").videos = [video]
        step { app.triage(video, .watchLater) }
        await taken()
        undo.undo()
        await refused()
        undo.redo()
        #expect(library.changingWatchLater.isEmpty && account.writes.map(\.added) == [false, true])
    }

    // MARK: Subscriptions

    /// From a card, which knows less of the channel than the list.
    @Test func anUnsubscribeGoesBackAndForth() async throws {
        let channel = Channel(id: Channel.sample(1).id, title: "Channel 1", avatarURL: URL(string: "https://example.test/avatar.jpg"))
        func taken() async {
            await until({ account.subscriptionWrites.isWaiting })
            account.subscriptionWrites.give(())
            await until({ library.changingChannels.isEmpty })
        }
        try library.restoreChannels([channel], merge: false)
        step { app.changeSubscription(.sample(1), subscribed: false) }
        await taken()
        #expect(library.channels.isEmpty && undo.undoActionName == "Unsubscribe")
        undo.undo(); await taken()
        #expect(library.channels == [channel] && undo.redoActionName == "Unsubscribe")
        undo.redo(); await taken()
        #expect(library.channels.isEmpty && account.writes.map(\.added) == [false, true, false])
    }

    @Test func aSubscriptionYouTubeRefusedLeavesNothingToTakeBack() async {
        step { app.changeSubscription(.sample(1), subscribed: true) }
        await until({ account.subscriptionWrites.isWaiting })
        account.subscriptionWrites.fail()
        await until({ library.changingChannels.isEmpty })
        undo.undo()
        #expect(library.changingChannels.isEmpty && account.writes.count == 1)
    }

    // MARK: What ends it

    @Test func anotherAccountHasNothingToUndo() async {
        step { app.edits.toggleQueued(video) }
        step { app.triage(video, .watchLater) }
        await taken()
        undo.undo(); await taken()
        #expect(undo.canUndo && undo.canRedo)
        account.key = "another"; account.fingerprint = "another session"
        account.announcements.post(name: .sessionChanged, object: nil)
        #expect(!undo.canUndo && !undo.canRedo)
    }

    /// The queue before a restore isn't put back over the backup's.
    @Test func nothingFromBeforeARestoreComesBack() throws {
        let store = HistoryStore(folder: TestMedia.folder.appending(path: "\(UUID())")), backup = PlaybackLibrary(store: store)
        backup.enqueue(.sample(7)); backup.flush()
        app.playbackLibrary.enqueue(video)
        step { app.edits.clearQueue() }
        #expect(undo.canUndo)
        _ = try app.personal.restoreFile(store.url, playback: app.playbackLibrary, library: library, merge: false, beforeRestore: app.prepareForRestore)
        #expect(!undo.canUndo && app.playbackLibrary.queue.map(\.title) == ["Video 7"])
    }
}
