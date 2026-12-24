import Foundation
import Synchronization
import Testing
import TubeCore

/// The one gate for requests to YouTube: its rules exactly (`PacerState`), then who goes through it, and when.
@Suite struct RequestPacerTests {
    typealias Settings = PacerState.Settings

    // MARK: Rules

    @Test func backgroundRequestsKeepApartAndUnderTheCap() {
        var state = PacerState(settings: Settings(backgroundCap: 2, spacing: 1, jitter: 0))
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
        #expect(Settings(backgroundCap: 0).backgroundCap == 1 && Settings(spacing: -1).spacing == 0)
    }

    @Test func jitterAddsUpToItsShareOfTheSpacing() {
        var state = PacerState(settings: Settings(spacing: 1, jitter: 0.5))
        state.started(now: 0, random: 1)
        #expect(state.backgroundWait(now: 0) == 1.5)
        state.started(now: 0, random: 7)
        #expect(state.backgroundWait(now: 0) == 1.5, "a random number out of range is clamped")
    }

    @Test func pausesDoubleWhileChecksKeepComing() {
        var state = PacerState(settings: Settings(firstPause: 30, longestPause: 120, calm: 600))
        #expect(state.throttled(now: 20) && state.pause == 30 && state.paused(now: 49) && !state.paused(now: 50))
        #expect(state.backgroundWait(now: 21) == 29)
        #expect(!state.throttled(now: 25) && state.pause == 30, "the same burst's other answers don't lengthen it")
        #expect(state.throttled(now: 60) && state.pause == 60, "soon after the last: doubled")
        #expect(state.throttled(now: 130) && state.pause == 120)
        #expect(state.throttled(now: 260) && state.pause == 120, "capped")
        #expect(state.throttled(now: 380 + 601) && state.pause == 30, "after a calm stretch it starts again from the first pause")
    }

