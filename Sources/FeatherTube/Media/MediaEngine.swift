import Foundation
import Synchronization
import TubeCore

/// One place a video's streams can come from.
protocol MediaSource: Sendable {
    /// What the startup log calls it.
    var name: String { get }
    /// Its answers are the account's. The first of these is the one known to have Premium's formats.
    var asksAccount: Bool { get }
    /// Whether it's worth asking, after what the ones before it said.
    func wanted(_ ask: MediaAsk, after failures: [SourceFailure]) -> Bool
    /// The video's streams. `SourceFailure`: ask the next one. Anything else (`Unplayable`, a cancellation) ends the resolve.
    func answer(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer
}

/// YouTube's own reason a video can't play, which no other source would change.
struct Unplayable: Error { let message: String }

/// The helper's three lines (`InnerTubePlayer.helperReply` for the rest), kept for the next launch, and the stream they decode to.
struct MediaAnswer: Sendable { let reply: Data; var stream: Stream }

/// One resolve: which video, for whom, and what to pick.
struct MediaAsk: Sendable {
    struct Choice: Sendable {
        let height: Int, av1: Bool, forceAV1: Bool, lowPower: Bool, audioLanguage: String?, evenVolume: Bool
        func pick(from formats: [InnerTubePlayer.Format]) -> InnerTubePlayer.Choice? {
            InnerTubePlayer.choose(from: formats, height: height, av1: av1, forceAV1: forceAV1, lowPower: lowPower, audioLanguage: audioLanguage, evenVolume: evenVolume)
        }
    }
    /// Nil for a link the native sources can't read an ID from: the helper's.
    let videoID: String?
    /// The session's, nil signed out.
    let cookies: [YouTubeCookie]?
    let choice: Choice
    /// Read each time it matters, so a resolve that becomes a click's stops waiting for what a click wouldn't.
    let urgency: Urgency
    /// Signed in, an answer without the account will do (`Resolver.nativeFirst`).
    var cookielessWillDo = false
    let session: UUID
    let log = ResolveLog()
    var signedIn: Bool { cookies != nil }
}

/// What a resolve measured and learned on the way, whoever answered it.
final class ResolveLog: Sendable {
    struct State: Sendable {
        var timings: [String: Double] = [:]
        /// The account's own watch of this video (where to report it, where it resumes).
        var extras: AccountPlayerExtras?
        /// A source said it's a live stream.
        var live = false
        /// Something of YouTube's has come: a source that stays silent has trouble of its own.
        var heard = false
        var cookieless: Task<Data, any Error>?
    }
    private let state = Mutex(State())
    subscript<Value: Sendable>(_ path: WritableKeyPath<State, Value> & Sendable) -> Value {
        get { state.withLock { $0[keyPath: path] } }
        set { state.withLock { $0[keyPath: path] = newValue } }
    }
    func time(_ key: String, _ value: Double) { state.withLock { $0.timings[key] = value } }
    /// The cookieless answer's task, started by whoever asks first.
    func cookieless(_ start: () -> Task<Data, any Error>) -> Task<Data, any Error> {
        state.withLock {
            if let task = $0.cookieless { return task }
            let task = start()
            $0.cookieless = task
            return task
        }
    }
}

/// YouTube's media requests, and what they need: one connection, the player files and their solver, the streams already resolved,
/// and which sources are worth asking. A resolve asks its sources in order; each says why it failed, and the first answer plays.
actor MediaEngine {
    static let shared = MediaEngine()

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    private nonisolated let transport: Transport
    nonisolated let challenges: Challenges
    nonisolated let streams: StreamCache
    private nonisolated let health = Mutex<[String: SourceHealth]>([:])
    /// What Settings says of the account: nil once Premium's formats came, else why they didn't.
    private nonisolated let accountHealth: @Sendable (_ failure: String?) -> Void

    /// `NetworkConditions.since`.
    private nonisolated let networkSince: @Sendable () -> Date

    init(transport: @escaping Transport = MediaEngine.send, challenges: Challenges = .live, defaults: UserDefaults = .standard,
         networkSince: @escaping @Sendable () -> Date = { NetworkConditions.shared.since },
         accountHealth: @escaping @Sendable (String?) -> Void = { failure in Task { @MainActor in NativePremium.noteHealth(failure: failure) } }) {
        self.transport = transport; self.challenges = challenges; self.defaults = defaults; self.networkSince = networkSince; self.accountHealth = accountHealth
        streams = StreamCache(networkSince: networkSince)
    }

    // MARK: The order

    /// Signed in, the account's own answers first: `tv_samsung`'s, which has Premium's formats, then the two other clients that
    /// take cookies. Without the account: visionOS, whose addresses need no solving, then `tv_downgraded`, whose files mostly want
    /// no token, then `tv_simply`, whose usually do. The helper is after all of them.
    static func order(signedIn: Bool) -> [any MediaSource] {
        signedIn
            ? [PlayerSource(.tvSamsung, account: true), PlayerSource(.tvDowngraded, account: true), PlayerSource(.webMusic, account: true),
               CookielessSource(), PlayerSource(.tvSimply, account: false)]
            : [CookielessSource(), PlayerSource(.tvDowngraded, account: false), PlayerSource(.tvSimply, account: false)]
    }

    func resolve(_ ask: MediaAsk, from sources: [any MediaSource]) async throws -> MediaAnswer {
        var failures: [SourceFailure] = [], silent: [String] = []
        let first = sources.first { $0.asksAccount }?.name
        var missing: String?   // why the account's first had nothing
        defer {
            ask.log[\.cookieless]?.cancel()   // a title nobody waited for
            if ask.log[\.heard] { for name in silent { count(SourceFailure(.timedOut), against: name) } }
        }
        for source in sources where source.wanted(ask, after: failures) {
            if let why = offReason(source.name) {
                ask.log.time("\(source.name)_off_\(why)", 1)
                if source.name == first { missing = why }
                continue
            }
            if !failures.isEmpty {
                try Task.checkCancellation()
                try await PremiumSession.check(ask.session)
            }
            do {
                let answer = try await source.answer(ask, self)
                health.withLock { $0[source.name, default: .init()].answered() }
                ask.log[\.heard] = true
                ask.log.time(source.name, 1)
                NativePremium.note("net.\(source.name).served")
                // The first has Premium's formats when the video does. Whether a backup has any, only its list says.
                if source.name == first || answer.stream.listsPremium { accountHealth(nil) } else if let missing { accountHealth(missing) }
                return answer
            } catch let failure as SourceFailure {
                if failure.reason == .timedOut { silent.append(source.name) } else { count(failure, against: source.name) }
                ask.log.time(source.name, 0)
                ask.log.time("\(source.name)_miss_\(failure.label)", 1)
                NativePremium.note("net.\(source.name).miss.\(failure.label)")
                // The next one would only take a while to find the same.
                if failure.reason == .offline { throw URLError(.notConnectedToInternet) }
                // Nothing came back over two connections (`retire`): the network's doing, not theirs.
                if silent.count > 1, !ask.log[\.heard] { throw URLError(.timedOut) }
                if failure.reason == .live { ask.log[\.live] = true }
                if source.name == first, failure.blamesSource { missing = failure.label }
                failures.append(failure)
            } catch let refusal as Unplayable {
                ask.log.time("\(source.name)_unplayable", 1)
                NativePremium.note("net.\(source.name).unplayable")
                throw AppFailure(message: refusal.message)
            }
        }
        throw AppFailure(message: "YouTube sent nothing this app can play. Try again.")
    }

    // MARK: Which sources are worth asking

    nonisolated func offReason(_ source: String) -> String? { health.withLock { $0[source]?.offReason(now: Date(), networkSince: networkSince()) } }
    private nonisolated func count(_ failure: SourceFailure, against source: String) {
        health.withLock { $0[source, default: .init()].failed(failure, now: Date(), networkSince: networkSince()) }
    }

    /// A 403 on one of a source's files: as a start reads it, at the end-of-file read, or in playback. It's left alone, and what it
    /// gave for other videos goes too. False if that isn't its doing: an address from before the network changed is refused whoever
    /// gave it (`answered`: when it did).
    @discardableResult nonisolated func refused(_ source: String, fromAccount: Bool, answered: Date) -> Bool {
        guard answered >= networkSince() else { return false }
        streams.forget(from: source)
        if source == CookielessSource().name { forgetVisitor(); return true }   // the visitor ID's, not the client's
        let first = offReason(source) == nil
        count(SourceFailure(.forbidden), against: source)
        if first, fromAccount { Task { @MainActor in NativePremium.revokeHealth("forbidden") } }
        return true
    }

    /// Whether a signed-in start would be asked for from here, with no helper.
    nonisolated var asksAccount: Bool {
        challenges.available() && Self.order(signedIn: true).contains { $0.asksAccount && offReason($0.name) == nil }
    }

    /// Another account, or none: what was learned with the last one goes.
    nonisolated func sessionChanged() {
        streams.clear()
        health.withLock { $0.removeAll() }
    }

    // MARK: Requests

    /// No cookie storage: an account's request carries the session's cookies in its header. (Its answers carry no `Set-Cookie`,
    /// measured; the session's rotation is `Resolver.keepSessionFresh`'s.) No redirects: those cookies go where they were sent.
    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config, delegate: NoRedirects.shared, delegateQueue: nil)
    }
    private static let current = Mutex(makeSession())
    static var session: URLSession { current.withLock { $0 } }

    static let send: Transport = { request in
        let session = session
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError where error.code == .timedOut && request.url?.host?.hasSuffix(".googlevideo.com") != true {
            retire(session)
            throw error
        }
    }

    /// A connection can go dead without a word (a router forgot it). Over HTTP/2 a session holds on to one like that, whatever times
    /// out on it (measured), so what's asked next goes out on another's.
    private static func retire(_ silent: URLSession) {
        guard current.withLock({ session in
            guard session === silent else { return false }
            session = makeSession()
            return true
        }) else { return }
        // Whoever holds it can still ask.
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { silent.finishTasksAndInvalidate() }
    }

    /// A request to YouTube's API, paced. `log`: the resolve's it's for.
    nonisolated func youTube(_ request: URLRequest, for log: ResolveLog? = nil) async throws -> Data {
        guard let url = request.url, url.scheme == "https", ["www.youtube.com", "music.youtube.com"].contains(url.host) else { throw URLError(.badURL) }
        return try await RequestPacer.youTube.run {
            let (data, status): (Data, Int)
            do { (data, status) = try await transport(request) } catch let error as URLError where error.code == .networkConnectionLost {
                // An idle connection the server had closed, after sleep say. URLSession repeats a GET by itself, but never a POST.
                (data, status) = try await transport(request)
            }
            log?[\.heard] = true
            if RequestPacer.isThrottle(status: status) { await RequestPacer.youTube.throttled() }
            guard (200..<300).contains(status), data.count < 8_000_000 else { throw URLError(.badServerResponse) }
            return data
        }
    }

    /// The status of a 2 KB read at the end of a media file: a file that wants a proof-of-origin token answers its start and then
    /// 403 (Android VR's did, from about the first megabyte), which a start never shows. Nil for no answer, or a file too short to tell.
    nonisolated func endStatus(_ url: URL, within patience: TimeInterval = 4) async -> Int? {
        guard url.scheme == "https", url.host?.hasSuffix(".googlevideo.com") == true,
              let length = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "clen" })?.value.flatMap(Int.init),
              let range = PlayerChallenge.endRange(contentLength: length) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(range, forHTTPHeaderField: "Range")
        request.timeoutInterval = patience
        return try? await transport(request).1
    }

    // MARK: The cookieless answer

    private static let visitorKey = "innertubeVisitorData", visitorProvenKey = "innertubeVisitorProvenAt"
    /// Thread-safe, though not marked Sendable.
    private nonisolated(unsafe) let defaults: UserDefaults
    /// The anonymous ID YouTube hands out with its bot check, never the account's.
    nonisolated var visitor: String? { defaults.string(forKey: Self.visitorKey) }
    /// The next cookieless answer comes with a new one.
    nonisolated func forgetVisitor() { defaults.removeObject(forKey: Self.visitorKey); defaults.removeObject(forKey: Self.visitorProvenKey) }

    /// YouTube wants a proof-of-origin token for some visitor IDs' files and not others' (one of five new ones, 2026-12-23): they
    /// answer their start and then 403. The ID is kept, so an unlucky one stopped every video partway. One 2 KB read says, for
    /// the first start with an ID and every six hours. It takes about 0.1 s; a click (`waiting`) gives it one second, and plays without.
    nonisolated func visitorIsRefused(readingEndOf url: URL, waiting: Bool) async -> Bool {
        if let proven = defaults.object(forKey: Self.visitorProvenKey) as? Date, abs(proven.timeIntervalSinceNow) < 6 * 3600 { return false }
        let status = await endStatus(url, within: waiting ? 1 : 4)
        if status == 206 || status == 200 { defaults.set(Date(), forKey: Self.visitorProvenKey) }
        return status == 403
    }

    /// The cookieless visionOS answer (`TubeCore.InnerTubePlayer`), asked for once a resolve: the TV clients' answers take their
    /// title from it, and `CookielessSource` plays it.
    nonisolated func cookieless(_ ask: MediaAsk, videoID: String) -> Task<Data, any Error> {
        ask.log.cookieless {
            // Kept in the task's demand (look-ahead's background, or a click), but not cancelled with whoever asked.
            Task {
                do { return try await self.visionOS(videoID, ask.log) } catch {
                    // A failed one isn't the next source's answer: it asks again.
                    ask.log[\.cookieless] = nil
                    throw error
                }
            }
        }
    }

    private nonisolated func visionOS(_ videoID: String, _ log: ResolveLog) async throws -> Data {
        func ask(_ visitor: String?) async throws -> Data {
            NativePremium.note("net.native.player")
            return try await youTube(Self.post(InnerTubePlayer.body(videoID: videoID), InnerTubePlayer.headers(visitorData: visitor)), for: log)
        }
        let known = visitor
        let first = try await ask(known)
        guard case .miss(.botCheck(let fresh)) = InnerTubePlayer.parse(first, videoID: videoID) else { return first }
        // A fresh visitor ID's first check is routine; one that comes again is YouTube asking us to slow down.
        if let fresh, fresh != known {
            defaults.set(fresh, forKey: Self.visitorKey)
            defaults.removeObject(forKey: Self.visitorProvenKey)
            let second = try await ask(fresh)
            guard case .miss(.botCheck) = InnerTubePlayer.parse(second, videoID: videoID) else { return second }
        }
        await RequestPacer.youTube.throttled()
        return first
    }

    static func post(_ body: Data, _ headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: InnerTubePlayer.endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        // Kept short: a slow answer here is time the helper could have been working.
        request.timeoutInterval = 4
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        return request
    }

    // MARK: Ahead of the first click

    private var connectedAt = Date.distantPast, prewarmedAt = Date.distantPast

    /// Opens the connection before a click, so the first resolve doesn't pay for TLS.
    func preconnect() async {
        guard Date().timeIntervalSince(connectedAt) > 45 else { return }
        connectedAt = Date()
        var request = URLRequest(url: URL(string: "https://www.youtube.com/generate_204")!)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 4   // one gone dead since is found before the click (`retire`)
        _ = try? await transport(request)
    }

    /// The player script current and preprocessed, and the solver holding it. With a version under an hour old and preprocessed on
    /// disk this reads nothing but UserDefaults until the solver loads it (about 0.05 s, a couple of seconds after activation). A
    /// new version costs one `base.js` (3 MB) and the 1.3 s parse, at utility priority, in a context of its own.
    func prewarm() async {
        guard Date().timeIntervalSince(prewarmedAt) > 60 else { return }
        prewarmedAt = Date()
        try? await Task.sleep(for: .seconds(2))
        // The solver holds one player at a time. The backups' file is asked for only while the first source is off.
        await prepare(offReason(PlayerSource(.tvSamsung, account: true).name) == nil ? .main : .tcl)
    }

    private var askedFor: [PlayerChallenge.PlayerFile: Date] = [:]
    /// At most every 15 seconds, however many clicks find the file missing.
    func prepare(_ file: PlayerChallenge.PlayerFile) async {
        guard Date().timeIntervalSince(askedFor[file] ?? .distantPast) > 15 else { return }
        askedFor[file] = Date()
        guard let script = try? await challenges.prepared(file) else { return }
        try? await challenges.load(script)
    }

    // MARK: The end-of-file read

    private var probing = false
    private static let probeKey = "nativePremiumProbe"

    /// Once per player version, and at least every six hours, a few seconds after a start: whether the source's files still
    /// answer to their end. A 403 sends starts the other ways for half an hour.
    func probeIfDue(_ stream: Stream, source: PlayerSource, version: String) async {
        let last = defaults.dictionary(forKey: Self.probeKey)
        if last?["version"] as? String == version, let date = last?["date"] as? Date, Date().timeIntervalSince(date) < 6 * 3600 { return }
        guard !probing, let video = stream.requested_formats?.first(where: { $0.vcodec != nil && $0.vcodec != "none" }) else { return }
        probing = true
        defer { probing = false }
        try? await Task.sleep(for: .seconds(5))
        NativePremium.note("net.\(source.name).probe")
        switch await endStatus(video.url) {
        case 206?, 200?: defaults.set(["version": version, "date": Date()], forKey: Self.probeKey)
        case 403?:
            NativePremium.note("net.\(source.name).probe_forbidden")
            refused(source.name, fromAccount: source.asksAccount, answered: stream.answeredAt)
        default: break   // no answer says nothing about the URLs
        }
    }
}

