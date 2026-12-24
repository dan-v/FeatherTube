import Combine
import Foundation
import Observation
import TubeCore

/// Receives playback lifecycle events from the player; it owns no time observer or timer. What it holds is saved change by change in
/// `HistoryStore`.
@MainActor @Observable
final class PlaybackLibrary {
    static let full = "Up Next is full. Remove a video first."
    /// Changes constantly while watching (every saved position), so views never observe it directly. They
    /// watch the narrow facts below, which change only when something on screen would look different.
    @ObservationIgnored private(set) var state = PlaybackState()
    private(set) var queue: [FeedVideo] = []
    var queueIsFull: Bool { queue.count >= state.queueLimit }
    private(set) var watchedIDs = Set<String>()
    private(set) var dismissedIDs = Set<String>()
    /// Unfinished videos, most recently watched first.
    private(set) var resumableIDs: [String] = []
    /// Bumped when history gains or loses a video or its order changes, not when a position is saved.
    private var historyChanges = 0
    /// How far into each partly watched video its resume point is, for the bar on its card. Watched videos aren't here:
    /// `watchedIDs` fills their bar.
    private(set) var progress: [String: Float] = [:]
    /// The queue's IDs, for the cards' Queued chip: a set lookup, not a scan of the queue per card.
    private(set) var queuedIDs = Set<String>()
    var error: String?
    /// The file that couldn't be read, while changes aren't being saved.
    private(set) var unreadableFile: URL?
    @ObservationIgnored let store: HistoryStore
    @ObservationIgnored private var activeWatchID: String?
    @ObservationIgnored private var suppressActiveWatch = false
    /// Runs when the queue's contents change.
    @ObservationIgnored var onQueueChange: (() -> Void)?

    /// Reading this observes the order of history, so History and the palette stay current.
    var history: [WatchRecord] { _ = historyChanges; return state.history }
    /// The first in Up Next, past what YouTube just refused to play.
    var nextVideo: FeedVideo? { queue.first { !wasRefused($0.id) } }
    /// When YouTube last said it won't play a video: it's private, for members, not started yet. Some of those answers change, so it's
    /// asked again after an hour; at the end of every video would only be a wait.
    private var refusals: [String: Date] = [:]
    private func wasRefused(_ id: String) -> Bool { refusals[id].map { Date().timeIntervalSince($0) < 3600 } == true }
    func noteRefused(id: String, at date: Date = Date()) { refusals[id] = date }
    private func forgetRefusal(of id: String) { if refusals[id] != nil { refusals[id] = nil } }

