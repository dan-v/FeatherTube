import AppKit
import Observation

/// Controls leave after the pointer rests. One timer that re-checks a deadline: moving the pointer only
/// updates a number, it doesn't create work per movement.
@MainActor @Observable
final class ControlsAutoHide {
    private(set) var visible = true
    /// Paused: the controls stay.
    @ObservationIgnored var holdsOpen = false { didSet { if holdsOpen { show() } } }
    @ObservationIgnored var pointerOnControls = false { didSet { if !pointerOnControls { poke() } } }
    @ObservationIgnored var hidesCursor = false
    @ObservationIgnored private var deadline = 0.0
    @ObservationIgnored private var timer: DispatchWorkItem?
    /// How long they stay, in seconds, once the pointer rests on the video and once it has left.
    private let rests: Double, leaves: Double

    init(rests: Double = 2.5, leaves: Double = 0.6) { self.rests = rests; self.leaves = leaves }

    private func show() { if !visible { visible = true } }

    func poke() {
        show()
        deadline = ProcessInfo.processInfo.systemUptime + rests
        if timer == nil { schedule(rests) }
    }

    /// The pointer left the video: they go sooner. Gone already, they stay gone.
    func pointerLeft() {
        guard visible else { return }
        deadline = ProcessInfo.processInfo.systemUptime + leaves
        timer?.cancel()
        schedule(leaves)
    }

    private func schedule(_ delay: Double) {
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                let left = self.deadline - ProcessInfo.processInfo.systemUptime
                if left > 0.01 { self.schedule(left); return }
                guard !self.holdsOpen, !self.pointerOnControls else { return }
                self.visible = false
                if self.hidesCursor { NSCursor.setHiddenUntilMouseMoves(true) }
            }
        }
        timer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func stop() { timer?.cancel(); timer = nil }
}
