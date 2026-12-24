import Foundation

/// Who a request to YouTube is for, set for a stretch of work with `RequestDemand.$current.withValue(...)` and read by
/// `RequestPacer` at each request. Nothing set is interactive: a click, a search, a page you opened. Background is work nobody is
/// waiting on yet: look-ahead, the Fresh for you row. A background demand someone comes to wait on (a click joining look-ahead's
/// resolve) is promoted, and its request that's waiting goes at once.
public final class RequestDemand: @unchecked Sendable {
    public enum Lane: Sendable { case interactive, background }
    @TaskLocal public static var current: RequestDemand?

    private let lock = NSLock()
    private var value: Lane
    public init(_ lane: Lane) { value = lane }
    public var lane: Lane { lock.withLock { value } }
    func markInteractive() { lock.withLock { value = .interactive } }
    /// The lane of whatever runs now.
    public static var lane: Lane { current?.lane ?? .interactive }
}

/// The pacer's bookkeeping, apart from time and waiting, so its rules can be checked exactly. Times are seconds on one clock.
public struct PacerState: Sendable {
    public struct Settings: Sendable {
        /// Background requests start only while fewer than this many requests of either kind are out.
        public var backgroundCap: Int
        /// Background requests start at least this far apart (after any request), plus up to `jitter` of it at random.
        public var spacing: Double
        public var jitter: Double
        /// A bot check or a 429 holds background requests this long, doubling while they keep coming, up to `longestPause`.
        public var firstPause: Double
        public var longestPause: Double
        /// A check this long after the last pause ended starts again from `firstPause`.
        public var calm: Double
        public init(backgroundCap: Int = 8, spacing: Double = 0.025, jitter: Double = 0.5, firstPause: Double = 30,
                    longestPause: Double = 600, calm: Double = 600) {
            self.backgroundCap = max(1, backgroundCap); self.spacing = max(0, spacing); self.jitter = max(0, jitter)
            self.firstPause = max(0, firstPause); self.longestPause = max(self.firstPause, longestPause); self.calm = max(0, calm)
        }
    }

    public let settings: Settings
    public private(set) var inFlight = 0
    /// The earliest a background request may start.
    private(set) var nextBackground = -Double.infinity
    private(set) var pausedUntil = -Double.infinity
    /// The length of the current (or last) pause.
    public private(set) var pause = 0.0

    public init(settings: Settings = Settings()) { self.settings = settings }

    /// 0: a background request may start now. Positive: seconds until it may (spacing or a pause). Infinity: at the cap, until
    /// one finishes.
    public func backgroundWait(now: Double) -> Double {
        let until = max(nextBackground, pausedUntil)
        if until > now { return until - now }
        return inFlight >= settings.backgroundCap ? .infinity : 0
    }

    public func paused(now: Double) -> Bool { now < pausedUntil }

    /// A request of either kind started. `random` in 0...1 picks the jitter.
    public mutating func started(now: Double, random: Double = 0) {
        inFlight += 1
        nextBackground = max(nextBackground, now + settings.spacing * (1 + settings.jitter * min(max(random, 0), 1)))
    }

    public mutating func finished() { inFlight = max(0, inFlight - 1) }

    /// YouTube asked us to slow down (a bot check, a 429). False when a pause is already running: the other answers of the burst
    /// that caused it don't lengthen it.
    @discardableResult
    public mutating func throttled(now: Double) -> Bool {
        guard now >= pausedUntil else { return false }
        let soonAfterLast = pause > 0 && now - pausedUntil < settings.calm
        pause = soonAfterLast ? min(pause * 2, settings.longestPause) : settings.firstPause
        pausedUntil = now + pause
        return true
    }
}

