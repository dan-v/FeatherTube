import Foundation
import TubeCore

/// Shares stream resolution with a foreground click, then warms the opening indexes while demand remains.
@MainActor
enum PlaybackPrefetch {
    @MainActor private final class Preparation {
        let url: URL
        let resolver = Resolver()
        let started = Date()
        var pointer = false
        var presses: Set<UUID> = []
        var queue = false
        var task: Task<Void, Never>?
        var resolving = true
        var playbackClaims = 0
        var waiters: [UUID: CheckedContinuation<Stream, Error>] = [:]
        /// Look-ahead and the queue are background at the YouTube pacer; a pointer or a press is someone about to click. When
        /// someone comes to wait on a background one (a click joins it, a press or the pointer lands on it), it's promoted.
        var demand: RequestDemand?

        init(url: URL) { self.url = url }

        func promote() {
            guard let demand, demand.lane == .background else { return }
            Task { await RequestPacer.youTube.promote(demand) }
        }

        func deliver(_ result: Result<Stream, Error>) {
            let pending = waiters
            waiters.removeAll()
            for waiter in pending.values { waiter.resume(with: result) }
        }
    }

    private static var inFlight: [String: Preparation] = [:]
    private static var guesses = GuessLimit()
    /// Resolves and index reads at once. The pointer's newest takes the place of its oldest.
    private static let atOnce = 2
    private static var backoff = RetryBackoff()

    static func noteResolved() { backoff.recordSuccess("helper") }

    /// The checks: an entry's lane at the pacer and whether a click waits on it.
    static func state(_ key: String) -> (lane: RequestDemand.Lane?, urgent: Bool)? {
        inFlight[key].map { ($0.demand?.lane, $0.resolver.urgency.isRaised) }
    }

    static func cancelAll() {
        for key in Array(inFlight.keys) { cancel(key) }
    }

    /// Returns nil if there is no pending resolution. Canceling a click releases only its own demand.
    /// `promoting`: someone at the screen waits (only an interactive demand promotes; background work joining stays background).
    /// `urgent`: a click waits, so the resolve stops waiting for what a click wouldn't (`Resolver.urgency`).
    static func join(_ key: String, promoting: Bool = true, urgent: Bool = false) async throws -> Stream? {
        try Task.checkCancellation()
        guard let entry = inFlight[key], entry.resolving else { return nil }
        // A click waiting on look-ahead's resolve mustn't wait at the pacer behind other background work.
        if promoting, RequestDemand.lane == .interactive { entry.promote() }
        if urgent { entry.resolver.urgency.raise() }
        let id = UUID()
        let stream: Stream = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else { entry.waiters[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor in
                guard let entry = inFlight[key], let waiter = entry.waiters.removeValue(forKey: id) else { return }
                waiter.resume(throwing: CancellationError())
                cancelIfUnused(key, entry)
            }
        }
        try Task.checkCancellation()
        return stream
    }

    /// Reserve an existing resolve or index warmup before the UI cancels speculative demand.
    static func claimForPlayback(_ key: String) -> (@MainActor () -> Void)? {
        guard let entry = inFlight[key] else { return nil }
        entry.playbackClaims += 1
        entry.promote()
        return {
            guard inFlight[key] === entry else { return }
            entry.playbackClaims -= 1
            cancelIfUnused(key, entry)
        }
    }

    static func cancelPointerStarted(_ url: URL) {
        for (key, entry) in inFlight.filter({ $0.value.url == url }) {
            entry.pointer = false
            cancelIfUnused(key, entry)
        }
    }

    static func cancelQueueStarted(_ url: URL) {
        for (key, entry) in inFlight.filter({ $0.value.url == url }) {
            entry.queue = false
            cancelIfUnused(key, entry)
        }
    }

    static func prepareForPress(_ url: URL, height: Int, av1: Bool) -> (@MainActor () -> Void)? {
        let press = UUID()
        let key = Resolver.playbackCacheKey(url, height: height, av1: av1)
        start(url, height: height, av1: av1, fromPointer: true, press: press)
        guard let entry = inFlight[key], entry.presses.contains(press) else { return nil }
        return {
            guard inFlight[key] === entry, entry.presses.remove(press) != nil else { return }
            cancelIfUnused(key, entry)
        }
    }

    private static func cancelIfUnused(_ key: String, _ entry: Preparation) {
        if !entry.pointer, entry.presses.isEmpty, !entry.queue, entry.waiters.isEmpty, entry.playbackClaims == 0 { cancel(key) }
    }