    init(store: HistoryStore) {
        self.store = store
        let (contents, condition) = store.load()
        adopt(contents.playback, condition)
        store.onFailure { [weak self] message in Task { @MainActor in self?.error = "Your history and Up Next couldn’t be saved: \(message)" } }
        damage = NotificationCenter.default.publisher(for: AutomaticBackup.foundDamage).receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.sayDamaged() }
        }
    }
    @ObservationIgnored private var damage: AnyCancellable?
    @ObservationIgnored private var saidDamaged = false
    /// Once: the daily copy is tried again each time the app is come back to. A file that couldn't even be opened is said already.
    private func sayDamaged() {
        guard !saidDamaged, unreadableFile == nil else { return }
        saidDamaged = true
        error = "Your history has no daily backup: \(HistoryStore.damaged)"
    }

    /// Everything at once: at launch, and after a restore or a file that could be read after all.
    func adopt(_ replacement: PlaybackState, _ condition: HistoryStore.Condition = .init()) {
        state = replacement; saidDamaged = false
        error = condition.message; unreadableFile = condition.unsaved
        historyChanges += 1
        var watched = Set<String>(), resumable: [String] = [], fractions: [String: Float] = [:]
        for record in state.history {
            if state.isWatched(record.id) { watched.insert(record.id) }
            else if state.resumePosition(for: record.id) != nil { resumable.append(record.id); fractions[record.id] = fraction(record) }
        }
        watchedIDs = watched; resumableIDs = resumable; progress = fractions
        publishDismissed(); publishQueue()
    }

    /// Quantised to 1 % (`WatchProgress`), so a saved position that moves a few seconds leaves the cards alone.
    private func fraction(_ record: WatchRecord) -> Float? {
        WatchProgress.fraction(seconds: state.resumePosition(for: record.id), duration: record.video.duration, watched: false)
    }

    /// One video's record changed: only what hangs on it is worked out again, however long history is.
    private func recordChanged(_ id: String, reordered: Bool) {
        let record = state.record(for: id), watched = state.isWatched(id), resumable = !watched && state.resumePosition(for: id) != nil
        if watched != watchedIDs.contains(id) { if watched { watchedIDs.insert(id) } else { watchedIDs.remove(id) } }
        let place = resumableIDs.firstIndex(of: id)
        if let record, resumable {
            // In history's order, where the record now is.
            if place == nil || reordered {
                var ids = resumableIDs
                if let place { ids.remove(at: place) }
                let front = state.history.first?.id == id
                ids.insert(id, at: front ? 0 : ids.firstIndex { state.record(for: $0).map { $0.updatedAt <= record.updatedAt } ?? true } ?? ids.endIndex)
                if ids != resumableIDs { resumableIDs = ids }
            }
        } else if let place { resumableIDs.remove(at: place) }
        let fraction = resumable ? record.flatMap(fraction) : nil
        if progress[id] != fraction { progress[id] = fraction }
        if reordered { historyChanges += 1 }
        store.save(record.map { .watched($0) } ?? .forgotten(id: id))
    }

    private func publishQueue() {
        guard queue != state.queue else { return }
        queue = state.queue
        let ids = Set(queue.map(\.id))
        if queuedIDs != ids { queuedIDs = ids }
        onQueueChange?()
    }
    private func publishDismissed() {
        let dismissed = Set(state.dismissed)
        if dismissedIDs != dismissed { dismissedIDs = dismissed }
    }
    private func saveQueue() {
        guard queue != state.queue else { return }
        publishQueue()
        store.save(.queue(state.queue))
    }

    /// A failed or cancelled open must not discard a queued video.
    func confirmQueuedPlayback(id: String) {
        forgetRefusal(of: id)
        if state.takeQueuedVideo(id: id) != nil { saveQueue() }
    }

    /// One queue edit (`QueueEdit`); false when it changed nothing, with a message when that's a full queue.
    @discardableResult
    func apply(_ edit: QueueEdit) -> Bool { !apply([edit]).isEmpty }
    /// Several, shown and saved as one change. The edits that undo them, in their order; none when nothing changed.
    func apply(_ edits: [QueueEdit]) -> [QueueEdit] {
        var inverses: [QueueEdit] = []
        for edit in edits {
            if case .insert(let video, _) = edit { forgetRefusal(of: video.id) }   // asked for again
            let before = state.queue
            guard state.apply(edit) else {
                if case .insert(let video, _) = edit, !state.isQueued(video.id) { error = Self.full }
                continue
            }
            if let inverse = edit.inverse(before: before) { inverses.append(inverse) }
        }
        saveQueue()
        return inverses.reversed()
    }
    /// The queue becomes exactly these, in this order (a shuffle, a clear).
    func replaceQueue(_ videos: [FeedVideo]) { state.replaceQueue(with: videos); saveQueue() }

    func recordWatch(_ video: FeedVideo, seconds: Double, completed: Bool = false, settled: Bool = true) {
        guard !suppressActiveWatch || activeWatchID != video.id else { return }
        let first = state.history.first?.id == video.id
        state.recordWatch(video, seconds: seconds, completed: completed, settled: settled)
        // Refused (a position that can't be right, a video that isn't one): nothing to save.
        guard state.history.first?.id == video.id else { return }
        recordChanged(video.id, reordered: !first)
    }

    /// Passive pause/seek/quit saves must respect a removal made during this item.
    /// Opening another item starts a new watch session, including an explicit replay selection.
    func beginWatchSession(videoID: String?) { activeWatchID = videoID; suppressActiveWatch = false }

    func markWatched(_ video: FeedVideo) {
        if activeWatchID == video.id { suppressActiveWatch = false }
        let seconds = state.record(for: video.id)?.seconds ?? 0
        recordWatch(video, seconds: seconds, completed: true)
    }

    func markUnwatched(id: String) {
        guard isWatched(id) else { return }
        state.markUnwatched(id: id); recordChanged(id, reordered: false)
    }
    /// Back to what it was before a mark or a removal; a video with no record then leaves History again.
    func restoreWatch(_ record: WatchRecord?, id: String) {
        guard let record else { removeWatchRecord(id: id); return }
        // Playing still: its place is kept from here on again.
        if activeWatchID == id { suppressActiveWatch = false }
        state.restoreWatchRecord(record); recordChanged(id, reordered: true)
    }

    func isWatched(_ videoID: String) -> Bool { watchedIDs.contains(videoID) }
    func isQueued(_ videoID: String) -> Bool { queuedIDs.contains(videoID) }
    func isDismissed(_ videoID: String) -> Bool { dismissedIDs.contains(videoID) }
    /// Returns the newly dismissed IDs, for undo.
    @discardableResult
    func dismiss(_ videoIDs: [String]) -> [String] {
        let changed = state.dismiss(videoIDs)
        if !changed.isEmpty { publishDismissed(); store.save(.dismissed(changed)) }
        return changed
    }
    func undismiss(_ videoIDs: [String]) { state.undismiss(videoIDs); publishDismissed(); store.save(.undismissed(videoIDs)) }
    func resumePosition(for videoID: String) -> Double? { state.resumePosition(for: videoID) }
    func removeWatchRecord(id: String) {
        if activeWatchID == id { suppressActiveWatch = true }
        guard state.record(for: id) != nil else { return }
        state.removeWatchRecord(id: id); recordChanged(id, reordered: true)
    }

    /// Waits for every change to be in the file; called on quit and before sleep.
    func flush() { store.flush() }
}
