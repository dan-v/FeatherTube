import AppKit
import Observation
import TubeCore

/// Back and Forward from the hand: a mouse's side buttons, and two fingers sideways when System Settings' "Swipe between
/// pages" is on. Only in the main window, and not while a sheet is up over it.
@MainActor @Observable
final class NavigationGestures {
    /// Which ways a swipe could go now; nil while something has the gesture to itself (full screen, ⌘K).
    @ObservationIgnored var ways: () -> (back: Bool, forward: Bool)? = { nil }
    @ObservationIgnored var goBack: () -> Void = {}
    @ObservationIgnored var goForward: () -> Void = {}
    /// How far a swipe is toward Back (positive) or Forward (negative), for `SwipeIndicator`; 0 with none.
    private(set) var progress = 0.0
    @ObservationIgnored private var swipe = SwipeNavigation()
    @ObservationIgnored private var monitors: [Any?] = []

    func install() {
        guard monitors.isEmpty else { return }
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
            guard let self, MainWindow.isMain(event.window), event.window?.attachedSheet == nil, [3, 4].contains(event.buttonNumber) else { return event }
            if event.buttonNumber == 3 { self.goBack() } else { self.goForward() }
            return nil
        })
        // Only watched: the events still reach the page, which doesn't scroll sideways.
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.track(event)
            return event
        })
        // A swipe whose end goes to another app (⌘-Tab with the fingers down) never reaches the monitor: its indicator goes too.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ignore() }
        }
    }

    private func ignore() {
        swipe.ignoreThisGesture()
        show(0)
    }
    private func show(_ value: Double) { if progress != value { progress = value } }

    /// `window` is the event's own; the checks pass one, since a made-up event can't name an offscreen window.
    func track(_ event: NSEvent, in window: NSWindow? = nil) {
        let phase: SwipeNavigation.Phase? = switch event.phase {
        case .began: .began
        case .changed: .changed
        case .ended: .ended
        case .cancelled: .cancelled
        default: nil
        }
        guard let phase, event.momentumPhase.isEmpty else { return }
        guard NSEvent.isSwipeTrackingFromScrollEventsEnabled, let window = window ?? event.window, MainWindow.isMain(window),
              window.attachedSheet == nil, let ways = ways() else { ignore(); return }
        // In the fingers' own direction, as the player reads them (`PlayerKeyboard.scroll`).
        let device = event.isDirectionInvertedFromDevice ? -1.0 : 1.0
        let outcome = swipe.handle(phase: phase, precise: event.hasPreciseScrollingDeltas, dx: -Double(event.scrollingDeltaX) * device,
                                   dy: Double(event.scrollingDeltaY) * device, canGoBack: ways.back, canGoForward: ways.forward)
        if phase == .began, !Self.mayStart(in: window, at: event.locationInWindow) { swipe.ignoreThisGesture() }
        show(swipe.progress(canGoBack: ways.back, canGoForward: ways.forward))
        switch outcome {
        case .back: goBack()
        case .forward: goForward()
        case nil: break
        }
    }

    /// Not over the picture (its sideways swipe scrubs) or anything that scrolls sideways itself.
    private static func mayStart(in window: NSWindow, at point: NSPoint) -> Bool {
        guard let content = window.contentView, var view = content.hitTest(content.convert(point, from: nil)) else { return true }
        while true {
            if view is PlayerContainer { return false }
            if let scroll = view as? NSScrollView, let document = scroll.documentView,
               document.frame.width > scroll.contentView.bounds.width + 1 { return false }
            guard let parent = view.superview else { return true }
            view = parent
        }
    }
}
