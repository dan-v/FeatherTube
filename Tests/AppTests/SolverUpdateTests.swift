import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// A newer solver, when the one in use can't read YouTube's player: from a stand-in GitHub, whose scripts are run as the real ones are.
@MainActor @Suite struct SolverUpdateTests {
    /// GitHub's latest release, and what was asked for.
    @MainActor final class GitHub {
        private(set) var asked = 0
        var answers: [URL: Data] = [:]
        func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
            asked += 1
            guard let url = request.url, let data = answers[url] else { throw URLError(.notConnectedToInternet) }
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        func address(_ script: String) -> URL { URL(string: "https://github.com/yt-dlp/ejs/releases/download/latest/yt.solver.\(script).min.js")! }

        /// Two scripts that need each other, as the solver's do.
        func publish(_ tag: String, readsThePlayer: Bool = true) throws {
            let answer = #"({ type: "result", preprocessed_player: lib.read(input.player), responses: input.requests.map((r) => ({ type: "result", data: Object.fromEntries(r.challenges.map((c) => [c, lib.read(c)])) })) })"#
            let scripts = ["lib": "var lib = { read: (text) => `\(tag) read ${text}` };", "core": "var jsc = (input) => \(readsThePlayer ? answer : #"({ type: "error" })"#);"]
            let assets = scripts.map { name, script in
                let data = Data((script + "//" + String(repeating: " ", count: 1000)).utf8)
                answers[address(name)] = data
                return ["name": address(name).lastPathComponent, "browser_download_url": address(name).absoluteString, "digest": "sha256:" + SolverRelease.sha256(data)]
            }
            answers[SolverRelease.latestURL] = try JSONSerialization.data(withJSONObject: ["tag_name": tag, "assets": assets])
        }
    }

    let home = TestMedia.folder.appending(path: "solver-\(UUID())", directoryHint: .isDirectory), preferences = FakePreferences(), github = GitHub()
    let update: SolverUpdate, player: PlayerScripts.Current

    init() throws {
        update = SolverUpdate(folder: home.appending(path: "Solver"), preferences: preferences, fetch: { [github] in try await github.answer($0) })
        player = PlayerScripts.Current(version: "test", signatureTimestamp: 1, folder: home.appending(path: "player"))
        try FileManager.default.createDirectory(at: player.folder, withIntermediateDirectories: true)
        try Data("a player".utf8).write(to: player.script)
    }
    /// As a player the solver in use can't read does, the wait since the last time being over.
    func recover(insteadOf current: Solver.Active? = nil) async -> Solver.Active? {
        preferences.removeObject(forKey: SolverUpdate.nextCheckKey)
        return await update.recover(reading: player, insteadOf: current)
    }
    /// What the next launch finds.
    var kept: Solver.Active? { update.adopted(shipped: Solver.shippedFingerprint) }

    @Test func aReleaseThatReadsThePlayerIsKeptForTheNextLaunches() async throws {
        #expect(kept == nil)
        for tag in ["1", "2"] {
            try github.publish(tag)
            let found = try #require(await recover())
            #expect(try found.origin == "ejs \(tag)" && String(contentsOf: player.preprocessed(by: found.fingerprint), encoding: .utf8) == "\(tag) read a player")
            #expect(kept?.source == found.source && kept?.origin == found.origin && kept?.checksums == found.checksums)
        }
        #expect(update.adopted(shipped: "another build's") == nil && kept == nil, "a build that ships another solver drops it")
    }

    enum Trouble: CaseIterable { case anotherScript, noScript, cantReadThePlayer, cantBeWritten }
    @Test(arguments: Trouble.allCases) func anUpdateThatFailsLeavesTheOneThatWasThere(_ trouble: Trouble) async throws {
        try github.publish("1")
        let first = try #require(await recover()), staging = home.appending(path: "Solver-new")
        try github.publish("2", readsThePlayer: trouble != .cantReadThePlayer)
        switch trouble {
        case .anotherScript: github.answers[github.address("core")]? += Data(" ".utf8)
        case .noScript: github.answers[github.address("lib")] = nil
        case .cantReadThePlayer: break
        case .cantBeWritten:
            try FileManager.default.createDirectory(at: staging.appending(path: "in the way"), withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: staging.path)
        }
        #expect(await recover(insteadOf: first) == nil)
        #expect(kept?.source == first.source && kept?.origin == "ejs 1")
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
    }

    @Test func gitHubIsAskedOnlyNowAndThen() async throws {
        func hoursToWait() -> Double { ((preferences.object(forKey: SolverUpdate.nextCheckKey) as? Date)?.timeIntervalSinceNow ?? 0) / 3600 }
        #expect(await recover() == nil && github.asked == 1 && hoursToWait() > 0.9 && hoursToWait() <= 1, "couldn't be reached")
        try github.publish("1")
        #expect(await update.recover(reading: player, insteadOf: nil) == nil && github.asked == 1, "not yet")
        let found = try #require(await recover())
        #expect(github.asked == 4 && hoursToWait() > 11.9 && hoursToWait() <= 12)
        #expect(await recover(insteadOf: found) == nil && github.asked == 5, "nothing newer, so nothing is downloaded")
    }
}
