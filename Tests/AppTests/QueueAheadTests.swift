import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Up Next's next video is prepared near the end of this one, and only while it's still what comes next. No player: what's playing is
/// said here.
@MainActor @Suite struct QueueAheadTests {
    let preferences = FakePreferences(), ahead: QueueAhead, log = Log()
    let second = FeedVideo.sample(2), third = FeedVideo.sample(3)
    var one: String { FeedVideo.sample(1).id }

    final class Log { var facts = QueueAhead.Facts(), prepared: [String] = [], cancelled: [URL] = [], allowed = true }

    init() {
        ahead = QueueAhead(preferences)
        ahead.facts = { [log] in log.facts }
        ahead.prepare = { [log] video in
            guard log.allowed else { return false }
            log.prepared.append(video.id); return true
        }
        ahead.cancel = { [log] in log.cancelled.append($0) }
        log.facts = .init(next: second, videoID: one, duration: 600, position: { 560 })
    }
    func at(_ seconds: Double) { log.facts.position = { seconds } }

    @Test func aboutFortyFiveSecondsBeforeTheEnd() {
        #expect(QueueAhead.moment(in: 600) == 555 && QueueAhead.moment(in: 60) == 30, "never before the middle")
        at(554); ahead.refresh()
        #expect(log.prepared.isEmpty)
        ahead.refresh(atMoment: true)
        #expect(log.prepared == [second.id], "the player says it's time, whatever its clock reads")
        at(580); ahead.refresh()
        #expect(log.prepared == [second.id] && log.cancelled.isEmpty, "once")
    }

    @Test func notBeforeTheItemIsReadyOrWithoutALength() {
        for duration in [nil, .nan, .infinity, 0] as [Double?] {
            log.facts.duration = duration
            ahead.refresh(atMoment: true)
        }
        #expect(log.prepared.isEmpty)
    }

    @Test func itFollowsUpNext() {
        ahead.refresh()
        log.facts.next = third; ahead.refresh()
        #expect(log.prepared == [second.id, third.id] && log.cancelled == [second.url])
        // Moved back from the end: what's ready is still what comes next.
        at(10); ahead.refresh()
        #expect(log.cancelled == [second.url])
        log.facts.next = nil; ahead.refresh()
        #expect(log.cancelled == [second.url, third.url])
    }

    @Test func whatCouldntBePreparedIsTriedAgain() {
        log.allowed = false; ahead.refresh()
        log.allowed = true; ahead.refresh()
        #expect(log.prepared == [second.id])
    }

    @Test func aWishToStopLetsItGo() {
        ahead.refresh()
        ahead.stopsAfterThis = true
        #expect(log.cancelled.count == 1)
        ahead.stopsAfterThis = false
        ahead.stopsAfterID = one
        #expect(log.prepared.count == 2 && log.cancelled.count == 2 && ahead.stops(at: one))
        ahead.stopsAfterID = second.id
        #expect(log.prepared.count == 3, "that one still plays")
        ahead.continues = false
        #expect(log.cancelled.count == 3)
    }

    @Test func goingOnIsRemembered() {
        #expect(ahead.continues && QueueAhead(preferences).continues)
        ahead.continues = false
        #expect(!QueueAhead(preferences).continues)
    }

    @Test func anEndUsesUpWhatStoppedThere() {
        ahead.stopsAfterThis = true; ahead.stopsAfterID = second.id
        ahead.ended(one)
        #expect(!ahead.stopsAfterThis && ahead.stopsAfterID == second.id)
        ahead.ended(second.id)
        #expect(ahead.stopsAfterID == nil)
    }

    @Test func aStopGoesWithAVideoThatIsntComing() {
        ahead.stopsAfterThis = true; ahead.stopsAfterID = second.id
        ahead.opened(third.id) { _ in true }
        #expect(ahead.stopsAfterID == second.id, "still in Up Next")
        ahead.opened(second.id) { _ in false }
        #expect(ahead.stopsAfterID == second.id, "it's the one playing")
        ahead.opened(third.id) { _ in false }
        #expect(ahead.stopsAfterID == nil && ahead.stopsAfterThis, "the other wish is for whichever plays")
    }

    @Test func openingWhatWasPreparedKeepsIt() {
        ahead.refresh()
        ahead.letGo(unless: second.url)
        #expect(log.cancelled.isEmpty)
        ahead.letGo()
        #expect(log.cancelled == [second.url])
    }
}
