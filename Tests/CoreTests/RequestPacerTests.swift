import Foundation
import Testing
import TubeCore

@Suite struct RequestPacerTests {
    /// The shared YouTube request pacer: its rules exactly (`PacerState`), then the actor's order and priority on a real clock.
    @Test func requestPacer() async {
        // MARK: Rules

        typealias Settings = PacerState.Settings
        var state = PacerState(settings: Settings(backgroundCap: 2, spacing: 1, jitter: 0, firstPause: 30, longestPause: 120, calm: 600))
        #expect(state.backgroundWait(now: 0) == 0, "nothing out, nothing paused: go")
        state.started(now: 0)
        #expect(state.backgroundWait(now: 0) == 1 && state.backgroundWait(now: 0.5) == 0.5, "spaced a second apart")
        #expect(state.backgroundWait(now: 1) == 0)
        state.started(now: 1)
        #expect(state.backgroundWait(now: 2) == .infinity, "at the cap, until one finishes")
        state.finished()
        #expect(state.backgroundWait(now: 2) == 0)
        state.finished(); state.finished()
        #expect(state.inFlight == 0, "an extra finish can't go below zero")
        // An interactive start (the same `started`) pushes the next background one back, never forward.
        state.started(now: 10); state.finished()
        #expect(state.backgroundWait(now: 10.5) == 0.5)

        // Pauses: 30 s, doubling while checks keep coming soon after, capped, and back to 30 after a calm stretch.
        #expect(state.throttled(now: 20) && state.pause == 30 && state.paused(now: 49) && !state.paused(now: 50))
        #expect(state.backgroundWait(now: 21) == 29, "paused, background waits for the pause")
        #expect(!state.throttled(now: 25) && state.pause == 30, "the same burst's other answers don't lengthen it")
        #expect(state.throttled(now: 60) && state.pause == 60, "soon after the last: doubled")
        #expect(state.throttled(now: 130) && state.pause == 120)
        #expect(state.throttled(now: 260) && state.pause == 120, "capped")
        #expect(state.throttled(now: 380 + 601) && state.pause == 30, "after a calm stretch it starts again from the first pause")

        var jittered = PacerState(settings: Settings(spacing: 1, jitter: 0.5))
        jittered.started(now: 0, random: 1)
        #expect(jittered.backgroundWait(now: 0) == 1.5, "jitter adds up to half the spacing")
        jittered.started(now: 0, random: 7)
        #expect(jittered.backgroundWait(now: 0) == 1.5, "a random number out of range is clamped")
        #expect(Settings(backgroundCap: 0).backgroundCap == 1 && Settings(spacing: -1).spacing == 0)

        #expect(RequestPacer.isThrottle(status: 429) && !RequestPacer.isThrottle(status: 403))
        #expect(RequestPacer.isThrottle(message: "ERROR: [youtube] abc: Sign in to confirm you’re not a bot. Use --cookies-from-browser"))
        #expect(RequestPacer.isThrottle(message: "ERROR: Unable to download API page: HTTP Error 429: Too Many Requests"))
        #expect(!RequestPacer.isThrottle(message: "ERROR: [youtube] abc: Sign in to confirm your age. This video may be inappropriate for some users."),
                     "the age check isn't a bot check")
        #expect(!RequestPacer.isThrottle(message: "ERROR: [youtube] abc: Private video"))

        // MARK: The actor, on a real clock

