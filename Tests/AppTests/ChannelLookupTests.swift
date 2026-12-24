import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Finding a channel by its address or handle, for Subscribe.
@MainActor @Suite struct ChannelLookupTests {
    /// YouTube's answers, given in any order: a cancelled question still gets one.
    @MainActor final class Endpoint {
        private(set) var asked: [String] = [], answers: [Answer<Channel>] = []
        func find(_ query: String) async throws -> Channel {
            let answer = Answer<Channel>()
            asked.append(query); answers.append(answer)
            return try await answer()
        }
    }
    let endpoint = Endpoint(), lookup: ChannelLookup, refusal = AppFailure(message: "No such channel.")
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
        endpoint.answers[0].give(.sample(1))
        await until({ !lookup.finding })
        #expect(lookup.result == .sample(1) && endpoint.asked.count == 1)
    }

    @Test func anOldAnswerNeverBecomesWhatSubscribeWouldFollow() async {
        await ask("@first")
        lookup.query = "@second"
        #expect(!lookup.finding && lookup.result == nil)
        await ask("@second")
        await endpoint.answers[0].giveLate(.sample(1))
        #expect(lookup.finding && lookup.result == nil && lookup.error == nil)
        endpoint.answers[1].give(.sample(2))
        await until({ !lookup.finding })
        #expect(lookup.result == .sample(2))
        lookup.query = "@third"
        #expect(lookup.result == nil, "typing on takes it away")
    }

    @Test func closingTheSheetDropsALateFailure() async {
        await ask("@first")
        lookup.cancel()
        await endpoint.answers[0].failLate(refusal)
        #expect(!lookup.finding && lookup.result == nil && lookup.error == nil)
    }

    @Test func aFailureIsSaidAndGoesWithTheNextSearch() async {
        await ask("@first")
        endpoint.answers[0].fail(refusal)
        await until({ !lookup.finding })
        #expect(lookup.error == "No such channel." && lookup.result == nil)
        await ask("@second")
        #expect(lookup.error == nil)
        endpoint.answers[1].give(.sample(2))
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
        endpoint.answers[0].give(.sample(1))
    }
}