/// The player files and the solver, as the sources use them; the tests stand in for both.
struct Challenges: Sendable {
    var available: @Sendable () -> Bool
    /// A file whose preprocessed script is on disk now.
    var ready: @Sendable (PlayerChallenge.PlayerFile) async -> PlayerScripts.Current?
    /// The same, fetched and preprocessed first if need be.
    var prepared: @Sendable (PlayerChallenge.PlayerFile) async throws -> PlayerScripts.Current
    /// After a solve with this one failed: YouTube's current one, if it may help.
    var renewed: @Sendable (PlayerScripts.Current) async throws -> PlayerScripts.Current?
    var load: @Sendable (PlayerScripts.Current) async throws -> Void
    var solve: @Sendable (PlayerScripts.Current, _ n: [String], _ sig: [String]) async throws -> Solver.Answer
    var stuck: @Sendable () -> Bool

    static let live = Challenges(
        available: { Solver.source != nil && !Solver.shared.stuck },
        ready: { await PlayerScripts.shared($0).ready() },
        prepared: { try await PlayerScripts.shared($0).prepared() },
        renewed: { try await PlayerScripts.shared($0.file).refresh(replacing: $0.version) },
        load: { try await Solver.shared.prepare($0) },
        solve: { try await Solver.shared.solve($0, n: $1, sig: $2) },
        stuck: { Solver.shared.stuck })
}

