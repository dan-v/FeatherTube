import Foundation
import Observation
import TubeCore

/// Going on through Up Next: whether to, the two ways to stop after a video, and having the next one ready before this one ends.
/// That's the one start that can be predicted, so its stream is resolved shortly before, while it can still be used.
@MainActor @Observable final class QueueAhead {
    /// What it goes by, asked for at each `refresh`.
    struct Facts {
        /// The first in Up Next, unless nothing will follow what's playing: it has ended, or it's a file of no video's.
        var next: FeedVideo?
        /// The video playing.
        var videoID: String?
        /// How long that is, once its item is ready.
        var duration: Double?
        /// Read only when it matters: the player's clock can be slow to answer.
        var position: @MainActor () -> Double = { .nan }
    }
    @ObservationIgnored var facts: () -> Facts = { Facts() }
    /// Starts resolving a video. False when it can't now (a slow or metered network, Low Power Mode).
    @ObservationIgnored var prepare: (FeedVideo) -> Bool = { _ in false }
    @ObservationIgnored var cancel: (URL) -> Void = { PlaybackPrefetch.cancelQueueStarted($0) }
    @ObservationIgnored private var prepared: URL?
    @ObservationIgnored private let defaults: UserDefaults

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        continues = Self.saved(defaults)
    }
    private static func saved(_ defaults: UserDefaults) -> Bool { defaults.object(forKey: PreferenceKey.continuesQueue) as? Bool ?? true }
    /// A restore changed the setting underneath.
    func reload() { if continues != Self.saved(defaults) { continues = Self.saved(defaults) } }

    // MARK: Going on, or stopping

    /// The queue plays on by itself. Remembered.
    var continues: Bool { didSet { defaults.set(continues, forKey: PreferenceKey.continuesQueue); refresh() } }
    /// Playback ▸ Stop After This Video: whichever video is playing when it ends is the last, so opening another carries the wish over.
    /// Used up by that end, dropped by closing the video, never remembered. A loop never reaches an end, so it waits for the loop to go.
    var stopsAfterThis = false { didSet { if stopsAfterThis != oldValue { refresh() } } }
    /// Up Next ▸ Stop After This One: the queue plays on up to and including that video, then stops. Tied to the video, so
    /// reordering keeps it; used up when that video ends, gone when it leaves Up Next unplayed; never remembered.
    var stopsAfterID: String? { didSet { if stopsAfterID != oldValue { refresh() } } }

    /// This video is the one Up Next stops after.
    func stops(at videoID: String?) -> Bool { stopsAfterID != nil && stopsAfterID == videoID }

    /// A video's end uses up what stopped there.
    func ended(_ videoID: String?) {
        stopsAfterThis = false
        if stops(at: videoID) { stopsAfterID = nil }
    }

    /// Another video is in. Up Next's stop for one that's no longer coming (taken out, the queue cleared, left half-watched) goes, so
    /// it can't stop that video when it's played some other way weeks later.
    func opened(_ videoID: String?, isQueued: (String) -> Bool) {
        if let marked = stopsAfterID, marked != videoID, !isQueued(marked) { stopsAfterID = nil }
    }

    // MARK: Having the next one ready

    /// When to prepare the next video: 45 s before the end, or halfway through a short one.
    static func moment(in duration: Double) -> Double { max(duration / 2, duration - 45) }

    /// What's prepared is what comes next, whatever changed: Up Next, the place, or whether to go on. `atMoment`: the player says
    /// it's `moment`, whatever its clock reads.
    func refresh(atMoment: Bool = false) {
        let facts = facts()
        let next = continues && !stopsAfterThis && !stops(at: facts.videoID) ? facts.next : nil
        letGo(unless: next?.url)
        guard let next, next.url != prepared, let duration = facts.duration, duration.isFinite, duration > 0,
              atMoment || facts.position() >= Self.moment(in: duration) else { return }
        if prepare(next) { prepared = next.url }
    }

    /// Stops what was prepared, unless it's for `url`, which is opening.
    func letGo(unless url: URL? = nil) {
        guard let prepared, prepared != url else { return }
        cancel(prepared)
        self.prepared = nil
    }
}
