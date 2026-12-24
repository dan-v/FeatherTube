import Foundation
import TubeCore

/// Every change ⌘Z takes back: to Up Next, to what the feeds and History show, to Watch Later, to subscriptions. Each is undone by its
/// opposite, made the same way, so ⇧⌘Z makes it again.
@MainActor final class UndoableEdits {
    private let playbackLibrary: PlaybackLibrary, personal: PersonalLibrary, library: Library
    private let undoManager: @MainActor () -> UndoManager?

    init(playbackLibrary: PlaybackLibrary, personal: PersonalLibrary, library: Library, undoManager: @escaping @MainActor () -> UndoManager?) {
        self.playbackLibrary = playbackLibrary; self.personal = personal; self.library = library; self.undoManager = undoManager
    }

    /// The change just made: what the menu calls it, and what takes it back.
    private func made(_ name: String, undo: @escaping @MainActor (UndoableEdits) -> Void) {
        undoManager()?.registerUndo(withTarget: self, handler: undo)
        undoManager()?.setActionName(name)
    }
    /// After a restore, or as another account: the lists aren't the ones these changes were made to.
    func forget() { undoManager()?.removeAllActions(withTarget: self) }

    // MARK: The feeds

    /// "Not interested": the cards leave the feeds without counting as watched. False when they already had.
    @discardableResult
    func dismiss(_ videos: [FeedVideo]) -> Bool { dismissing(videos.map(\.id), back: false) }
    func restoreToFeeds(_ video: FeedVideo) { dismissing([video.id], back: true) }

    @discardableResult
    private func dismissing(_ ids: [String], back: Bool) -> Bool {
        let changed = back ? ids.filter(playbackLibrary.isDismissed) : playbackLibrary.dismiss(ids)
        guard !changed.isEmpty else { return false }
        if back { playbackLibrary.undismiss(changed) }
        made(changed.count == 1 ? "Dismiss" : "Dismiss Videos") { $0.dismissing(changed, back: !back) }
        return true
    }

    /// A channel in or out of the recommendations.
    func setHidden(_ channel: Channel, _ hidden: Bool) {
        personal.setHidden(channel, hidden: hidden)
        made("Hide Channel") { $0.setHidden(channel, !hidden) }
    }

    // MARK: Up Next

    /// In or out of the queue. False when nothing changed.
    @discardableResult
    func toggleQueued(_ video: FeedVideo) -> Bool {
        if playbackLibrary.isQueued(video.id) { editQueue([.remove(id: video.id)], name: "Remove from Up Next") }
        else { editQueue([.insert(video, at: playbackLibrary.queue.count)], name: "Add to Up Next") }
    }

    /// At the end of the queue, those already in it left where they are. False when there wasn't room for them all.
    @discardableResult
    func enqueue(_ videos: [FeedVideo], name: String = "Add to Up Next") -> Bool {
        let fresh = videos.filter { !playbackLibrary.isQueued($0.id) }
        editQueue(fresh.enumerated().map { .insert($1, at: playbackLibrary.queue.count + $0) }, name: name)
        return fresh.allSatisfy { playbackLibrary.isQueued($0.id) }
    }

    @discardableResult
    func playNext(_ video: FeedVideo) -> Bool { editQueue([.insert(video, at: 0)], name: "Play Next") }
    func removeFromQueue(_ video: FeedVideo) { editQueue([.remove(id: video.id)], name: "Remove from Up Next") }
    func moveInQueue(_ video: FeedVideo, to index: Int) { editQueue([.move(id: video.id, to: index)], name: "Move in Up Next") }

    /// Queue edits, each undone by its inverse (`QueueEdit`): ⌘Z touches only the videos this changed, so what was added, played or
    /// moved since stays. False when nothing changed.
    @discardableResult
    private func editQueue(_ edits: [QueueEdit], name: String) -> Bool {
        var inverses: [QueueEdit] = []
        for edit in edits {
            let before = playbackLibrary.queue
            guard playbackLibrary.apply(edit), let inverse = edit.inverse(before: before) else { continue }
            inverses.insert(inverse, at: 0)
        }
        guard !inverses.isEmpty else { return false }
        made(name) { $0.editQueue(inverses, name: name) }
        return true
    }

    /// Every video leaves the queue; ⌘Z brings them back in the same order.
    func clearQueue() { arrangeQueue([], name: "Clear Up Next") }

    /// The whole queue at once (a clear, a shuffle): undone and redone as wholes.
    func arrangeQueue(_ videos: [FeedVideo], name: String) {
        let before = playbackLibrary.queue
        guard videos.map(\.id) != before.map(\.id) else { return }
        playbackLibrary.replaceQueue(videos)
        made(name) { $0.arrangeQueue(before, name: name) }
    }

    // MARK: The account's lists

    /// ⌘Z does the opposite even before YouTube has answered (the account's write is followed by another), and only in the account it
    /// was made in. A change that came to nothing has nothing to undo. The list can't say which: it holds only what's been loaded.
    func setWatchLater(_ video: FeedVideo, saved: Bool, name: String? = nil) {
        let account = PremiumSession.generation, name = name ?? (saved ? "Save to Watch Later" : "Remove from Watch Later")
        let change = library.setWatchLater(video: video, saved: saved)
        made(name) {
            guard PremiumSession.generation == account, !change.failed else { return }
            $0.setWatchLater(video, saved: !saved, name: name)
        }
    }

    /// As Watch Later's, and only while the channel is still followed, or not, as this left it: one that YouTube refused changed nothing.
    /// A card knows less of a channel than the list does, which is how it goes back.
    func setSubscribed(_ channel: Channel, _ subscribed: Bool, name: String? = nil) {
        let account = PremiumSession.generation, name = name ?? (subscribed ? "Subscribe" : "Unsubscribe")
        let channel = library.channel(forID: channel.id) ?? channel
        library.changeSubscription(channel, subscribed: subscribed)
        made(name) {
            guard PremiumSession.generation == account, $0.library.wantsToFollow(channel.id) == subscribed else { return }
            $0.setSubscribed(channel, !subscribed, name: name)
        }
    }

    // MARK: History

    /// ⌘Z puts back exactly what was there: how far in you were, or, for a video you'd never played, no entry in History at all.
    func toggleWatched(_ video: FeedVideo) {
        let before = playbackLibrary.state.record(for: video.id), watched = playbackLibrary.isWatched(video.id)
        if watched { playbackLibrary.markUnwatched(id: video.id) } else { playbackLibrary.markWatched(video) }
        let name = watched ? "Mark as Unwatched" : "Mark as Watched"
        made(name) { edits in
            // Marked the other way since: that stands.
            guard edits.playbackLibrary.isWatched(video.id) != watched else { return }
            edits.restoreWatch(video.id, to: before, name: name)
        }
    }

    /// Out of this Mac's History, with its place and watched mark. False when it wasn't there.
    func removeFromHistory(_ video: FeedVideo) -> Bool {
        guard let before = playbackLibrary.state.record(for: video.id) else { return false }
        playbackLibrary.removeWatchRecord(id: video.id)
        made("Remove from History") { $0.restoreWatch(video.id, to: before, name: "Remove from History") }
        return true
    }

    /// A watch record put back as it was, and ⇧⌘Z (or ⌘Z again) the other way.
    private func restoreWatch(_ id: String, to record: WatchRecord?, name: String) {
        let current = playbackLibrary.state.record(for: id)
        playbackLibrary.restoreWatch(record, id: id)
        made(name) { $0.restoreWatch(id, to: current, name: name) }
    }
}
