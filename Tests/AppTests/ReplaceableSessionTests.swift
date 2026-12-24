import Foundation
import MediaFixtures
import Synchronization
import Testing
@testable import TestSupport
@testable import FeatherTube

/// A network session goes once something has timed out on it, though not before the last request on it has.
@Suite struct ReplaceableSessionTests {
    /// Which session each request went out on, and which have ended. It holds them, so no two are at one address.
    final class Listener: NSObject, URLSessionTaskDelegate {
        private let state = Mutex<(used: [URLSession], ended: [URLSession])>(([], []))
        var used: [URLSession] { state.withLock { $0.used } }
        var ended: [URLSession] { state.withLock { $0.ended } }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { state.withLock { $0.used.append(session) } }
        func urlSession(_ session: URLSession, didBecomeInvalidWithError error: (any Error)?) { state.withLock { $0.ended.append(session) } }
    }
    let server = DistantServer(["page": Data("Hello".utf8)]), listener = Listener(), session: ReplaceableSession
    init() { session = ReplaceableSession(.ephemeral, delegate: listener) }

    private func request(_ page: String = "page", patience: TimeInterval = 10) -> URLRequest {
        var request = URLRequest(url: server.url(page))
        request.timeoutInterval = patience
        return request
    }
    private func ask(_ page: String = "page", patience: TimeInterval = 10) async throws -> String {
        String(decoding: try await session.data(for: request(page, patience: patience)).0, as: UTF8.self)
    }
    private func timesOut() async {
        server.next("page", .silence)
        let error = await #expect(throws: URLError.self) { try await ask(patience: 0.2) }
        #expect(error?.code == .timedOut)
    }

    @Test func whatIsAskedAfterASilenceGoesOverAnother() async throws {
        #expect(try await ask() == "Hello")
        #expect(try await ask("nowhere") == "", "an answer, whatever it says")
        await timesOut()
        #expect(try await ask() == "Hello")
        let used = listener.used
        #expect(used.count == 4 && used[0] === used[1] && used[1] === used[2] && used[3] !== used[2])
        await until({ listener.ended.count == 1 })
        #expect(listener.ended[0] === used[0])
    }

    /// The body never ends, and nobody waits for it or goes on receiving it.
    @Test func theHeadIsAllThatsReadOfAFile() async throws {
        server.next("page", .half)
        #expect((try await session.head(of: request(patience: 2)) as? HTTPURLResponse)?.statusCode == 200)
        #expect(await listener.used[0].allTasks.allSatisfy { $0.state != .running })
        // Its host's silence leaves the session alone.
        server.next("page", .silence)
        let error = await #expect(throws: URLError.self) { try await session.head(of: request(patience: 0.2)) }
        #expect(error?.code == .timedOut)
        #expect(try await ask() == "Hello")
        #expect(listener.used.count == 3 && listener.used.allSatisfy { $0 === listener.used[0] })
    }

    /// Whoever is still on it gets an answer, and then it ends.
    @Test func itEndsWithTheLastRequestOnIt() async throws {
        let answer = DispatchSemaphore(value: 0)
        server.page("slow") { answer.wait(); return Data("Late".utf8) }
        let slow = Task { try await ask("slow", patience: 60) }
        await until({ listener.used.count == 1 })
        await timesOut()
        #expect(try await ask() == "Hello" && listener.ended.isEmpty)
        answer.signal()
        #expect(try await slow.value == "Late")
        await until({ listener.ended.count == 1 })
        #expect(listener.ended[0] === listener.used[0] && listener.used[2] !== listener.used[0])
    }

    @Test func itsRequestsCanBeStopped() async throws {
        server.next("page", .silence)
        let out = Task { try await ask() }
        await until({ server.count("page") == 1 })
        session.cancel()
        await #expect { try await out.value } throws: { ($0 as? URLError)?.code == .cancelled }
        #expect(try await ask() == "Hello", "what comes after isn't")
    }
}
