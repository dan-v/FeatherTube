import Foundation
import Testing
import TubeCore

@Suite struct PrefetchPolicyTests {
    @Test func prefetchPolicy() {
        typealias C = PrefetchPolicy.Conditions
        #expect(PrefetchPolicy.allows(.browsing, C()))
        for busy in [C(starved: true), C(slowNetwork: true)] {
            #expect(!PrefetchPolicy.allows(.browsing, busy), "a guess leaves a struggling network to what's playing")
            #expect(PrefetchPolicy.allows(.queue, busy), "the next queued video is no guess")
        }
        for blocked in [C(lowPower: true), C(hot: true), C(expensiveNetwork: true), C(constrainedNetwork: true)] {
            #expect(!PrefetchPolicy.allows(.browsing, blocked))
            #expect(!PrefetchPolicy.allows(.queue, blocked))
        }

        var backoff = RetryBackoff(base: 60, limit: 240)
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(backoff.allows("latest", now: start))
        backoff.recordFailure("latest", now: start)
        #expect(!backoff.allows("latest", now: start.addingTimeInterval(59)))
        #expect(backoff.allows("latest", now: start.addingTimeInterval(60)))
        #expect(backoff.allows("home", now: start), "pages back off separately")
        backoff.recordFailure("latest", now: start)
        #expect(!backoff.allows("latest", now: start.addingTimeInterval(119)), "the wait doubles")
        for _ in 0..<40 { backoff.recordFailure("latest", now: start) }
        #expect(backoff.allows("latest", now: start.addingTimeInterval(240)), "the wait is capped")
        backoff.recordSuccess("latest")
        #expect(backoff.allows("latest", now: start))
    }

    @Test func guessesAreBoundedPerMinute() {
        var limit = GuessLimit()
        let start = Date(timeIntervalSince1970: 1_000)
        func allowed(_ seconds: Double) -> Bool { limit.allows(now: start.addingTimeInterval(seconds)) }
        let first = (0..<GuessLimit.perMinute).map { allowed(Double($0)) }
        #expect(first.allSatisfy { $0 })
        let answers = [allowed(59), allowed(60.5), allowed(60.6)]
        #expect(answers == [false, true, false], "one more once the oldest is a minute old")
    }
}
