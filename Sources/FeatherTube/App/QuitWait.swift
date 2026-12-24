import Foundation

/// Quitting waits here for what YouTube still has to be told: a moment, never longer than the limit, and not at all when there's nothing.
@MainActor final class QuitWait {
    private let limit: Duration
    private var timer: Timer?
    init(limit: Duration = .seconds(2)) { self.limit = limit }

    /// False when nothing is on its way. Otherwise `done` is called once: when nothing is any more, or when the time is up. Asked again
    /// meanwhile (⌘Q twice, or as the last window closes), it's the same wait; asked after it, there's none.
    func begin(while onItsWay: @escaping @MainActor () -> Bool, done: @escaping @MainActor () -> Void) -> Bool {
        if let timer { return timer.isValid }
        guard onItsWay() else { return false }
        let end = ContinuousClock.now + limit
        // A timer rather than a task: AppKit waits for its answer in a run loop of its own, and if a task or a block of the main queue
        // asked the app to quit, no other gets its turn until that's over.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard !onItsWay() || end <= .now else { return }
                self?.timer?.invalidate()
                done()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return true
    }
}
