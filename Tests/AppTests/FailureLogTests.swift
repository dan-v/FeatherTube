import Foundation
import OSLog
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

extension LibraryTests {
    /// The screen keeps quiet about these, or doesn't say why, so the log is the only place their reason can be found.
    @Test func whatFailsQuietlyIsInTheLog() async throws {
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
        var logged: Set<String> = []
        for _ in 0..<20 where logged.count < 3 {
            try await Task.sleep(for: .milliseconds(200))
            logged = try await Self.failures(since: start, naming: reason)
        }
        #expect(logged == ["A next page failed: next", "Fresh picks failed: fresh", "Latest in the background failed: latest"])
    }

    /// Off the main actor: reading the log takes long enough to hold up every test that plays something.
    @concurrent private nonisolated static func failures(since start: Date, naming reason: String) async throws -> Set<String> {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try store.getEntries(at: store.position(date: start), matching: NSPredicate(format: "category == 'Failures' AND composedMessage CONTAINS %@", reason))
        return Set(entries.map { $0.composedMessage.replacingOccurrences(of: " " + reason, with: "") })
    }
}
