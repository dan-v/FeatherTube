import Foundation
import Testing
import TubeCore

@Suite struct PremiumHealthTests {
    @Test func premiumHealth() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var health = PremiumHealth()
        #expect(health.warning(now: start) == nil)
        for minute in 0..<3 { health.failed("sabr", at: start.addingTimeInterval(Double(minute) * 60)) }
        #expect(health.warning(now: start) == nil, "three in a row isn't enough to say")
        health.failed("error", at: start.addingTimeInterval(240))
        guard let warning = health.warning(now: start.addingTimeInterval(300)) else { Issue.record("four in a row is"); return }
        #expect(warning.count == 4 && warning.reason == "sabr" && warning.since == start, "the most frequent reason, from the first")
        #expect(health.warning(now: start.addingTimeInterval(4 * 86_400)) == nil, "not seen for days: not current")
        health.served(at: start.addingTimeInterval(400))
        #expect(health.warning(now: start.addingTimeInterval(500)) == nil, "one answer with the formats clears it")
        for minute in 0..<20 { health.failed("forbidden", at: start.addingTimeInterval(1000 + Double(minute))) }
        #expect(health.outcomes.count == 12 && health.warning(now: start.addingTimeInterval(2000))?.count == 12, "kept to the last twelve")
        // Answered, then refused every time (a 403 on its addresses): each answer becomes the failure, and four make a break.
        var refused = PremiumHealth()
        for cycle in 0..<4 {
            refused.served(at: start.addingTimeInterval(Double(cycle) * 1800))
            refused.revoke("forbidden", at: start.addingTimeInterval(Double(cycle) * 1800 + 60))
        }
        #expect(refused.outcomes.count == 4 && refused.warning(now: start.addingTimeInterval(7000))?.reason == "forbidden")
        var twice = PremiumHealth()
        twice.failed("sabr", at: start); twice.revoke("forbidden", at: start)
        #expect(twice.outcomes.map(\.failure) == ["sabr", "forbidden"], "a revoke after a failure adds, never removes one")
        // Kept across launches as JSON.
        let data = try! JSONEncoder().encode(health)
        #expect(try! JSONDecoder().decode(PremiumHealth.self, from: data) == health)
        #expect(PremiumHealth.describe("sabr").contains("format") && !PremiumHealth.describe("odd").contains("odd"))
    }
}
