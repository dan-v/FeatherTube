import Foundation
import MediaFixtures
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Reading the index at the front of a video file, whatever the server does with the request.
@Suite struct MediaIndexTests {
    let short = FragmentedMedia.header(segments: 90)

    func server(_ trouble: DistantServer.Trouble? = nil) -> DistantServer {
        let server = DistantServer(["video.mp4": short])
        server.every("video.mp4", trouble)
        return server
    }
    func load(_ server: DistantServer, within seconds: Double = 3, duration: Double? = nil) async throws -> FragmentIndex {
        try await MediaIndexLoader.load([server.url("video.mp4")], deadline: Date().addingTimeInterval(seconds), duration: duration)
    }

    @Test func theIndexIsReadInOneBoundedRequest() async throws {
        let server = server()
        #expect(try await load(server) == FragmentIndex.parse(short))
        #expect(server.count("video.mp4") == 1)
    }

    /// Two hours' index is bigger than the first guess, unless the length is known.
    @Test func aLongVideosIndexTakesOneRequestWhenItsLengthIsKnown() async throws {
        let known = DistantServer(["video.mp4": FragmentedMedia.header(segments: 3600)])
        let unknown = DistantServer(["video.mp4": FragmentedMedia.header(segments: 3600)])
        let first = try await load(known, duration: 7200), second = try await load(unknown)
        #expect(first == second && first.segments.count == 3600)
        #expect(known.count("video.mp4") == 1 && unknown.count("video.mp4") == 2)
    }

    @Test(arguments: [DistantServer.Trouble.noRange, .tooMuch, .wrongRange])
    func anAnswerThatIsntTheRangeAskedForIsRefused(_ quirk: DistantServer.Trouble) async throws {
        let server = server(quirk)
        await #expect(throws: FragmentIndex.Failure.unsupported) { try await load(server) }
    }

    /// Stopped at the first byte too many, not when the time is up.
    @Test func anAnswerThatDoesntStopIsCutOff() async throws {
        let server = server(.endless), began = ContinuousClock.now
        await #expect(throws: FragmentIndex.Failure.malformed) { try await load(server, within: 30) }
        #expect(ContinuousClock.now - began < .seconds(20))
    }

    @Test func aSlowReadEndsAtItsDeadline() async throws {
        let server = server(.delay(20)), began = ContinuousClock.now
        await #expect(throws: (any Error).self) { try await load(server, within: 0.1) }
        #expect(ContinuousClock.now - began < .seconds(10))
    }

    /// The deadline ends it, so it's the network's failure, asked for again where that's worth it, and not a cancellation.
    @Test func aReadThatStopsHalfwayRunsOutOfTime() async throws {
        let server = server(.half)
        await #expect { try await load(server, within: 0.5) } throws: { ($0 as? URLError)?.code == .timedOut }
    }

    /// Issue 163: tried again on a new connection, well inside the time a rung has.
    @Test func aStalledReadIsAnsweredByItsRetry() async throws {
        let server = server()
        server.next("video.mp4", .silence)
        #expect(try await load(server, within: 20) == FragmentIndex.parse(short))
        #expect(server.count("video.mp4") == 2)
    }

    @Test func aBusyServerIsAskedAgain() async throws {
        let server = server()
        server.next("video.mp4", .status(503))
        #expect(try await load(server) == FragmentIndex.parse(short))
        #expect(server.count("video.mp4") == 2)
    }

    @Test func cancellingEndsAReadAtOnce() async throws {
        let server = server(.delay(20))
        let reading = Task { try await load(server) }
        while server.count("video.mp4") == 0 { try await Task.sleep(for: .milliseconds(2)) }
        let began = ContinuousClock.now
        reading.cancel()
        await #expect(throws: (any Error).self) { try await reading.value }
        #expect(ContinuousClock.now - began < .seconds(10))
        let never = Task { try await load(server) }
        never.cancel()
        await #expect(throws: CancellationError.self) { try await never.value }
    }
}
