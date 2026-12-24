/// Everything the player has decided or been told, as one value: what's wanted, what's on its way, what's on screen and what went
/// wrong. Each thing that can happen to it is a method here, which says what the app has to do about it, if anything. What AVPlayer
/// says for itself (its item, whether it plays or waits) isn't kept: `PlayerFacts` puts the two together.
public struct PlayerState: Equatable, Sendable {
    /// A video is on the stage, or was asked for: not the player's empty first state.
    public private(set) var selected = false
    /// An open is under way: resolving, preparing or installing.
    public private(set) var loading = false
    public private(set) var intent = PlaybackIntent()
    public private(set) var seek = SeekState()
    public private(set) var source = SourceSwitch()
    /// The video reached its end.
    public private(set) var ended = false
    /// The item showed its first frame (or settled without a surface to show it on), and one was on screen.
    public private(set) var hasFirstFrame = false, hasDisplayFrame = false
    /// Why the stage has no picture to play, in the words it shows.
    public private(set) var failure: String?
    /// This watch is in the history.
    public private(set) var watchRecorded = false
    /// Paused by leaving the page, not by the person.
    public private(set) var pausedByLeaving = false
    /// The pause a failure made. It's the connection's return to undo while it's the last word: any command since stands instead.
    private var failurePause: UInt64?

    public init() {}

    public var wantsToPlay: Bool { intent.wantsPlayback }

    /// What a play or pause comes to.
    public enum Command: Equatable, Sendable {
        case none, play, pause
        /// Play, from the start: it was over.
        case restart
    }

    // MARK: Play and pause

    public mutating func play() { intent.request(true) }
    public mutating func pause() { intent.request(false) }

    /// Space, a click, the media keys. `atEnd`, here and below: the playhead's there. Asked only when it matters, since reading the
    /// player's clock right after a pause can take 10-20 ms.
    public mutating func toggle(atEnd: @autoclosure () -> Bool) -> Command {
        pausedByLeaving = false
        guard selected else { return .none }
        intent.request(!wantsToPlay)
        guard wantsToPlay else { return .pause }
        guard isOver(atEnd) else { return .play }
        ended = false
        return .restart
    }

    /// The player's rate was set by something outside the app. While a frame is held the app paused the outgoing stream itself.
    public mutating func rateSet(playing: Bool, atEnd: @autoclosure () -> Bool) -> Command {
        guard !source.holding, playing != wantsToPlay else { return .none }
        intent.request(playing)
        guard playing else { return .pause }
        guard isOver(atEnd) else { return .play }
        ended = false
        return .restart
    }

    /// At its end, whether or not the player has said so. With a seek on its way, the clock still shows where that began.
    private func isOver(_ atEnd: () -> Bool) -> Bool { ended || !seek.seeking && atEnd() }

    /// The page was left, with nowhere else for the picture.
    public mutating func leave() {
        intent.request(false)
        pausedByLeaving = true
    }

    /// Back on the page, or in the Floating Player. An open that has no item yet plays once it's in.
    public mutating func comeBack(hasItem: Bool, atEnd: @autoclosure () -> Bool) -> Command {
        guard pausedByLeaving else { return .none }
        pausedByLeaving = false
        guard hasItem || loading, !isOver(atEnd) else { return .none }
        intent.request(true)
        return .play
    }

    /// The Mac is going to sleep: paused, as a person would. What a failure had paused already stays so too, or it would start out loud
    /// once the Mac wakes where there's a connection.
    public mutating func sleep() -> Command {
        let playing = wantsToPlay
        intent.request(false)
        return playing ? .pause : .none
    }

    /// The network is back and the video is opened again: it plays if nothing but the failure stopped it, and where leaving the page
    /// wouldn't have paused it. `revision`: what an open tried again answers to. While that stands it's to play, though the player is paused
    /// at the end of the video before it, which the Floating Player keeps up. Returns what it answers to from now on.
    @discardableResult
    public mutating func retryAfterNetwork(away: Bool, answering revision: UInt64? = nil) -> UInt64? {
        guard wantsToPlay || intent.revision == failurePause || intent.revision == revision else { return revision }
        if away { leave(); return revision }
        return intent.request(true)
    }

    /// The person asked for it, wherever it's shown: leaving isn't why it's paused any more.
    public mutating func returned() { pausedByLeaving = false }

    // MARK: Choices