    private static func cancel(_ key: String) {
        guard let entry = inFlight.removeValue(forKey: key) else { return }
        entry.task?.cancel()
        entry.resolver.cancel()
        entry.deliver(.failure(CancellationError()))
    }

    static func resolveSubscription(_ url: URL, height: Int, av1: Bool) async throws -> Stream? {
        try Task.checkCancellation()
        let key = Resolver.playbackCacheKey(url, height: height, av1: av1)
        if let cached = Resolver.cachedPlayback(key) { return cached }
        start(url, height: height, av1: av1, subscription: true)
        return try await join(key, promoting: false)
    }

    static func start(_ url: URL, height: Int, av1: Bool, fromPointer: Bool = false, subscription: Bool = false, press: UUID? = nil) {
        let key = Resolver.playbackCacheKey(url, height: height, av1: av1)
        if let entry = inFlight[key] {
            guard !subscription else { return }
            if let press { entry.presses.insert(press) }
            else if fromPointer { entry.pointer = true } else { entry.queue = true }
            if press != nil || fromPointer { entry.promote() }
            return
        }
        let cached = Resolver.cachedPlayback(key)
        if let cached {
            guard !subscription, IndexedMedia.isCached(cached) == false else { return }
            // A queued video can use a slot held by a pointer guess, even when only its indexes need work.
            guard makeRoom(subscription: false, fromPointer: fromPointer, preservesQueue: true) else { return }
            let entry = Preparation(url: url)
            entry.pointer = fromPointer && press == nil
            if let press { entry.presses.insert(press) }
            entry.queue = !fromPointer
            entry.resolving = false
            inFlight[key] = entry
            entry.task = Task { @MainActor in
                defer { if inFlight[key] === entry { inFlight[key] = nil } }
                await IndexedMedia.warm(cached)
            }
            return
        }
        guard backoff.allows("helper") else { return }
        guard !fromPointer || press != nil || guesses.allows(),
              makeRoom(subscription: subscription, fromPointer: fromPointer) else { return }
        let entry = Preparation(url: url)
        entry.pointer = fromPointer && press == nil
        if let press { entry.presses.insert(press) }
        entry.queue = !fromPointer && !subscription
        // Signed in, every one of these tries the account's answer from this process first (`PlayerSource`), Premium included. On a
        // miss, a pointer or a press may be a click a moment away: it takes the cookieless answer as a click does. Look-ahead and the
        // queue have time, so they wait for the helper and start in Premium.
        entry.resolver.nativeFirst = fromPointer || press != nil
        entry.demand = fromPointer || press != nil ? nil : RequestDemand(.background)
        inFlight[key] = entry
        entry.task = Task { @MainActor in
            defer { if inFlight[key] === entry { inFlight[key] = nil } }
            do {
                let stream = try await RequestDemand.$current.withValue(entry.demand) {
                    try await entry.resolver.resolvePlayback(url, height: height, av1: av1)
                }
                try Task.checkCancellation()
                noteResolved()
                entry.resolving = false
                entry.deliver(.success(stream))
                if !Task.isCancelled, entry.pointer || !entry.presses.isEmpty || entry.queue || entry.playbackClaims > 0 { await IndexedMedia.warm(stream) }
            } catch {
                // The network being down says nothing about the next hover, once it's back.
                // A private, removed or members-only video fails on its own; backing off for it would stop every hover preview
                // and look-ahead for a minute or more (seen: one private video in Latest's first row ended all previews after it).
                if !Task.isCancelled, !(error is CancellationError), !Self.failsOnlyThisVideo(error), !FailureMessage.isConnectionFailure(error) { backoff.recordFailure("helper") }
                entry.deliver(.failure(error))
            }
        }
    }

    static func failsOnlyThisVideo(_ error: Error) -> Bool {
        FailureMessage.Kind(message: FailureMessage.summary(error.localizedDescription)).videoSpecific
    }

    private static func makeRoom(subscription: Bool, fromPointer: Bool, preservesQueue: Bool = false) -> Bool {
        guard inFlight.count >= atOnce else { return true }
        guard !subscription, !(fromPointer && preservesQueue) else { return false }
        let candidates = inFlight.filter {
            $0.value.presses.isEmpty && $0.value.waiters.isEmpty && $0.value.playbackClaims == 0
                && (!(fromPointer || preservesQueue) || !$0.value.queue)
        }
        guard let oldest = candidates.min(by: { $0.value.started < $1.value.started }) else { return false }
        cancel(oldest.key)
        return true
    }
}
