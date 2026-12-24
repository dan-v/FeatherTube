import Foundation

/// When each video last resolved afresh after a failure. Once within a window, so a stream that can't play doesn't loop; again
/// after it, since a long video can outlive a signed URL and also lose the network. Keyed by the video's URL.
public struct RecoveryLedger: Equatable, Sendable {
    private var last: [String: Date] = [:]

    public init() {}

    /// No recovery of this video within the window.
    public func canClaim(_ key: String, now: Date, window: TimeInterval) -> Bool {
        guard let last = last[key] else { return true }
        return now.timeIntervalSince(last) >= window
    }

    /// A recovery of this video starts now (or a reused stream was resolved afresh, which counts as one).
    public mutating func note(_ key: String, now: Date) { last[key] = now }

    /// Claims the recovery if the window allows it: true, and noted, or false and nothing changes.
    public mutating func claim(_ key: String, now: Date, window: TimeInterval) -> Bool {
        guard canClaim(key, now: now, window: window) else { return false }
        note(key, now: now)
        return true
    }

    /// How long a wait for the network lets the connection settle before it retries: `settle`, or longer if the last recovery
    /// is so recent that a claim would be refused until the window has passed (`NetworkPathChanges.retryDelay`).
    public func retryDelay(_ key: String, now: Date, window: TimeInterval, settle: TimeInterval) -> TimeInterval {
        NetworkPathChanges.retryDelay(sinceLastRecovery: last[key].map { now.timeIntervalSince($0) }, window: window, settle: settle)
    }

    /// Another video: nothing of the last one's recoveries applies.
    public mutating func reset() { last.removeAll() }
}

/// What a failure or a stall is waiting on: nothing, a stall's few seconds of patience (AVPlayer usually carries on by itself
/// when the connection comes back), or listening for the network, for a failure or for a stall that lasted. One value, so a
/// stall's listening can't outlive what it was for.
public enum RecoveryWait: Equatable, Sendable {
    case none
    case stallPatience
    case listening(stall: Bool)

    /// Whether playback is stalled on the network, re-checked: a stall that ended lets go of its patience and its listening (a
    /// failure's listening stays); a new one on a stream starts the patience, unless something already waits.
    public func stallChanged(stalled: Bool, streaming: Bool) -> RecoveryWait {
        guard stalled else { return self == .stallPatience || self == .listening(stall: true) ? .none : self }
        return self == .none && streaming ? .stallPatience : self
    }

    /// The patience ran out: still stalled, it listens for the network; otherwise nothing waits.
    public func patienceEnded(stillStalled: Bool) -> RecoveryWait {
        guard self == .stallPatience else { return self }
        return stillStalled ? .listening(stall: true) : .none
    }
}

/// Where a failure goes, decided from facts read before anything is done about it: retried with H.264, resolved afresh (the
/// recovery the ledger allows once per window), waiting for the network first, or shown. The app claims the recovery only on
/// `.reresolve`, so a route that doesn't take it leaves the window as it was.
public enum FailureRoute: Equatable, Sendable {
    /// An AV1 stream that couldn't be decoded: this video plays H.264 from now on.
    case retryWithoutAV1
    /// The connection failed, with nothing else playing: ask how the network is before spending the recovery on a resolve that would
    /// fail. Up, it's tried once more at once, with nothing said; down, this is shown, and it's tried when the network is back.
    case waitForNetwork(Shown)
    case reresolve
    case show(Shown)

    /// What showing an open's failure does besides saying it.
    public struct Shown: Equatable, Sendable {
        /// A switch's menus go back to what's playing.
        public var rollsBack = false
        /// Another video's click failed while this one plays on (the Floating Player): it has its selection back.
        public var restoresKept = false
        /// The failed item is still in and reports ready and waiting: paused, or it would be a spinner for good.
        public var stopsFailedItem = false
        /// YouTube won't play the queue's next video: it goes on to the one after.
        public var goesOn = false
        public init(rollsBack: Bool = false, restoresKept: Bool = false, stopsFailedItem: Bool = false, goesOn: Bool = false) {
            self.rollsBack = rollsBack; self.restoresKept = restoresKept; self.stopsFailedItem = stopsFailedItem; self.goesOn = goesOn
        }
    }

    /// An open that failed: resolving, preparing, or the AV1 decoder refusing what resolved.
    public struct OpenFailure: Equatable, Sendable {
        /// The decoder refused the stream; `av1Retryable`: it was AV1, and this video hasn't fallen back before.
        public var decoding = false, av1Retryable = false
        /// The error says the connection failed.
        public var connectionFailure = false
        /// YouTube won't play this one, whatever is tried (`FailureMessage.Kind.videoSpecific`).
        public var refused = false
        /// The stream had resolved (its codec is known) before the failure.
        public var resolved = false
        /// The open was a switch of the video playing.
        public var switching = false
        /// The click was on another video while the kept one plays on, and its selection was kept (`keptSelection`).
        public var keptSelectionPlaysOn = false
        /// An item is in the player; it is the one that failed (`failedItem`); it reached its end.
        public var hasItem = false, itemIsFailed = false, ended = false
        public var wantsToPlay = false
        /// The open was the queue's next video (`OpenTrigger.queue`).
        public var queue = false
        /// Play or pause was asked for since.
        public var superseded = false
        public init() {}

        /// The queue was moving on from a video that's over.
        private var movingOn: Bool { queue && ended }
        /// Should it not connect, the network is asked about and it's tried again: playback was wanted (or the queue was moving on), with
        /// nothing else playing. Otherwise this is its only try.
        public var waitsForNetwork: Bool { (wantsToPlay || movingOn) && (!hasItem || itemIsFailed || movingOn) }
    }

    /// In this order: AV1's fallback; a resolved stream that failed for any reason but the connection, resolved
    /// afresh if the window allows (`claimable`, read only then); a wait for the network when it couldn't connect
    /// (`OpenFailure.waitsForNetwork`); otherwise shown.
    public static func open(_ f: OpenFailure, claimable: @autoclosure () -> Bool) -> FailureRoute {
        if f.decoding && f.av1Retryable { return .retryWithoutAV1 }
        let unreachable = !f.decoding && f.connectionFailure
        if !f.decoding && !unreachable && f.resolved && claimable() { return .reresolve }
        let shown = Shown(rollsBack: f.switching, restoresKept: f.keptSelectionPlaysOn, stopsFailedItem: f.hasItem && f.itemIsFailed,
                          goesOn: f.queue && f.refused && !f.superseded)
        return unreachable && f.waitsForNetwork ? .waitForNetwork(shown) : .show(shown)
    }

    /// The playing item failed (a stream, not a file). In this order: AV1's fallback; a lost connection while playback was wanted
    /// (`lostConnection`, read only then); a resolve afresh if the window allows (`claimable`, read only then); shown.
    public static func item(decoding: Bool, av1Retryable: Bool, wantsToPlay: Bool, lostConnection: @autoclosure () -> Bool,
                            claimable: @autoclosure () -> Bool) -> FailureRoute {
        if decoding && av1Retryable { return .retryWithoutAV1 }
        if !decoding && wantsToPlay && lostConnection() { return .waitForNetwork(Shown()) }
        if !decoding && claimable() { return .reresolve }
        return .show(Shown())
    }
}
