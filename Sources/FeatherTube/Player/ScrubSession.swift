import Observation

/// One drag along a progress line, the same on every surface (the transport's scrubber, the Floating Player's line, the mini
/// picture's strip): where the drag is, and the seek it let go on until that lands. Times are on the timeline the scrubbers show
/// (`seekOnTimeline`).
@MainActor @Observable
final class ScrubSession {
    @ObservationIgnored private let model: PlayerModel
    /// Where the drag is, while there is one.
    private(set) var draft: Double?
    /// A seek let go on and not landed yet: the line stays there rather than going back to the old time.
    private(set) var pending: Double?
    @ObservationIgnored private var ticket = 0

    init(model: PlayerModel) { self.model = model }

    var dragging: Bool { draft != nil }
    /// What a line should show instead of the playhead: the drag, the seek on its way, or a two-finger swipe's target.
    var override: Double? { draft ?? pending ?? model.gestureScrub?.target }

    /// The drag is at `seconds`. The first call begins it.
    func move(to seconds: Double) {
        if draft != seconds { draft = seconds }
    }

    /// The drag is over, with or without a seek to follow (`commit`).
    func release() {
        if draft != nil { draft = nil }
    }

    /// Seeks to `target` unless it's where playback already is (`position`, within 0.04 s) or where a seek is already going.
    /// `landed` runs once the seek is in, unless another seek or a `reset` came first.
    func commit(_ target: Double, from position: Double, landed: (() -> Void)? = nil) {
        guard pending != target, pending != nil || abs(position - target) > 0.04 else { return }
        ticket &+= 1
        let mine = ticket
        pending = target
        model.seekOnTimeline(target) { [weak self] _ in
            guard let self, self.ticket == mine else { return }
            self.pending = nil
            landed?()
        }
    }

    /// Let go at `target` (nil: nowhere to seek, the line went inert under it).
    func end(at target: Double?, from position: Double, landed: (() -> Void)? = nil) {
        release()
        if let target { commit(target, from: position, landed: landed) }
    }

    /// Another video, or the line went away: nothing carries over, and a seek still on its way no longer moves the line.
    func reset() {
        ticket &+= 1
        if pending != nil { pending = nil }
        if draft != nil { release() }
    }
}
