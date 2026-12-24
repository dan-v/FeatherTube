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

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let held = current.withLock { $0 }
        defer { withExtendedLifetime(held) {} }
        do { return try await held.session.data(for: request) } catch let error as URLError where error.code == .timedOut {
            current.withLock { if $0 === held { $0 = Held(URLSession(configuration: configuration, delegate: listener, delegateQueue: nil)) } }
            throw error
        }
    }

    /// The head of an answer: its body isn't read, however long it is. It's asked of a media file, whose host is hardly ever the
    /// last one's, so its silence says nothing about the connection the others use.
    func head(of request: URLRequest) async throws -> URLResponse {
        let held = current.withLock { $0 }
        defer { withExtendedLifetime(held) {} }
        let (body, response) = try await held.session.bytes(for: request)
        body.task.cancel()
        return response
    }

    /// Stops what's out on the one in use.
    func cancel() {
        let held = current.withLock { $0 }
        held.session.getAllTasks { tasks in withExtendedLifetime(held) { tasks.forEach { $0.cancel() } } }
    }
}
