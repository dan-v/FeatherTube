import Testing
@testable import TestSupport
@testable import FeatherTube

@MainActor @Suite struct BriefNoticeTests {
    @Test func theLastOneShowsAndGoesByItself() async throws {
        let notice = BriefNotice<Int>(lasting: .milliseconds(300))
        notice.show(1)
        try await Task.sleep(for: .milliseconds(100))
        let last = ContinuousClock.now
        notice.show(2)
        #expect(notice.value == 2)
        await until({ notice.value == nil })
        #expect(ContinuousClock.now - last >= .milliseconds(300), "in its own time, not what was left of the first one's")
        notice.show(3); notice.show(nil)
        #expect(notice.value == nil)
    }
}
