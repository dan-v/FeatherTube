import Foundation
import Testing
import TubeCore

@Suite struct FeedSectionTests {
    @Test func feedSections() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 29, hour: 9))!
        func video(_ id: String, hoursAgo: Double?) -> FeedVideo {
            FeedVideo(id: id, title: id, channelID: "", channelTitle: "", duration: nil,
                      timestamp: hoursAgo.map { now.timeIntervalSince1970 - $0 * 3600 })
        }
        let sections = FeedSections.group([video("a", hoursAgo: 1), video("b", hoursAgo: 8.9), video("c", hoursAgo: 9.1),
                                           video("d", hoursAgo: 30), video("e", hoursAgo: 100), video("f", hoursAgo: 24 * 20),
                                           video("g", hoursAgo: 24 * 40), video("h", hoursAgo: nil)], now: now, calendar: calendar)
        #expect(sections.map(\.title) == ["Today", "Yesterday", "This week", "This month", "Earlier"])
        #expect(sections.map { $0.videos.map(\.id) } == [["a", "b"], ["c", "d"], ["e"], ["f"], ["g", "h"]],
                     "Midnight separates Today from Yesterday; undated videos sort into Earlier")
        #expect(FeedSections.group([], now: now, calendar: calendar).isEmpty)
    }
}
