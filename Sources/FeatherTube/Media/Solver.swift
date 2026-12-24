import CryptoKit
import Foundation
import JavaScriptCore
import TubeCore

/// yt-dlp's solver in JavaScriptCore. Solves use one context on one serial queue, holding the current version's preprocessed
/// script (loaded from disk in about 0.05 s; a solve then takes a few milliseconds). The 1.3 s parse of a new player runs in a
/// context of its own at utility priority (`preprocess`), so a click's solve never queues behind it.
/// Anything the solver does that isn't an answer (an exception, an error result, an unsolved challenge, no answer within a few
/// seconds) is a failure the caller treats as a miss. One past its time leaves the solver off until it ends; one that never does,
/// until the next launch.
final class Solver: @unchecked Sendable {
    static let shared = Solver()
    private let queue = DispatchQueue(label: "FeatherTube.NativePremium.solver", qos: .userInitiated)
    private var context: JSContext?
    private var jsc: JSValue?
    private var loaded: (script: URL, preprocessed: String)?
    private let lock = NSLock()
    /// Solves past their deadline and still on the queue, where another would only wait behind them.
    private var overdue = 0
    var stuck: Bool { lock.withLock { overdue > 0 } }

    struct Answer: Sendable { let solutions: PlayerChallenge.Solutions; let seconds: Double }
    struct Failure: Error { let reason: String }