        final class Log: @unchecked Sendable {
            private let lock = NSLock()
            private var entries: [(String, Double)] = []
            func add(_ name: String) { lock.withLock { entries.append((name, ProcessInfo.processInfo.systemUptime)) } }
            var names: [String] { lock.withLock { entries.map(\.0) } }
            func time(_ name: String) -> Double? { lock.withLock { entries.first { $0.0 == name }?.1 } }
        }
        func background(_ pacer: RequestPacer, _ name: String, _ log: Log, until release: AsyncStream<Void>? = nil) -> Task<Void, Error> {
            Task {
                try await RequestDemand.$current.withValue(RequestDemand(.background)) {
                    try await pacer.run {
                        log.add(name)
                        if let release { for await _ in release {} }
                    }
                }
            }
        }
        func settle() async { try? await Task.sleep(nanoseconds: 30_000_000) }
        /// However long a busy Mac takes over it.
        func until(_ what: Comment, _ condition: () async -> Bool) async {
            for _ in 0..<3_000 { if await condition() { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
            Issue.record("Timed out. \(what)")
        }

        // Background in order, spaced; an interactive request goes at once past the queue.
        do {
            let pacer = RequestPacer(settings: Settings(backgroundCap: 8, spacing: 0.2, jitter: 0), random: { 0 })
            let log = Log(), began = ProcessInfo.processInfo.systemUptime
            let tasks = (0..<6).map { background(pacer, "b\($0)", log) }
            await until("they queue") { await pacer.snapshot.waiting >= 4 }
            try? await pacer.run { log.add("click") }
            for task in tasks { _ = try? await task.value }
            let names = log.names
            #expect(Set(names.filter { $0.hasPrefix("b") }).count == 6, "every background request ran")
            #expect(names.firstIndex(of: "click")! < names.count - 2, "the click didn't wait behind the queue: \(names)")
            let last = names.filter { $0.hasPrefix("b") }.compactMap(log.time).max()!
            #expect(last - began >= 0.95, "six background starts take at least five spacings")
            let counts = await pacer.snapshot.counts
            #expect(counts.interactive == 1 && counts.background == 6 && counts.waited >= 4, "\(counts)")
        }

        // The cap: background waits for a finish; interactive doesn't.
        do {
            let pacer = RequestPacer(settings: Settings(backgroundCap: 2, spacing: 0, jitter: 0))
            let log = Log()
            let gates = (0..<2).map { _ in AsyncStream<Void>.makeStream() }
            let held = gates.indices.map { background(pacer, "h\($0)", log, until: gates[$0].stream) }
            await until("two are out") { log.names.count == 2 }
            let third = background(pacer, "third", log)
            await until("at the cap the third waits") { await pacer.snapshot.waiting == 1 }
            let click = Task { try await pacer.run { log.add("click") } }
            await until("an interactive request ignores the cap") { log.names.contains("click") }
            await settle()
            #expect(!log.names.contains("third"))
            gates[0].continuation.finish()
            await until("the third starts once one finished") { log.names.last == "third" }
            gates[1].continuation.finish()
            for task in held + [third, click] { _ = try? await task.value }
        }

        // A bot check pauses background work; clicks go on; the paused queue resumes after it.
        do {
            let pacer = RequestPacer(settings: Settings(backgroundCap: 8, spacing: 0, jitter: 0, firstPause: 1, longestPause: 2))
            let log = Log()
            await pacer.throttled()
            let tripped = ProcessInfo.processInfo.systemUptime
            let waiting = background(pacer, "after", log)
            await settle()
            #expect(log.names.isEmpty, "paused")
            try? await pacer.run { log.add("click") }
            #expect(log.names == ["click"], "a click doesn't wait for the pause")
            _ = try? await waiting.value
            #expect(log.time("after")! - tripped >= 0.98, "background resumed after the pause")
            let snapshot = await pacer.snapshot
            #expect(snapshot.counts.pauses == 1 && snapshot.counts.throttles == 1 && snapshot.inFlight == 0 && snapshot.waiting == 0)
        }

        // Promotion: a click comes to need a waiting background request (look-ahead it joins): it goes at once.
        do {
            let pacer = RequestPacer(settings: Settings(firstPause: 5, longestPause: 5))
            let log = Log(), demand = RequestDemand(.background)
            await pacer.throttled()
            let joined = Task {
                try await RequestDemand.$current.withValue(demand) { try await pacer.run { log.add("joined") } }
            }
            await settle()
            #expect(log.names.isEmpty)
            await pacer.promote(demand)
            _ = try? await joined.value
            #expect(log.names == ["joined"] && demand.lane == .interactive, "promoted past a 5 s pause")
            let promoted = await pacer.snapshot.counts.promoted
            #expect(promoted == 1)
        }

        // Cancelling a waiting request takes it out of the queue, and it throws.
        do {
            let pacer = RequestPacer(settings: Settings(firstPause: 5, longestPause: 5))
            let log = Log()
            await pacer.throttled()
            let cancelled = background(pacer, "never", log)
            await settle()
            cancelled.cancel()
            var threw = false
            do { try await cancelled.value } catch { threw = error is CancellationError }
            #expect(threw && log.names.isEmpty)
            await settle()
            let left = await pacer.snapshot.waiting
            #expect(left == 0)
        }

        // An operation's error passes through, and its slot is given back.
        do {
            let pacer = RequestPacer(settings: Settings(backgroundCap: 1, spacing: 0))
            struct Failed: Error {}
            var caught = false
            do { let _: Void = try await pacer.run { throw Failed() } } catch { caught = error is Failed }
            #expect(caught)
            let out = await pacer.snapshot.inFlight
            #expect(out == 0)
        }

        // What an interactive request costs at the gate while a long background queue sits paused: the click's overhead.
        do {
            let pacer = RequestPacer(settings: Settings(backgroundCap: 2, spacing: 0.05, firstPause: 60, longestPause: 60))
            await pacer.throttled()
            let log = Log()
            let parked = (0..<200).map { background(pacer, "p\($0)", log) }
            await settle()
            var samples: [Double] = []
            for _ in 0..<500 {
                let start = ProcessInfo.processInfo.systemUptime
                try? await pacer.run {}
                samples.append(ProcessInfo.processInfo.systemUptime - start)
            }
            samples.sort()
            let median = samples[samples.count / 2], p99 = samples[samples.count * 99 / 100]
            #expect(median < 0.02, "an interactive request waited at the gate: \(median) s")
            print(String(format: "request pacer: an interactive request's gate with 200 background requests paused: median %.1f µs, p99 %.1f µs", median * 1e6, p99 * 1e6))
            for task in parked { task.cancel() }
            for task in parked { _ = try? await task.value }
            #expect(log.names.isEmpty)
        }
    }
}
