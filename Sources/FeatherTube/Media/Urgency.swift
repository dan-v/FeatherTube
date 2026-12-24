import Foundation

/// Whether someone waits on a resolve now: raised at a click (`Resolver.qualityOfService`), or when a click joins look-ahead's or
/// a hover's resolve (`PlaybackPrefetch.join`). Never lowered. Read live by `PlayerSource`, so a resolve that's waited on
/// partway stops waiting for what a click wouldn't wait for.
final class Urgency: @unchecked Sendable {
    private let lock = NSLock()
    private var raised: Bool
    init(_ raised: Bool = false) { self.raised = raised }
    var isRaised: Bool { lock.withLock { raised } }
    func raise() { lock.withLock { raised = true } }
}

/// A continuation resumed at most once, from whichever of several racers gets there first (`Solver.solve`, `PlayerSource`'s
/// waits). Later resumes are ignored.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    /// False when another racer already resumed it; `first` runs only for the one that resumes, just before it does.
    @discardableResult
    func resume(with result: Result<T, Error>, first: () -> Void = {}) -> Bool {
        guard let continuation = lock.withLock({ () -> CheckedContinuation<T, Error>? in defer { self.continuation = nil }; return self.continuation }) else { return false }
        // Only the winner gets here: what it must do before the waiter goes on (`first`), then the resume.
        first()
        continuation.resume(with: result)
        return true
    }
    var resumed: Bool { lock.withLock { continuation == nil } }
}
