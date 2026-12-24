import Foundation
import TubeCore

/// One of YouTube's player clients, asked from this process with no helper (`TubeCore.PlayerClient`). What yt-dlp does for the
/// same, done here:
///   1. the client's player file, fetched and preprocessed in the background when the version is new (`PlayerScripts`), so a
///      click never waits for the 1.3 s parse;
///   2. its `player` request with that file's signature timestamp, the account's or none, and the cookieless visionOS one alongside
///      when its answer has no title;
///   3. each URL's `n` challenge, and each ciphered signature, solved by yt-dlp's own solver scripts in JavaScriptCore (`Solver`).
/// The answer is the helper's three lines, so the caches and the ladder can't tell the two apart. Anything it can't vouch for is a
/// `SourceFailure`, and the next source is asked.
struct PlayerSource: MediaSource {
    let client: PlayerClient
    let asksAccount: Bool
    init(_ client: PlayerClient, account: Bool) { self.client = client; asksAccount = account }

    /// The names the startup reports know the first one by.
    var name: String { client == .tvSamsung ? "native_premium" : client.id }
    private var prefix: String { client == .tvSamsung ? "np" : client.id }

    func wanted(_ ask: MediaAsk, after failures: [SourceFailure]) -> Bool {
        guard ask.videoID != nil, !ask.log[\.live] else { return false }
        if asksAccount { return ask.signedIn && !failures.contains(SourceFailure(.signedOut)) }
        return !ask.signedIn || CookielessSource.willDo(ask)
    }

