/// What the player is doing, as one snapshot of the facts its state is decided from: what AVPlayer says (an item, its status,
/// `timeControlStatus` and why it waits) and what the app knows (an open under way, a seek, a held frame, a failure shown).
/// The app builds one per `publish()`, with no clock reads; the phase and every predicate that crosses concerns come from it.
public struct PlayerFacts: Equatable, Sendable {
    /// Why AVPlayer waits to play (`reasonForWaitingToPlay`): a stall, a rate being judged, or anything else.
    public enum Waiting: Equatable, Sendable { case minimizeStalls, evaluatingRate, other }
    /// `timeControlStatus`, with the reason only while it waits.
    public enum AV: Equatable, Sendable { case paused, waiting(Waiting?), playing }

    /// An item is in the player; it's ready, or it failed (its status, or it stopped with an error).
    public var hasItem = false, itemReady = false, itemFailed = false
    /// An open is under way: resolving, preparing or installing the next stream.
    public var loading = false
    /// The item showed its first frame (or settled without a surface to show it on), and one was on screen.
    public var hasFirstFrame = false, hasDisplayFrame = false
    /// A seek is on its way.
    public var seeking = false
    /// The old picture is held while a switch's stream takes over; a switch of the same video is preparing.
    public var frameHeld = false, switching = false
    /// The video reached its end; a failure is on screen.
    public var ended = false, failed = false
    /// The person wants it playing (`PlaybackIntent`).
    public var wantsToPlay = false
    /// The item playing has no picture (Audio Only).
    public var audioOnlyInstalled = false
    public var av = AV.paused

    public init() {}
}

/// What the player shows it is doing, in one word. Each surface draws from this.
public enum PlayerPhase: Equatable, Sendable {
    case idle, resolving, preparing, buffering, playing, paused, ended, failed

    /// In this order. With no item: resolving while an open is under way, else failed or idle. With one: a failure, then the
    /// end, then a failed item being replaced, or no first frame yet while it should play, then waiting (or a seek on its way while it should play), then
    /// whether it plays.
    public static func derive(_ f: PlayerFacts) -> PlayerPhase {
        guard f.hasItem else { return f.loading ? .resolving : f.failed ? .failed : .idle }
        if f.failed { return .failed }
        if f.ended { return .ended }
        if f.itemFailed && f.loading { return .preparing }
        if !f.hasFirstFrame && f.wantsToPlay { return .preparing }
        if case .waiting = f.av { return .buffering }
        if f.seeking && f.wantsToPlay { return .buffering }
        return f.av == .playing ? .playing : .paused
    }

    /// Something is on its way: a resolve, a first frame, a buffer.
    public var isBusy: Bool { self == .resolving || self == .preparing || self == .buffering }

    /// Nothing new to see until the network answers: no picture yet, or a stall. A held frame (a switch) has its own sign.
    public func waitsForPicture(hasItem: Bool, frameHeld: Bool) -> Bool {
        isBusy && !hasItem || (self == .preparing || self == .buffering) && !frameHeld
    }
}

extension PlayerFacts {
    public var phase: PlayerPhase { .derive(self) }
    public var isBusy: Bool { phase.isBusy }
    /// Paused or ended on a picture that nothing is about to change.
    public var pictureCanRest: Bool {
        hasItem && itemReady && hasDisplayFrame && av == .paused && !seeking && !loading && !switching && !frameHeld && !audioOnlyInstalled
    }
    public var waitsForPicture: Bool { phase.waitsForPicture(hasItem: hasItem, frameHeld: frameHeld) }
    public var readyForStageHandoff: Bool {
        Self.readyForStageHandoff(hasDisplayFrame: hasDisplayFrame, seeking: seeking, loading: loading, audioOnlyInstalled: audioOnlyInstalled)
    }

    /// The picture on the stage can take over from the hero: a frame on screen where it'll stay (no seek or open moving it), and a picture at all.
    public static func readyForStageHandoff(hasDisplayFrame: Bool, seeking: Bool, loading: Bool, audioOnlyInstalled: Bool) -> Bool {
        hasDisplayFrame && !seeking && !loading && !audioOnlyInstalled
    }

    /// Wanting to play, stuck waiting on the network: a stall or a rate being judged, not a pause, an open, the end or a failure.
    public var stalledOnNetwork: Bool {
        guard wantsToPlay, !loading, !ended, !failed, !itemFailed, case .waiting(let reason) = av else { return false }
        return reason == .minimizeStalls || reason == .evaluatingRate
    }
}
