/// Where you've been and, after going back, where you were, as a browser keeps them. Back and Forward walk the two
/// stacks; going somewhere new drops what was ahead. Noting the place you're already at records nothing.
public struct NavigationHistory<Place: Equatable> {
    public private(set) var back: [Place] = []
    public private(set) var forward: [Place] = []
    public private(set) var current: Place
    public let limit: Int

    public init(at place: Place, limit: Int = 50) {
        current = place
        self.limit = limit
    }

    /// Arrived somewhere by your own choice: where you were goes on the back stack, the oldest beyond `limit` falls off.
    public mutating func note(_ place: Place) {
        guard place != current else { return }
        back.append(current)
        if back.count > limit { back.removeFirst(back.count - limit) }
        forward.removeAll()
        current = place
    }

    /// Where Back goes, now current; nil with nothing behind.
    public mutating func goBack() -> Place? {
        guard let previous = back.popLast() else { return nil }
        forward.append(current)
        current = previous
        return previous
    }

    /// Where Forward goes, now current; nil with nothing ahead.
    public mutating func goForward() -> Place? {
        guard let next = forward.popLast() else { return nil }
        back.append(current)
        current = next
        return next
    }

    /// Where a Back or Forward actually landed, recorded without becoming a step of its own.
    public mutating func settle(at place: Place) { current = place }
}