    func answer(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer {
        // On its own task: at a click the main thread is busy opening the watch page, and a hover that moves on still lets the
        // answer land in the cache. A detached task doesn't inherit the demand its requests are paced by.
        let demand = RequestDemand.current
        return try await Task.detached(priority: ask.urgency.isRaised ? .userInitiated : .utility) {
            try await RequestDemand.$current.withValue(demand) { try await run(ask, engine) }
        }.value
    }

    /// The answer's challenges weren't solved with this player file, or YouTube no longer takes it.
    private struct Unsolved: Error { let script: PlayerScripts.Current }

    private func run(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer {
        guard engine.challenges.available() else { throw SourceFailure(.video("no_solver")) }
        do { return try await attempt(ask, engine) } catch let unsolved as Unsolved {
            // The player has likely moved on: the current one, once. Someone waiting goes on instead.
            NativePremium.note("net.\(name).solve_failed")
            ask.log.time(prefix + "_solve_failed", 1)
            if ask.urgency.isRaised {
                Task.detached(priority: .utility) { _ = try? await engine.challenges.renewed(unsolved.script) }
                throw SourceFailure(.broken("solve"))
            }
            guard let renewed = try? await engine.challenges.renewed(unsolved.script) else { throw SourceFailure(.broken("solve")) }
            ask.log.time(prefix + "_solve_retried", 1)
            do { return try await attempt(ask, engine, with: renewed) } catch is Unsolved { throw SourceFailure(.broken("solve")) }
        }
    }

    private func attempt(_ ask: MediaAsk, _ engine: MediaEngine, with renewed: PlayerScripts.Current? = nil) async throws -> MediaAnswer {
        guard let videoID = ask.videoID else { throw SourceFailure(.video("no_id")) }
        let log = ask.log, began = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Double { ProcessInfo.processInfo.systemUptime - began }
        let script: PlayerScripts.Current
        if let renewed { script = renewed } else { script = try await self.script(ask, engine) }
        guard let request = client.request(videoID: videoID, signatureTimestamp: script.signatureTimestamp,
                                           cookies: asksAccount ? ask.cookies : nil, visitorData: engine.visitor) else { throw SourceFailure(.video("session")) }
        if client.untitled { _ = engine.cookieless(ask, videoID: videoID) }
        // The solver loads the preprocessed script (a relaunch, or a new version) while the request is out.
        let loading = Task { try? await engine.challenges.load(script) }
        NativePremium.note("net.\(name).player")
        let answer: Data
        do { answer = try await engine.youTube(request, for: log, session: asksAccount ? ask.session : nil) } catch {
            loading.cancel()
            throw error is CancellationError ? error : SourceFailure(request: error)
        }
        log.time(prefix + "_player_seconds", elapsed())
        if asksAccount, PlayerChallenge.loggedIn(answer) == false { throw SourceFailure(.signedOut) }
        // Members-only, private, removed, not started, in YouTube's words: every other source would only hear them again.
        if let refusal = InnerTubePlayer.refusal(answer, whoeverAsks: ask.signedIn && !asksAccount) { throw Unplayable(message: refusal) }
        // Live next: a live, upcoming or DVR answer lists no plain URLs, which would read as SABR-only.
        if InnerTubePlayer.isLiveAnswer(answer) { throw SourceFailure(.live) }
        if SABR.isSABROnly(playerResponse: answer) == true { throw SourceFailure(.sabr) }
        // Not OK at all: said now, rather than as an answer with no details to title.
        if case .miss(let miss) = InnerTubePlayer.parse(answer, videoID: videoID) {
            switch miss {
            // Said of the player file whose timestamp was sent, not of the video.
            case .notPlayable(_, let reason?) where reason.contains("needs to be reloaded"): throw Unsolved(script: script)
            case .notPlayable, .botCheck, .paid, .wrongVideo: throw missed(miss, ask)
            default: break   // unsolved and untitled yet
            }
        }
        if asksAccount, let extras = AccountPlayerExtras(accountAnswer: answer, videoID: videoID) { log[\.extras] = extras }
        let titled = client.untitled ? try await self.titled(answer, videoID: videoID, ask, engine) : answer
        log.time(prefix + "_details_seconds", elapsed())
        let wanted = PlayerChallenge.challenges(in: titled), solveStart = elapsed()
        let solved: Solver.Answer
        do { solved = try await engine.challenges.solve(script, wanted.n, wanted.sig) } catch {
            // A solve that never answered says nothing about the player version: no new script would help.
            if engine.challenges.stuck() { throw SourceFailure(.broken("solver_stuck")) }
            throw Unsolved(script: script)
        }
        log.time(prefix + "_solve_wait_seconds", elapsed() - solveStart)
        log.time(prefix + "_solve_seconds", solved.seconds)
        log.time(prefix + "_n_challenges", Double(wanted.n.count))
        log.time(prefix + "_sig_challenges", Double(wanted.sig.count))
        let video: InnerTubePlayer.Video
        switch InnerTubePlayer.parse(titled, videoID: videoID, solutions: solved.solutions) {
        case .video(let found): video = found
        case .miss(let miss): throw missed(miss, ask)
        }
        guard let picked = ask.choice.pick(from: video.formats) else { throw SourceFailure(video.formats.allSatisfy(\.hasDRM) ? .drm : .video("no_choice")) }
        // A client whose files want a proof-of-origin token shows it only partway through one: 206 at the start, 403 after. A
        // backup's answer is taken once the file's end has answered; the first source, measured for months, is read after the start.
        if client != .tvSamsung {
            switch await engine.endStatus(picked.video.url) {
            case 206?, 200?: break
            case 403?: throw SourceFailure(.forbidden)
            default: throw SourceFailure(.video("end_unread"))
            }
        }
        guard let reply = InnerTubePlayer.helperReply(video, choice: picked), var stream = try? Resolver.decodeStream(reply),
              (stream.requested_formats?.count ?? 0) > 1 else { throw SourceFailure(.broken("decode")) }
        stream.lean = true; stream.answeredInProcess = true; stream.source = name
        stream.withoutAccount = ask.signedIn && !asksAccount
        log.time(prefix + "_seconds", elapsed())
        if client == .tvSamsung {
            let started = stream
            Task.detached(priority: .utility) { await engine.probeIfDue(started, source: self, version: script.version) }
        }
        return MediaAnswer(reply: reply, stream: stream)
    }

    private func missed(_ miss: InnerTubePlayer.Miss, _ ask: MediaAsk) -> any Error {
        if let message = miss.finalMessage, PaidContent.isFinal(signedIn: ask.signedIn, fromAccount: asksAccount) { return Unplayable(message: message) }
        return SourceFailure(.video(miss.label))
    }

    /// Look-ahead or a hover waits for the download and the parse, until a click comes to wait on it: then, as for a click, the
    /// next source is asked, and the script goes on preparing for the next video.
    private func script(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> PlayerScripts.Current {
        if let ready = await engine.challenges.ready(client.file) { return ready }
        let file = client.file
        if ask.urgency.isRaised {
            Task.detached(priority: .utility) { await engine.prepare(file) }
            throw SourceFailure(.notReady)
        }
        do { return try await Self.value(until: ask.urgency) { try await engine.challenges.prepared(file) } } catch is WaitedOn { throw SourceFailure(.notReady) } catch {
            throw SourceFailure(request: error, error is Solver.Failure ? "solve" : "script")
        }
    }

    /// The answer with its title and channel from the cookieless one's. The one that plays is in: someone waiting for it doesn't
    /// wait long for a title, and nobody goes without the video for one.
    private func titled(_ answer: Data, videoID: String, _ ask: MediaAsk, _ engine: MediaEngine) async throws -> Data {
        let details = engine.cookieless(ask, videoID: videoID)
        let other = try? await Self.value(until: ask.urgency, patience: .seconds(1)) { try await details.value }
        if let merged = other.flatMap({ PlayerChallenge.mergingDetails(answer, from: $0, videoID: videoID) }) { return merged }
        ask.log.time(prefix + "_untitled", 1)
        guard let untitled = PlayerChallenge.untitled(answer, videoID: videoID) else { throw SourceFailure(.video("details")) }
        return untitled
    }

    struct WaitedOn: Error {}

    /// `work`'s value, or `WaitedOn` once someone waits for it (and `patience` is up), whichever is first. `work` goes on either
    /// way: the next resolve finds it done.
    static func value<Value: Sendable>(until urgency: Urgency, patience: Duration = .zero, poll: Duration = .milliseconds(50),
                                       _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, any Error>) in
            let once = ResumeOnce(continuation)
            Task {
                let result: Result<Value, any Error>
                do { result = .success(try await work()) } catch { result = .failure(error) }
                once.resume(with: result)
            }
            Task {
                try? await Task.sleep(for: patience)
                while !once.resumed {
                    if urgency.isRaised { once.resume(with: .failure(WaitedOn())); return }
                    try? await Task.sleep(for: poll)
                }
            }
        }
    }
}