    @Test func onlyYouTubesAskingToSlowDownIsAThrottle() {
        #expect(RequestPacer.isThrottle(status: 429) && !RequestPacer.isThrottle(status: 403))
        #expect(RequestPacer.isThrottle(message: "ERROR: [youtube] abc: Sign in to confirm you’re not a bot. Use --cookies-from-browser"))
        #expect(RequestPacer.isThrottle(message: "ERROR: Unable to download API page: HTTP Error 429: Too Many Requests"))
        #expect(!RequestPacer.isThrottle(message: "ERROR: [youtube] abc: Sign in to confirm your age. This video may be inappropriate for some users."),
                "the age check isn't a bot check")
        #expect(!RequestPacer.isThrottle(message: "ERROR: [youtube] abc: Private video"))
    }

    // MARK: Who goes, and when

    /// A gate whose clock moves only when the test says so: what isn't due stays, however long a busy Mac takes. Once it's due, the gate's own
    /// timer lets it through.
    final class Gate: Sendable {
        final class Clock: Sendable { let now = Mutex(0.0) }
        private let clock = Clock(), names = Mutex<[String]>([])
        let pacer: RequestPacer
        init(_ settings: Settings = Settings()) { pacer = RequestPacer(settings: settings, clock: { [clock] in clock.now.withLock { $0 } }, random: { 0 }) }

        /// Who has gone through, in order.
        var gone: [String] { names.withLock { $0 } }
        var waiting: Int { get async { await pacer.snapshot.waiting } }
        func pass(_ seconds: Double) { clock.now.withLock { $0 += seconds } }

        func click(sourceLocation: SourceLocation = #_sourceLocation) async {
            let request = Task { try await pacer.run { names.withLock { $0.append("a click") } } }
            await until("a click goes at once", sourceLocation: sourceLocation) { self.gone.contains("a click") }
            request.cancel()
        }
        /// Returns once it's through, or in the queue behind the ones before it. It's out until `answer` ends.
        @discardableResult
        func background(_ name: String, _ demand: RequestDemand = RequestDemand(.background), until answer: AsyncStream<Void>? = nil) async -> Task<Void, any Error> {
            let queued = await pacer.snapshot.counts.waited
            let request = Task {
                try await RequestDemand.$current.withValue(demand) {
                    try await pacer.run {
                        names.withLock { $0.append(name) }
                        if let answer { for await _ in answer {} }
                    }
                }
            }
            await until("\(name) arrives") { if self.gone.contains(name) { true } else { await self.pacer.snapshot.counts.waited > queued } }
            return request
        }
    }
    static func until(_ what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool) async {
        for _ in 0..<3_000 { if await condition() { return }; try? await Task.sleep(for: .milliseconds(5)) }
        Issue.record("Timed out. \(what)", sourceLocation: sourceLocation)
    }

    @Test func backgroundRequestsGoInOrderAndApartAndOnlyAClickPastThem() async {
        let gate = Gate(Settings(spacing: 0.01, jitter: 0))
        for name in ["first", "second", "third"] { await gate.background(name) }
        await gate.click()
        var order = ["first", "a click"]
        #expect(gate.gone == order)
        gate.pass(0.01)
        await gate.background("a newcomer")
        for next in ["second", "third", "a newcomer"] {
            order.append(next)
            await Self.until("\(next) goes, by itself") { gate.gone == order }
            gate.pass(0.01)
        }
        let counts = await gate.pacer.snapshot.counts
        #expect(counts.interactive == 1 && counts.background == 4 && counts.waited == 3, "\(counts)")
    }

    @Test func atTheCapTheNextWaitsForAnAnswerAndAClickDoesNot() async {
        let gate = Gate(Settings(backgroundCap: 2, spacing: 0)), first = AsyncStream<Void>.makeStream(), second = AsyncStream<Void>.makeStream()
        await gate.background("first", until: first.stream)
        await gate.background("second", until: second.stream)
        await gate.background("third")
        await gate.click()
        #expect(gate.gone == ["first", "second", "a click"])
        #expect(await gate.waiting == 1)
        first.continuation.finish()
        await Self.until("the third goes") { gate.gone.last == "third" }
        second.continuation.finish()
        await Self.until("every slot is given back") { await gate.pacer.snapshot.inFlight == 0 }
    }

    @Test func aBotCheckHoldsBackgroundRequestsAndNotAClick() async {
        let gate = Gate(Settings(spacing: 0, firstPause: 0.02))
        await gate.pacer.throttled(); await gate.pacer.throttled()
        await gate.background("after")
        await gate.click()
        #expect(gate.gone == ["a click"])
        let paused = await gate.pacer.snapshot
        #expect(paused.waiting == 1 && paused.pausedFor == 0.02 && paused.counts.throttles == 2 && paused.counts.pauses == 1)
        gate.pass(0.02)
        await Self.until("it goes on by itself") { gate.gone == ["a click", "after"] }
    }

    /// Look-ahead that a click comes to wait for.
    @Test func whatAClickJoinsGoesAtOnce() async {
        let gate = Gate(), joined = RequestDemand(.background)
        await gate.pacer.throttled()
        let other = await gate.background("another")
        await gate.background("joined", joined)
        await gate.pacer.promote(joined)
        await Self.until("it goes") { !gate.gone.isEmpty }
        #expect(gate.gone == ["joined"] && joined.lane == .interactive, "past the pause, and the one before it")
        let left = await gate.pacer.snapshot
        #expect(left.waiting == 1 && left.counts.promoted == 1)
        other.cancel()
    }

    @Test func aCancelledRequestLeavesTheQueue() async throws {
        let gate = Gate()
        await gate.pacer.throttled()
        let request = await gate.background("never")
        request.cancel()
        await Self.until("it leaves") { await gate.waiting == 0 }
        try #require(await gate.waiting == 0)
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(gate.gone.isEmpty)
    }

    @Test func anErrorPassesThroughAndGivesItsSlotBack() async {
        struct Failed: Error {}
        let gate = Gate()
        await #expect(throws: Failed.self) { try await gate.pacer.run { throw Failed() } }
        #expect(await gate.pacer.snapshot.inFlight == 0)
    }
}
