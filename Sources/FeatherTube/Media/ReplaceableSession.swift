import Foundation
import Synchronization

/// A network session that another takes the place of once a request has timed out on it. A connection can go dead without a word (a
/// router forgot it), and over HTTP/2 a session holds on to one like that, whatever times out on it (measured).
final class ReplaceableSession: Sendable {
    /// Ends with the last request on it, never sooner: a session that has ended answers whoever asks it for a task with an exception,
    /// and that ends the app.
    private final class Held: Sendable {
        let session: URLSession
        init(_ session: URLSession) { self.session = session }
        deinit { session.invalidateAndCancel() }
    }
    let configuration: URLSessionConfiguration
    private let listener: (any URLSessionDelegate)?
    private let current: Mutex<Held>

    init(_ configuration: URLSessionConfiguration, delegate: (any URLSessionDelegate)? = nil) {
        self.configuration = configuration; listener = delegate
        current = Mutex(Held(URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)))
    }

    /// `telling`: whether this one's timing out says anything about the connection the others use.
    func data(for request: URLRequest, telling: Bool = true) async throws -> (Data, URLResponse) {
        let held = current.withLock { $0 }
        defer { withExtendedLifetime(held) {} }
        do { return try await held.session.data(for: request) } catch let error as URLError where error.code == .timedOut && telling {
            current.withLock { if $0 === held { $0 = Held(URLSession(configuration: configuration, delegate: listener, delegateQueue: nil)) } }
            throw error
        }
    }

    /// Stops what's out on the one in use.
    func cancel() {
        let held = current.withLock { $0 }
        held.session.getAllTasks { tasks in withExtendedLifetime(held) { tasks.forEach { $0.cancel() } } }
    }
}
