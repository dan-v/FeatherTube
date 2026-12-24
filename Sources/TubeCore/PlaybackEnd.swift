/// What an item reaching its end does: AVPlayer's end notification, or a stall on its last frame that stands for one. Not an
/// end at all (a seek back from it on its way, playback not near it, an end already taken); a live stream's edge caught up
/// with; the A-B loop's wrap, when its section runs to the end; or the video's end, with what it uses up and what follows.
public enum PlaybackEnd: Equatable, Sendable {
    case ignore
    /// A live stream caught up with its edge: the item stops loading there, so playback goes back a little behind `edge`.
    case liveEdge(edge: Double)
    case wrapLoop
    case finish(Finish)

    /// The video's own end, or the end of one on its way out while the next opens (`loading`): that end uses up nothing,
    /// leaves the player to the open, and starts no queue.
    public struct Finish: Equatable, Sendable {
        /// Stop After This Video and Up Next's stop are used up.
        public var consumesStops: Bool
        /// Playback is paused there (after a stall on the last frame the player still has a rate).
        public var pauses: Bool
        /// The queue's next video follows (if there is one).
        public var continues: Bool
        public init(consumesStops: Bool, pauses: Bool, continues: Bool) {
            self.consumesStops = consumesStops; self.pauses = pauses; self.continues = continues
        }
    }

    /// What the end is decided from, read off the item and the model when it comes. `liveEdge` is the end of the seekable
    /// window, read only for a live item; `seekTarget` is where a seek on its way is going.
    public struct Facts: Equatable, Sendable {
        public var live: Bool, liveEdge: Double?, duration: Double, seekTarget: Double?
        public var ended: Bool, loading: Bool, wantsToPlay: Bool, loopEndsWithVideo: Bool
        public var continuesQueue: Bool, stopsAfterThisVideo: Bool, queueStopsHere: Bool
        public init(live: Bool = false, liveEdge: Double? = nil, duration: Double, seekTarget: Double? = nil, ended: Bool = false, loading: Bool = false,
                    wantsToPlay: Bool = false, loopEndsWithVideo: Bool = false, continuesQueue: Bool = false, stopsAfterThisVideo: Bool = false,
                    queueStopsHere: Bool = false) {
            self.live = live; self.liveEdge = liveEdge; self.duration = duration; self.seekTarget = seekTarget; self.ended = ended
            self.loading = loading; self.wantsToPlay = wantsToPlay; self.loopEndsWithVideo = loopEndsWithVideo
            self.continuesQueue = continuesQueue; self.stopsAfterThisVideo = stopsAfterThisVideo; self.queueStopsHere = queueStopsHere
        }
    }

    /// In this order: a live stream's edge (only playing, with nothing opening); a seek back from the end; playback not within
    /// half a second of it; an end already taken; the loop; the end. `time` (the item's) is read only past the seek's rule.
    public static func decide(_ f: Facts, time: @autoclosure () -> Double) -> PlaybackEnd {
        if f.live {
            guard f.wantsToPlay, !f.loading, let edge = f.liveEdge, edge.isFinite else { return .ignore }
            return .liveEdge(edge: edge)
        }
        if let target = f.seekTarget, target < f.duration - 0.5 { return .ignore }
        let time = time()
        if time.isFinite && f.duration.isFinite && time < f.duration - 0.5 { return .ignore }
        guard !f.ended else { return .ignore }
        if f.loopEndsWithVideo { return .wrapLoop }
        return .finish(Finish(consumesStops: !f.loading, pauses: !f.loading,
                              continues: f.wantsToPlay && f.continuesQueue && !f.loading && !f.stopsAfterThisVideo && !f.queueStopsHere))
    }

    /// At the end, for Play to start over from 0: within 0.05 s of a known duration.
    public static func isAtEnd(time: Double, duration: Double) -> Bool {
        time.isFinite && duration.isFinite && duration > 0 && time >= duration - 0.05
    }

    /// Tracks can end a few milliseconds apart (seen: video 7 ms short of the audio that sets the duration). AVPlayer then waits
    /// for the difference for good and never says it reached the end. No real stall leaves a quarter of a second or less to play.
    public static func stalledAtLastFrame(time: Double, duration: Double) -> Bool {
        time.isFinite && duration.isFinite && duration > 0 && time >= duration - 0.25
    }
}
