import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// ⌘Z and ⇧⌘Z over the account's own lists, with writes answered by hand, and what ends them.
@MainActor @Suite struct AccountUndoTests {
    let app: AppModel, account = FakeAccount(), undo = UndoManager()
    let video = FeedVideo.sample(1)
    var library: Library { app.library }

    init() { undo.groupsByEvent = false; app = .quiet(account: account, undo: undo) }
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
        finish(.sample(9))
        #expect(library.changingWatchLater.isEmpty && !undo.canUndo, "turned off, signed out, not finished, or never listed")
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
