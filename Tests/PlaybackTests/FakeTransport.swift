import Foundation
import TubeCore
@testable import FeatherTube

typealias JSON = [String: Any]

/// YouTube, as the account's requests reach it: every request is kept, and answered by the test.
@MainActor final class FakeTransport: Transport {
    private(set) var sent: [URLRequest] = []
    private(set) var cancelled = 0
    /// The home page every account request starts from.
    var home: JSON = ["LOGGED_IN": true, "INNERTUBE_API_KEY": "made-up-key", "SESSION_INDEX": 2,
                      "INNERTUBE_CONTEXT": ["client": ["clientName": "WEB", "clientVersion": "2.fake"]]]
    /// What the API answers, given what was asked: the path after `youtubei/v1/`, and the body.
    var answer: (_ path: String, _ body: JSON) throws -> JSON = { _, _ in [:] }
    /// Runs before each answer, with the request counted.
    var beforeAnswer: (URLRequest) async throws -> Void = { _ in }

    func data(for request: URLRequest) async throws -> Data {
        sent.append(request)
        try await beforeAnswer(request)
        if request.isHomePage {
            return Data("<script>ytcfg.set({\"other\":1});ytcfg.set(".utf8) + (try JSONSerialization.data(withJSONObject: home)) + Data(");</script>".utf8)
        }
        return try JSONSerialization.data(withJSONObject: try answer(request.apiPath, request.json))
    }
    func cancel() { cancelled += 1 }

    /// The requests to the API, by path; the home page is `home`.
    var paths: [String] { sent.map { $0.isHomePage ? "home" : $0.apiPath } }
    var calls: [URLRequest] { sent.filter { !$0.isHomePage } }
}

extension URLRequest {
    var isHomePage: Bool { httpMethod == "GET" && url?.path == "/" }
    var apiPath: String { url.map { $0.path.replacing("/youtubei/v1/", with: "") } ?? "" }
    var json: JSON { httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON } ?? [:] }
}
