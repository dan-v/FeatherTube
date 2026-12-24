import Foundation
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

    /// `protocols`: a test's, in the network's place.
    init(protocols: [AnyClass] = []) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 15
        if !protocols.isEmpty { config.protocolClasses = protocols }
        session = URLSession(configuration: config, delegate: StaysOnYouTube(), delegateQueue: nil)
    }

    nonisolated func cancel() { session.invalidateAndCancel() }

    func data(for request: URLRequest) async throws -> Data {
        guard request.url?.scheme == "https", ["www.youtube.com", "youtube.com", "s.youtube.com"].contains(request.url?.host ?? "") else {
            throw AppFailure(message: "YouTube couldn’t do that just now. Try again in a moment.")
        }
        // Through the one YouTube pacer, which a 429 here pauses for background work.
        let (data, response) = try await RequestPacer.youTube.data(session, for: request)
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
