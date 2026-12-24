import Foundation
import Synchronization
import Testing
@testable import TestSupport
@testable import FeatherTube

/// YouTube's player files, with stand-ins for YouTube, the disk, the solver and the search for a newer one.
@Suite(.serialized) struct PlayerScriptsTests {
    private final class World: Sendable {
        struct State {
            /// The version YouTube is on.
            var version = "aaaaaaa1"
            var unreadable: Set<String> = [], diskIsFull = false, newerSolver = false
            var parsed: [String] = [], searches = 0
        }
        private let state = Mutex(State())
        subscript<Value: Sendable>(_ path: WritableKeyPath<State, Value> & Sendable) -> Value {
            get { state.withLock { $0[keyPath: path] } }
            set { state.withLock { $0[keyPath: path] = newValue } }
        }

        func answer(_ request: URLRequest) -> Data {
            Data((request.url?.lastPathComponent == "iframe_api" ? "https:\\/\\/www.youtube.com\\/s\\/player\\/\(self[\.version])\\/www-widgetapi.vflset\\/"
                    : "signatureTimestamp:20802," + String(repeating: " ", count: 100_000)).utf8)
        }
        func preprocess(_ player: PlayerScripts.Current) throws {
            self[\.parsed].append(player.version)
            if self[\.unreadable].contains(player.version) { throw Solver.Failure(reason: "unsolved") }
            if self[\.diskIsFull] { throw CocoaError(.fileWriteOutOfSpace) }
            try Data("read".utf8).write(to: player.preprocessed)
        }
        func search(_ player: PlayerScripts.Current) throws -> Bool {
            self[\.searches] += 1
            guard self[\.newerSolver] else { return false }
            try Data("read".utf8).write(to: player.preprocessed)
            return true
        }
    }
    private let world = World(), folder = TestMedia.folder.appending(path: "players-\(UUID())")

    private func scripts() throws -> PlayerScripts {
        let world = world, suite = "FeatherTube-player-file-tests"
        UserDefaults().removePersistentDomain(forName: suite)
        return PlayerScripts(.main, folder: folder, defaults: try #require(UserDefaults(suiteName: suite)),
                             fetch: { (world.answer($0), 200) }, preprocess: { try world.preprocess($0) }, recover: { (try? world.search($0)) == true })
    }

    @Test func aPlayerItCantReadLeavesTheOneBeforeInUse() async throws {
        let scripts = try scripts()
        #expect(try await scripts.prepared().version == "aaaaaaa1")
        world[\.version] = "aaaaaaa2"; world[\.unreadable] = ["aaaaaaa2"]
        for _ in 0..<2 { await #expect(throws: Solver.Failure.self) { try await scripts.refresh() } }
        #expect(await scripts.ready()?.version == "aaaaaaa1" && world[\.parsed] == ["aaaaaaa1", "aaaaaaa2"], "parsed once")
        // Nor is it given up for one answer that couldn't be solved with it.
        _ = try? await scripts.refresh(replacing: "aaaaaaa1")
        #expect(await scripts.ready()?.version == "aaaaaaa1")
        // Until a newer solver can.
        #expect(world[\.searches] == 3)
        world[\.newerSolver] = true
        #expect(try await scripts.refresh().version == "aaaaaaa2")
        #expect(await scripts.ready()?.version == "aaaaaaa2")
    }

    @Test func aFullDiskSaysNothingOfThePlayer() async throws {
        let scripts = try scripts()
        world[\.diskIsFull] = true
        await #expect(throws: CocoaError.self) { try await scripts.prepared() }
        world[\.diskIsFull] = false
        #expect(try await scripts.prepared().version == "aaaaaaa1" && world[\.searches] == 0)
    }

    /// YouTube is still on it, so it's the file that's damaged.
    @Test func aPlayerThatStopsSolvingIsReadAgain() async throws {
        let scripts = try scripts()
        _ = try await scripts.prepared()
        #expect(try await scripts.refresh(replacing: "aaaaaaa1")?.version == "aaaaaaa1" && world[\.parsed] == ["aaaaaaa1", "aaaaaaa1"])
        #expect(try await scripts.refresh(replacing: "aaaaaaa1") == nil, "once in five minutes")
    }
}
