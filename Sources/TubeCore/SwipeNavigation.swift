import Foundation

/// Back and Forward from a two-finger swipe over the pages, as Safari and Finder have it: fingers to the right go back,
/// to the left forward. Decided once per gesture from its first clear movement, like `TrackpadGesture` over the picture:
/// mostly sideways is a swipe, anything else is left to the page for the rest of the gesture. It goes on lifting, once the
/// fingers have travelled `distance`; short of that it springs back. The glide after lifting never counts.
///
/// Deltas are in the fingers' own direction: `dx` positive to the right, whatever the scrolling direction setting.
public struct SwipeNavigation: Sendable {
    public enum Phase: Sendable { case began, changed, ended, cancelled }
    public enum Outcome: Sendable, Equatable { case back, forward }

    /// Points of sideways travel that commit the move.
    public static let distance = 120.0
    /// Travel before the gesture is decided, so resting fingers never start one.
    static let intent = 6.0

    public private(set) var travel = 0.0
    private var pendingX = 0.0, pendingY = 0.0
    private var state = State.idle
    private enum State { case idle, deciding, swiping, ignored }

    public init() {}

    /// How far along the swipe is, -1...1: positive toward Back, negative toward Forward; 0 when there's no swipe, or none
    /// that way. Its magnitude reaching 1 means lifting now moves.
    public func progress(canGoBack: Bool, canGoForward: Bool) -> Double {
        guard state == .swiping else { return 0 }
        let value = max(-1, min(1, travel / Self.distance))
        return value > 0 ? (canGoBack ? value : 0) : (canGoForward ? value : 0)
    }

    /// One scroll event of a gesture. Returns the move when the fingers lift past `distance`; nil otherwise. `momentum`
    /// events (the glide) and imprecise ones (a mouse wheel) are never part of a swipe.
    public mutating func handle(phase: Phase, momentum: Bool = false, precise: Bool = true, dx: Double, dy: Double,
                                canGoBack: Bool, canGoForward: Bool) -> Outcome? {
        guard !momentum, precise else { return nil }
        switch phase {
        case .began:
            state = .deciding; travel = 0; pendingX = 0; pendingY = 0
            take(dx: dx, dy: dy)
            return nil
        case .changed:
            take(dx: dx, dy: dy)
            return nil
        case .cancelled:
            state = .idle; travel = 0
            return nil
        case .ended:
            defer { state = .idle; travel = 0 }
            guard state == .swiping, abs(travel) >= Self.distance else { return nil }
            if travel > 0 { return canGoBack ? .back : nil }
            return canGoForward ? .forward : nil
        }
    }

    /// Lets a gesture that began somewhere a swipe mustn't start (over the picture, a sideways list) be left alone.
    public mutating func ignoreThisGesture() { state = .ignored; travel = 0 }

    private mutating func take(dx: Double, dy: Double) {
        switch state {
        case .idle, .ignored: return
        case .swiping: travel += dx
        case .deciding:
            pendingX += dx; pendingY += dy
            let x = abs(pendingX), y = abs(pendingY)
            guard x + y >= Self.intent else { return }
            if x > y * 2 { state = .swiping; travel = pendingX } else { state = .ignored }
        }
    }
}