/// One gate for every request this app sends to YouTube's own hosts (InnerTube, RSS, the watch page, the helper's runs), since
/// its bot checks are per IP and set off by bursts. An interactive request never waits: it starts at once, whatever is queued or
/// paused. Background requests wait their turn, first in first out: while fewer than `backgroundCap` requests are out, spaced
/// apart, and not during a pause, which a bot check, a "Sign in to confirm you're not a bot" or a 429 starts (30 s, doubling while
/// they keep coming, up to 10 minutes). Cancelling a waiting request takes it out of the queue.
/// The defaults allow background work about 30 requests a second, 8 out at once. Before it, signed-out Latest alone sent 32 at
/// once (16 channels, each a browse and an RSS read), a few hundred in two or three seconds for 100–200 channels. Nobody has
/// measured where YouTube's threshold is; these numbers trade a slower background refresh for never bursting.
public actor RequestPacer {
    public static let youTube = RequestPacer()

    public struct Counts: Sendable, Equatable {
        public var interactive = 0, background = 0, waited = 0, promoted = 0, throttles = 0, pauses = 0
    }

    private var state: PacerState
    private struct Waiter {
        let id: Int
        let demand: RequestDemand
        let continuation: CheckedContinuation<Void, Error>
    }
    private var waiting: [Waiter] = []
    private var nextID = 0
    private var wake: Task<Void, Never>?
    private let clock: @Sendable () -> Double
    private let random: @Sendable () -> Double
    public private(set) var counts = Counts()

    public init(settings: PacerState.Settings = PacerState.Settings(),
                clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
                random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }) {
        state = PacerState(settings: settings)
        self.clock = clock
        self.random = random
    }

    /// Runs one request under the current task's demand (`RequestDemand.current`).
    public nonisolated(nonsending) func run<T>(_ operation: () async throws -> T) async throws -> T {
        try await enter(RequestDemand.current)
        do {
            let value = try await operation()
            await leave()
            return value
        } catch {
            await leave()
            throw error
        }
    }

    /// `session.data(for:)` through the pacer; a 429 starts a pause.
    public nonisolated func data(_ session: URLSession, for request: URLRequest) async throws -> (Data, URLResponse) {
        try await run {
            let answer = try await session.data(for: request)
            if (answer.1 as? HTTPURLResponse).map({ Self.isThrottle(status: $0.statusCode) }) == true { await throttled() }
            return answer
        }
    }

    public static func isThrottle(status: Int) -> Bool { status == 429 }

    /// YouTube's words for "too many requests from here", in the helper's output or an error: the bot check (not the age check,
    /// which also starts "Sign in to confirm"), its rate limit and HTTP 429.
    public static func isThrottle(message: String) -> Bool {
        let lower = message.lowercased()
        return FailureMessage.saysBotCheck(message) || lower.contains("http error 429") || lower.contains("too many requests")
            || FailureMessage.saysRateLimited(message)
    }

    /// YouTube answered with a bot check or a 429.
    public func throttled() {
        counts.throttles += 1
        if state.throttled(now: clock()) { counts.pauses += 1 }
        schedule()
    }

    /// Someone now waits on this demand: its requests, and any of them queued, go as interactive ones do.
    public func promote(_ demand: RequestDemand) {
        guard demand.lane == .background else { return }
        demand.markInteractive()
        pump()
    }

    /// For the harness and the checks.
    public var snapshot: (inFlight: Int, waiting: Int, pausedFor: Double, counts: Counts) {
        let now = clock()
        return (state.inFlight, waiting.count, max(0, state.pausedUntil - now), counts)
    }

    private func enter(_ demand: RequestDemand?) async throws {
        guard let demand, demand.lane == .background else {
            state.started(now: clock(), random: random())
            counts.interactive += 1
            return
        }
        if waiting.isEmpty, state.backgroundWait(now: clock()) == 0 {
            state.started(now: clock(), random: random())
            counts.background += 1
            return
        }
        nextID += 1
        let id = nextID
        counts.waited += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                waiting.append(Waiter(id: id, demand: demand, continuation: continuation))
                schedule()
            }
        } onCancel: {
            Task { await self.cancelWaiting(id) }
        }
    }

    private func leave() {
        state.finished()
        pump()
    }

    private func cancelWaiting(_ id: Int) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(throwing: CancellationError())
        schedule()
    }

    /// Starts what may start now: promoted waiters wherever they are, then background ones in order.
    private func pump() {
        while let index = waiting.firstIndex(where: { $0.demand.lane == .interactive }) {
            let waiter = waiting.remove(at: index)
            state.started(now: clock(), random: random())
            counts.promoted += 1
            waiter.continuation.resume()
        }
        while !waiting.isEmpty, state.backgroundWait(now: clock()) == 0 {
            let waiter = waiting.removeFirst()
            state.started(now: clock(), random: random())
            counts.background += 1
            waiter.continuation.resume()
        }
        schedule()
    }

    /// A timer for the next start that only time allows (spacing, a pause). At the cap a finished request pumps instead.
    private func schedule() {
        wake?.cancel(); wake = nil
        guard !waiting.isEmpty else { return }
        let wait = state.backgroundWait(now: clock())
        if wait == 0 { pump(); return }
        guard wait.isFinite else { return }
        wake = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000) + 1_000_000)
            guard !Task.isCancelled else { return }
            await self?.pump()
        }
    }
}
