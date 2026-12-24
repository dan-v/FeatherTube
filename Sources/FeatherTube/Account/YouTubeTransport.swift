import Foundation
import Synchronization
import TubeCore

/// Sends one request to YouTube and gives back a successful answer's body.
protocol Transport: Sendable {
    func data(for request: URLRequest) async throws -> Data
    /// Stops what's still out. Nothing is sent through it afterwards.
    @MainActor func cancel()
}

/// YouTube answered with an error status.
struct HTTPFailure: LocalizedError {
    let status: Int
    var errorDescription: String? { "YouTube couldn’t do that just now. Try again in a moment." }
}

/// The network, for requests that may carry the session's cookies: only to YouTube's own hosts, and never on to another by a
/// redirect. It keeps its connections, so a request after the first needs no new handshake.
final class YouTubeTransport: Transport {
    private let session: URLSession
    private let pacer: RequestPacer
    private let closed = Mutex(false)

    /// `protocols`: a test's, in the network's place.
    init(protocols: [AnyClass] = [], pacer: RequestPacer = .youTube) {
        self.pacer = pacer
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 15
        if !protocols.isEmpty { config.protocolClasses = protocols }
        session = URLSession(configuration: config, delegate: StaysOnYouTube(), delegateQueue: nil)
    }

    /// Only once no request is left: an invalidated session answers one that asks for a task with an exception, which ends the app.
    deinit { session.invalidateAndCancel() }

    nonisolated func cancel() {
        closed.withLock { $0 = true }
        session.getAllTasks { $0.forEach { $0.cancel() } }
    }

    func data(for request: URLRequest) async throws -> Data {
        guard request.url?.scheme == "https", ["www.youtube.com", "youtube.com", "s.youtube.com"].contains(request.url?.host ?? "") else {
            throw AppFailure(message: "YouTube couldn’t do that just now. Try again in a moment.")
        }
        // Through the one YouTube pacer, which a 429 here pauses for background work.
        let (data, response) = try await pacer.run {
            // Its turn can come minutes after it was asked for, and the account may be another's by then.
            if closed.withLock({ $0 }) { throw CancellationError() }
            let answer = try await session.data(for: request)
            if (answer.1 as? HTTPURLResponse).map({ RequestPacer.isThrottle(status: $0.statusCode) }) == true { await pacer.throttled() }
            return answer
        }
        guard let response = response as? HTTPURLResponse else { throw AppFailure(message: "YouTube returned an unreadable response.") }
        guard (200..<300).contains(response.statusCode) else { throw HTTPFailure(status: response.statusCode) }
        guard data.count < 8_000_000 else { throw AppFailure(message: "YouTube could not complete this account request.") }
        return data
    }

    private final class StaysOnYouTube: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" && request.url?.host == "www.youtube.com" ? request : nil)
        }
    }
}