    public mutating func choose(quality: Int?) { source.wanted.quality = quality }
    public mutating func choose(audio: String?) { source.wanted.audio = audio }
    public mutating func choose(listening: Bool) { source.wanted.listening = listening }

    // MARK: Opening

    /// An open takes the player.
    public mutating func take(switching: Bool, newVideo: Bool) {
        source.open(switching: switching)
        guard newVideo else { return }
        pausedByLeaving = false   // the pause was the old video's
        source.newVideo()
    }

    /// The play or pause command an open answers to (`accept`); a recovery has none of its own.
    public mutating func request(_ revision: OpenPlan.Revision) -> UInt64? {
        switch revision {
        case .unchanged: nil
        case .selection(let keeping): intent.requestSelection(keepingCurrentPlayback: keeping)
        }
    }

    /// The stage says so, before anything resolves.
    public mutating func opening() { selected = true; loading = true; failure = nil }

    /// The open that was current got to its end, whichever it was.
    public mutating func openEnded() { loading = false }

    /// The stream is ready. A later play or pause wins over an open's own start.
    public mutating func accept(requestedAt revision: UInt64?) { if let revision { intent.acceptSelection(requestedAt: revision) } }
    public mutating func adopt(switching: Bool) { source.adopt(switching: switching) }
    public mutating func cover(_ captured: Bool) { source.cover(captured) }
    public mutating func install(listening: Bool) { source.install(listening: listening) }

    /// The item went in. `continuing`: the same watch, on another stream.
    public mutating func itemInstalled(continuing: Bool) {
        seek.itemInstalled()
        ended = false; hasFirstFrame = false; hasDisplayFrame = false; watchRecorded = continuing; failure = nil
    }

    /// A file on this Mac: nothing to resolve.
    public mutating func openedFile() {
        intent.request(true); source.installedFile()
        selected = true; loading = false
    }

    // MARK: Playing

    public mutating func seekBegan(to target: Double) -> SeekState.Ticket { ended = false; return seek.begin(target: target, command: intent.revision) }

    /// The player answered. False when something newer superseded that seek.
    public mutating func seekLanded(_ ticket: SeekState.Ticket, finished: Bool) -> Bool { seek.complete(ticket, finished: finished) }

    /// `displayable`: on screen, rather than an item that's ready with nothing to show it.
    public mutating func firstFrame(displayable: Bool) {
        if displayable { hasDisplayFrame = true }
        hasFirstFrame = true
    }

    /// True when that let a held frame go.
    public mutating func settle(itemFailed: Bool) -> Bool { source.settle(hasFirstFrame: hasFirstFrame, seeking: seek.seeking, itemFailed: itemFailed) }
    public mutating func dropHold() -> Bool { source.dropHold() }

    public mutating func recordWatch() { watchRecorded = true }

    public mutating func finished(pausing: Bool) {
        ended = true
        if pausing { intent.request(false) }
    }

    // MARK: Failing

    /// The item playing failed and nothing will replace it.
    public mutating func failed(_ message: String) { pauseForFailure(); failure = message }
    private mutating func pauseForFailure() { if wantsToPlay { failurePause = intent.request(false) } }

    /// An open failed, before anything is decided about it.
    public mutating func openFailed() { source.openFailed() }

    /// An open's failure is shown. With an item still in, only a notice, unless that's the one that failed (`stopsItem`).
    public mutating func showOpenFailure(_ message: String, _ shown: FailureRoute.Shown, hasItem: Bool) -> Command {
        if shown.rollsBack { source.rollBack() }
        if shown.stopsFailedItem { failed(message); return .pause }
        if hasItem && ended { pauseForFailure() }
        if !hasItem { failure = message }
        return .none
    }

    // MARK: Letting go

    public mutating func itemReleased() {
        source.released(); seek.itemReleased()
        ended = false; hasFirstFrame = false; hasDisplayFrame = false
    }

    public mutating func stopped() {
        intent.request(false); source.stopped()
        pausedByLeaving = false; loading = false; selected = false; failure = nil
    }
}

extension PlayerFacts {
    /// The player's own state, with nothing yet from AVPlayer.
    public init(_ state: PlayerState) {
        loading = state.loading; hasFirstFrame = state.hasFirstFrame; hasDisplayFrame = state.hasDisplayFrame
        seeking = state.seek.seeking; frameHeld = state.source.covered; switching = state.source.preparing
        ended = state.ended; failed = state.failure != nil; wantsToPlay = state.wantsToPlay; audioOnlyInstalled = state.source.installed.listening
    }
}
