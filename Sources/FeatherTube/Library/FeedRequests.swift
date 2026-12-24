import Foundation
import TubeCore

/// The library's one foreground page request at a time. Starting one cancels the last, and cancelling never waits for a
/// departed helper's cleanup: an answer, failure or partial from a request that's no longer current never reaches the page.
/// Not observable; the library shows what's running through the page's own status.
@MainActor
final class FeedRequests {
    struct Active {
        let id: UUID
        let page: String
        let message: String
        let resolver: any FeedResolving
        var task: Task<Void, Never>?
    }
    private(set) var active: Active?
    /// Pages (and "channels", the subscription read) that failed lately wait before trying on their own again.
    var backoff = RetryBackoff()
    let makeResolver: @MainActor () -> any FeedResolving
    /// Told as a request starts (its page and message) and as the current one ends, by finishing or being cancelled.
    var started: (_ page: String, _ message: String) -> Void = { _, _ in }
    var ended: (_ page: String) -> Void = { _ in }

    init(makeResolver: @escaping @MainActor () -> any FeedResolving) { self.makeResolver = makeResolver }

    var page: String? { active?.page }
    func isCurrent(_ id: UUID) -> Bool { active?.id == id }

    /// `load` with a fresh resolver as `page`'s request. `done` hears how it went only while it's still the current request,
    /// and is what ends it (`finish`), so it can apply the answer first.
    func start<Value>(page: String, message: String, load: @escaping @MainActor (any FeedResolving, UUID) async throws -> Value,
                      done: @escaping @MainActor (Result<Value, any Error>) -> Void) {
        cancel()
        let id = UUID(), resolver = makeResolver()
        active = Active(id: id, page: page, message: message, resolver: resolver)
        started(page, message)
        active?.task = Task { [weak self] in
            let result: Result<Value, any Error>
            do {
                try Task.checkCancellation()
                result = .success(try await load(resolver, id))
            } catch { result = .failure(error) }
            guard !Task.isCancelled, let self, self.active?.id == id else { return }
            done(result)
        }
    }

    /// The current request is over; its answer, if any, is applied.
    func finish() {
        guard let finished = active else { return }
        active = nil
        ended(finished.page)
    }

    func cancel() {
        guard let previous = active else { return }
        active = nil
        ended(previous.page)
        previous.task?.cancel()
        previous.resolver.cancel()
    }
}
