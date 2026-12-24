import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Finding a channel by its address or handle, for Subscribe.
@MainActor @Suite struct ChannelLookupTests {
    /// YouTube's answers, given in any order: a cancelled question still gets one.
    @MainActor final class Endpoint {
        private(set) var asked: [String] = []
        private var waiting: [Int: CheckedContinuation<Channel, any Error>] = [:]
        func find(_ query: String) async throws -> Channel {
            asked.append(query)
            let number = asked.count
            return try await withCheckedThrowingContinuation { waiting[number] = $0 }
        }
        func give(_ channel: Channel, to number: Int) { waiting.removeValue(forKey: number)!.resume(returning: channel) }
        func fail(_ number: Int) { waiting.removeValue(forKey: number)!.resume(throwing: AppFailure(message: "No such channel.")) }
    }
    let endpoint = Endpoint(), lookup: ChannelLookup
    init() { lookup = ChannelLookup(load: endpoint.find) }

    func ask(_ query: String) async {
        let number = endpoint.asked.count + 1
        lookup.query = query; lookup.find()
        await until({ endpoint.asked.count == number })
    }

    @Test func aBlankFieldAsksNothingAndASecondReturnAsksOnce() async {
        lookup.query = "  \n "; lookup.find()
        #expect(!lookup.finding)
        lookup.query = "  @first  "; lookup.find(); lookup.find()
        await until({ !endpoint.asked.isEmpty })
        #expect(endpoint.asked == ["@first"])
        endpoint.give(.sample(1), to: 1)
        await until({ !lookup.finding })
        #expect(lookup.result == .sample(1) && endpoint.asked.count == 1)
    }

    @Test func anOldAnswerNeverBecomesWhatSubscribeWouldFollow() async throws {
        await ask("@first")
        lookup.query = "@second"
        #expect(!lookup.finding && lookup.result == nil)
        await ask("@second")
        endpoint.give(.sample(1), to: 1)
        try await Task.sleep(for: .milliseconds(5))
        #expect(lookup.finding && lookup.result == nil && lookup.error == nil)
        endpoint.give(.sample(2), to: 2)
        await until({ !lookup.finding })
        #expect(lookup.result == .sample(2))
        lookup.query = "@third"
        #expect(lookup.result == nil, "typing on takes it away")
    }

    @Test func closingTheSheetDropsALateFailure() async throws {
        await ask("@first")
        lookup.cancel(); endpoint.fail(1)
        try await Task.sleep(for: .milliseconds(5))
        #expect(!lookup.finding && lookup.result == nil && lookup.error == nil)
    }

    @Test func aFailureIsSaidAndGoesWithTheNextSearch() async {
        await ask("@first")
        endpoint.fail(1)
        await until({ !lookup.finding })
        #expect(lookup.error == "No such channel." && lookup.result == nil)
        await ask("@second")
        #expect(lookup.error == nil)
        endpoint.give(.sample(2), to: 2)
        await until({ !lookup.finding })
        #expect(lookup.result == .sample(2))
    }

    @Test func aSearchUnderWayDoesNotKeepTheSheetsModel() async {
        var owned: ChannelLookup? = ChannelLookup(load: endpoint.find)
        weak let released = owned
        owned!.query = "@owned"; owned!.find()
        await until({ endpoint.asked.count == 1 })
        owned = nil
        #expect(released == nil)
        endpoint.give(.sample(1), to: 1)
    }
}
