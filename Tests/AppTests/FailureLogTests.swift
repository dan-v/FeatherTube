import Foundation
import OSLog
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

extension LibraryTests {
    /// The screen keeps quiet about these, or doesn't say why, so the log is the only place their reason can be found.
    @Test func whatFailsQuietlyIsInTheLog() async throws {
        let quiet: Set = ["A next page failed: next", "Fresh picks failed: fresh", "Latest in the background failed: latest"]
        var found = Set<String>()
        // macOS drops a line now and then from a process that logs a great deal, as several runs of players at once do.
        for _ in 0..<3 where found != quiet { found = try await failQuietly(logging: quiet) }
        if found != quiet {
            let reason = UUID().uuidString
            Logger(subsystem: "personal.FeatherTube", category: "Tests").error("mark \(reason, privacy: .public)")
            if try await Self.lines(["mark"], since: .now - 1, naming: reason).isEmpty { try Test.cancel("macOS keeps nothing more that this run logs") }
        }
        #expect(found == quiet)
    }

    /// Three failures that the screen doesn't explain, and what the log has of them.
    private func failQuietly(logging expected: Set<String>) async throws -> Set<String> {
        let start = Date(), library = library(), reason = UUID().uuidString
        func refused(_ what: String) -> AppFailure { AppFailure(message: "\(what) \(reason)") }
        try library.restoreChannels([.sample(1)], merge: false)
        library.buildFresh = { throw refused("fresh") }
        feeds.homeMore = { throw refused("next") }
        library.selection = .home
        library.refresh(recommended: true)
        await give([.sample(1)], to: feeds.home, for: library)
        library.loadMore("home")
        await until({ library.loadMoreError("home") != nil })
        library.refreshLatestQuietly()
        await until({ feeds.latest.isWaiting })
        feeds.latest.fail(refused("latest"))
        return try await Self.lines(expected, since: start, naming: reason)
    }

    /// The log's lines about this, once `all` are there or after a while.
    private static func lines(_ all: Set<String>, since start: Date, naming reason: String) async throws -> Set<String> {
        let limit = ContinuousClock.now + .seconds(8)
        while true {
            let lines = try await lines(since: start, naming: reason)
            if lines.isSuperset(of: all) || ContinuousClock.now > limit { return lines }
        }
    }

    /// Off the main actor: reading the log takes long enough to hold up every test that plays something.
    @concurrent private nonisolated static func lines(since start: Date, naming reason: String) async throws -> Set<String> {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try store.getEntries(at: store.position(date: start), matching: NSPredicate(format: "subsystem == 'personal.FeatherTube' AND composedMessage CONTAINS %@", reason))
        return Set(entries.map { $0.composedMessage.replacingOccurrences(of: " " + reason, with: "") })
    }
}
