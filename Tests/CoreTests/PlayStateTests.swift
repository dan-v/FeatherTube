import Testing
import TubeCore

@Suite struct PlayStateTests {
    /// The play disc's one table (`PlayState`): which state the facts make, in their order, and what each says and does.
    @Test func playState() {
        // A failure first, then a video still opening, then one that finished, then whether it's meant to play.
        #expect(PlayState(failed: true, retryable: false, opening: true, ended: true, wantsToPlay: true) == .failed(retryable: false))
        #expect(PlayState(failed: true, retryable: true, opening: false, ended: false, wantsToPlay: false) == .failed(retryable: true))
        #expect(PlayState(failed: false, retryable: true, opening: true, ended: true, wantsToPlay: false) == .opening)
        #expect(PlayState(failed: false, retryable: true, opening: false, ended: true, wantsToPlay: true) == .ended)
        #expect(PlayState(failed: false, retryable: true, opening: false, ended: false, wantsToPlay: true) == .playing)
        #expect(PlayState(failed: false, retryable: true, opening: false, ended: false, wantsToPlay: false) == .paused)
        let table: [(PlayState, String?, String, PlayState.Press)] = [
            (.playing, "pause.fill", "Pause", .toggle),
            (.paused, "play.fill", "Play", .toggle),
            (.opening, nil, "Play", .toggle),
            (.ended, "arrow.counterclockwise", "Replay", .toggle),
            (.failed(retryable: true), "arrow.clockwise", "Try again", .retry),
            // Nothing to press: trying again won't change a removed or private video's answer.
            (.failed(retryable: false), "arrow.clockwise", "Try again", .none),
        ]
        for (state, symbol, label, press) in table {
            #expect(state.symbol == symbol && state.label == label && state.press == press, "PlayState \(state): \(String(describing: state.symbol)) \(state.label) \(state.press)")
        }
    }
}