    /// The solver in use: one fetched since (`SolverUpdate`, when the shipped one couldn't read YouTube's player), else the
    /// shipped one. Changes at most once a launch, and only to one that has just read the current player.
    struct Active: Sendable {
        let source: String, fingerprint: String, origin: String
        /// Its two scripts' SHA-256 (lib, core): a release with the same digests is this one.
        let checksums: [String]
        init(source: String, origin: String, checksums: [String]) {
            self.source = source; self.origin = origin; self.checksums = checksums; fingerprint = Solver.fingerprint(of: source)
        }
    }
    private static let activeLock = NSLock()
    nonisolated(unsafe) private static var activeValue: Active?? = nil
    static var active: Active? {
        activeLock.withLock {
            if let value = activeValue { return value }
            let value = SolverUpdate().adopted(shipped: shippedFingerprint)
                ?? shipped.map { Active(source: $0.source, origin: "shipped", checksums: $0.checksums) }
            activeValue = .some(value)
            return value
        }
    }
    static var source: String? { active?.source }
    /// Eight digits of the solver's checksum: the preprocessed players it wrote are named for it.
    static var fingerprint: String { active?.fingerprint ?? "none" }
    static func fingerprint(of source: String) -> String { SHA256.hash(data: Data(source.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined() }

    /// From now on, `solver` (which has just read the current player): the shared context is rebuilt with it on the next solve.
    static func use(_ solver: Active) {
        activeLock.withLock { activeValue = .some(solver) }
        shared.queue.async { shared.context = nil; shared.jsc = nil; shared.loaded = nil }
    }

    /// Looks for a newer solver that reads `player`, which the one in use can't, and uses it from now on.
    static func update(reading player: PlayerScripts.Current) async -> Bool {
        guard let newer = await SolverUpdate().recover(reading: player, insteadOf: active) else { return false }
        use(newer)
        return true
    }

    /// The bundled helper's EJS solver: `lib` (meriyah, astring) and `core` (`jsc`), loaded as yt-dlp's Deno runner loads them.
    /// Only when both files are the ones `scripts/yt setup` installed (their SHA-256 in `versions.json`, written when the helper,
    /// itself checksummed, was unpacked): a partial copy or an edited file is no solver, so this path stays off.
    static let shipped: (source: String, checksums: [String])? = {
        let candidates = [Bundle.main.resourceURL.map { ($0.appendingPathComponent("Resolver"), $0.appendingPathComponent("versions.json")) },
                          (URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/.tools/resolver"),
                           URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/.tools/versions.json"))].compactMap { $0 }
        for (folder, versions) in candidates {
            let base = folder.appendingPathComponent("_internal/yt_dlp_ejs/yt/solver")
            guard let lib = try? Data(contentsOf: base.appendingPathComponent("lib.min.js")),
                  let core = try? Data(contentsOf: base.appendingPathComponent("core.min.js")) else { continue }
            let expected = ((try? Data(contentsOf: versions)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["ejs"] as? [String: String]
            guard let expected, expected["lib.min.js"] == SolverRelease.sha256(lib), expected["core.min.js"] == SolverRelease.sha256(core) else {
                NativePremium.note("net.native_premium.solver_unverified")
                return nil
            }
            return (PlayerChallenge.solverSource(lib: String(decoding: lib, as: UTF8.self), core: String(decoding: core, as: UTF8.self)),
                    [SolverRelease.sha256(lib), SolverRelease.sha256(core)])
        }
        return nil
    }()
    static let shippedFingerprint = shipped.map { fingerprint(of: $0.source) } ?? "none"

    /// Drops the loaded script, so the next solve reads it from disk again.
    func forget() { queue.async { self.loaded = nil } }

    func prepare(_ script: PlayerScripts.Current) async throws {
        _ = try await solve(script, n: [], sig: [])
    }

    func solve(_ script: PlayerScripts.Current, n: [String], sig: [String], timeout: Double = 4) async throws -> Answer {
        guard !stuck else { throw Failure(reason: "stuck") }
        // One continuation, resumed by whichever comes first: the queue's answer or the deadline. A task group can't do this: it
        // waits for every child, and the queue's job, in JavaScriptCore, can't be interrupted, so a hung solve would hang the click.
        // Past the deadline the job is left to finish (or not) on the queue; nothing waits for it.
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Answer, Error>) in
            let once = ResumeOnce(continuation)
            queue.async {
                let inTime = once.resume(with: Result { try self.testJob?(script, n, sig) ?? self.solveNow(script, n: n, sig: sig) })
                if !inTime { self.lock.withLock { self.overdue -= 1 } }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                // The queue is still busy with it, and JavaScriptCore can't be interrupted: no more solves until it ends. Counted
                // before the caller hears of it, so what it checks next (`stuck`) already says so.
                once.resume(with: .failure(Failure(reason: "timeout"))) {
                    self.lock.withLock { self.overdue += 1 }
                    NativePremium.note("net.native_premium.solver_stuck")
                }
            }
        }
    }

    /// The checks' stand-in for `solveNow` on the queue (one that never returns, say).
    private let testJob: ((PlayerScripts.Current, [String], [String]) throws -> Answer)?
    init(testJob: ((PlayerScripts.Current, [String], [String]) throws -> Answer)? = nil) { self.testJob = testJob }

    private func solveNow(_ script: PlayerScripts.Current, n: [String], sig: [String]) throws -> Answer {
        let began = ProcessInfo.processInfo.systemUptime
        if jsc == nil {
            let (context, jsc) = try Self.load()
            self.context = context; self.jsc = jsc
        }
        if loaded?.script != script.preprocessed {
            guard let preprocessed = try? String(contentsOf: script.preprocessed, encoding: .utf8) else { throw Failure(reason: "not preprocessed") }
            loaded = (script.preprocessed, preprocessed)
        }
        guard let loaded, let jsc, let context else { throw Failure(reason: "not loaded") }
        guard !n.isEmpty || !sig.isEmpty else { return Answer(solutions: .init(), seconds: 0) }
        let output = try Self.call(jsc, in: context, PlayerChallenge.solverRequest(player: nil, preprocessed: loaded.preprocessed, n: n, sig: sig))
        guard let solved = PlayerChallenge.solutions(output, n: n, sig: sig) else { throw Failure(reason: "unsolved") }
        return Answer(solutions: solved, seconds: ProcessInfo.processInfo.systemUptime - began)
    }

    /// A new player version: parsed in a fresh context (dropped after), its preprocessed form written next to it, and a made-up
    /// `n` challenge solved with it, so a player the solver can't read never becomes current.
    static func preprocess(_ script: PlayerScripts.Current) async throws {
        guard let source else { throw Failure(reason: "no solver") }
        try await preprocess(script, with: source, to: script.preprocessed)
    }

    /// The same with a given solver, written to `output`: how a fetched solver is tried before it's used.
    static func preprocess(_ script: PlayerScripts.Current, with source: String, to destination: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try autoreleasepool {
                        let player = try String(contentsOf: script.script, encoding: .utf8)
                        let (context, jsc) = try load(source)
                        let challenge = PlayerChallenge.selfTestChallenge
                        let output = try call(jsc, in: context, PlayerChallenge.solverRequest(player: player, preprocessed: nil, n: [challenge], sig: []))
                        guard let preprocessed = output["preprocessed_player"] as? String, !preprocessed.isEmpty,
                              PlayerChallenge.solutions(output, n: [challenge], sig: []) != nil else { throw Failure(reason: "unsolved") }
                        try AppFolders.writePrivate(Data(preprocessed.utf8), to: destination)
                    }
                })
            }
        }
    }

    private static func load(_ source: String? = Solver.source) throws -> (JSContext, JSValue) {
        guard let source, let context = JSContext() else { throw Failure(reason: "no solver") }
        var thrown: String?
        context.exceptionHandler = { _, exception in thrown = exception?.toString() ?? "exception" }
        context.evaluateScript(source)
        guard thrown == nil, let jsc = context.objectForKeyedSubscript(PlayerChallenge.solverEntry), jsc.isObject else {
            throw Failure(reason: "solver load: " + (thrown ?? "no function"))
        }
        return (context, jsc)
    }

    private static func call(_ jsc: JSValue, in context: JSContext, _ request: [String: Any]) throws -> [String: Any] {
        var thrown: String?
        context.exceptionHandler = { _, exception in thrown = exception?.toString() ?? "exception" }
        let value = jsc.call(withArguments: [request])
        guard thrown == nil, let value, value.isObject, let output = value.toDictionary() as? [String: Any] else {
            throw Failure(reason: thrown ?? "no answer")
        }
        return output
    }
}