/// Resolved streams with the time they stop being reusable (their signed URLs' expiry, less a margin). They're signed for the Mac's
/// public address too, so after a change of network they're handed out only once a new answer shows it's still the same. Read in the
/// same turn as a click, so not behind the engine's queue.
final class StreamCache: Sendable {
    private struct Entry { let stream: Stream, until: Date, viewer: String?; var network: Date }
    private let kept = Mutex<[String: Entry]>([:])
    private let networkSince: @Sendable () -> Date
    init(networkSince: @escaping @Sendable () -> Date) { self.networkSince = networkSince }

    subscript(key: String) -> Stream? {
        let network = networkSince()
        return kept.withLock { $0[key].flatMap { Date() < $0.until && $0.network == network ? $0.stream : nil } }
    }

    func keep(_ stream: Stream, for key: String, until: Date) {
        let now = Date(), new = entry(stream, until: until)
        kept.withLock { kept in
            // Expired answers go (each holds every format's signed URL, the description, captions and storyboards, ~100–200 KB),
            // then the soonest to expire past 32.
            kept = kept.filter { $0.value.until > now }
            if kept.count >= 32, let oldest = kept.min(by: { $0.value.until < $1.value.until })?.key { kept[oldest] = nil }
            // The Mac only slept, say: what was signed for this address before still answers.
            if let viewer = new.viewer { for key in kept.keys where kept[key]?.viewer == viewer { kept[key]?.network = new.network } }
            kept[key] = new
        }
    }
    /// From before the last quit: a newer one stays.
    func restore(_ stream: Stream, for key: String, until: Date) {
        let old = entry(stream, until: until)
        kept.withLock { if $0[key] == nil { $0[key] = old } }
    }
    private func entry(_ stream: Stream, until: Date) -> Entry {
        Entry(stream: stream, until: until, viewer: stream.requested_formats?.first.flatMap { MediaAddress.viewer($0.url) }, network: networkSince())
    }
    func forget(_ key: String) { kept.withLock { $0[key] = nil } }
    func forget(from source: String) { kept.withLock { kept in kept = kept.filter { $0.value.stream.source != source } } }
    func clear() { kept.withLock { $0.removeAll() } }
}

/// For sessions that ask one host only: a redirect is an answer, never followed.
final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = NoRedirects()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
