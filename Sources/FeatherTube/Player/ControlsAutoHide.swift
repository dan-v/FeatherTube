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

    private func show() { if !visible { visible = true } }

    func poke(after delay: Double = 2.5) {
        show()
        deadline = ProcessInfo.processInfo.systemUptime + delay
        if timer == nil { schedule(delay) }
    }

    /// The pointer left the video: go sooner.
    func pointerLeft() { poke(after: 0.6); reschedule() }

    private func reschedule() { timer?.cancel(); timer = nil; schedule(max(0, deadline - ProcessInfo.processInfo.systemUptime)) }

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
