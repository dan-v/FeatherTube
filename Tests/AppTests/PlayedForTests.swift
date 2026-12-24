import Testing
@testable import TestSupport
@testable import FeatherTube

@MainActor @Suite struct PlayedForTests {
    /// Paused, the time stands still; what's left goes on from there.
    @Test func onlyPlayingCounts() async throws {
        let timer = PlayedFor(.seconds(60)) {}
        try await Task.sleep(for: .milliseconds(20))
        #expect(timer.left == .seconds(60), "not started")
        timer.playing = true
        try await Task.sleep(for: .milliseconds(20))
        timer.playing = false
        let left = timer.left
        #expect(left <= .milliseconds(59_980) && left > .seconds(30))
        try await Task.sleep(for: .milliseconds(100))
        timer.playing = true; timer.playing = false
        #expect(timer.left <= left && left - timer.left < .milliseconds(100), "the pause didn't count")
    }

    @Test func itHappensOnce() async throws {
        var done = 0
        let timer = PlayedFor(.milliseconds(30)) { done += 1 }
        timer.playing = true; timer.playing = false
        try await Task.sleep(for: .milliseconds(60))
        #expect(done == 0 && timer.left > .zero, "it waits for the rest to be played")
        timer.playing = true
        await until({ done == 1 })
        timer.playing = false; timer.playing = true
        try await Task.sleep(for: .milliseconds(60))
        #expect(done == 1 && timer.left == .zero)
    }

    @Test func lettingGoOfItEndsIt() async throws {
        var done = 0
        var timer: PlayedFor? = PlayedFor(.milliseconds(20)) { done += 1 }
        timer?.playing = true
        timer = nil
        try await Task.sleep(for: .milliseconds(60))
        #expect(done == 0)
    }
}
