/// What a video's play disc says and does, from what playback is doing: the one table every surface draws from (`PlayerControls`
/// in the app decides which of these states a surface shows; the window's transport, for one, has no opening or finished disc).
public enum PlayState: Equatable, Sendable {
    case playing, paused, opening, ended
    /// Playback failed; `retryable` when trying again might help (`FailureMessage.Kind.retryable`).
    case failed(retryable: Bool)

    /// In this order: a failure, then a video still opening, then one that finished, then whether it's meant to play.
    public init(failed: Bool, retryable: Bool, opening: Bool, ended: Bool, wantsToPlay: Bool) {
        if failed { self = .failed(retryable: retryable) }
        else if opening { self = .opening }
        else if ended { self = .ended }
        else { self = wantsToPlay ? .playing : .paused }
    }

    /// What pressing the disc does.
    public enum Press: Equatable, Sendable {
        /// Play or pause (`togglePlayback`); finished, it plays again from the start.
        case toggle
        /// Open the video again.
        case retry
        /// Nothing can: the failure says what will help.
        case none
    }

    public var press: Press {
        switch self {
        case .playing, .paused, .opening, .ended: .toggle
        case .failed(let retryable): retryable ? .retry : .none
        }
    }

    /// The SF Symbol on the disc; nil while opening, which shows a spinner.
    public var symbol: String? {
        switch self {
        case .playing: "pause.fill"
        case .paused: "play.fill"
        case .opening: nil
        case .ended: "arrow.counterclockwise"
        case .failed: "arrow.clockwise"
        }
    }

    /// What pressing it does, for VoiceOver and the tooltip.
    public var label: String {
        switch self {
        case .playing: "Pause"
        case .paused, .opening: "Play"
        case .ended: "Replay"
        case .failed: "Try again"
        }
    }
}
