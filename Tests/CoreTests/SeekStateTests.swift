import Testing
import TubeCore

@Suite struct SeekStateTests {
    /// Seeks and their answers (`SeekState`): only the latest seek's answer counts, one the player gave up on is remembered for
    /// the item replacing it, and an install or a release supersedes whatever was on its way.
    @Test func seekState() {
        var seek = SeekState()
        #expect(!seek.seeking && seek.target == nil)
        let first = seek.begin(target: 30, command: 1)
        #expect(seek.seeking && seek.target == 30 && first.command == 1)
        let second = seek.begin(target: 60, command: 1)
        #expect(!seek.complete(first, finished: true) && seek.target == 60, "A superseded seek's answer changes nothing")
        #expect(seek.complete(second, finished: true) && !seek.seeking && seek.interrupted == nil)

        // The player gave up on a seek (a failing item): where it was going is where the next item lands.
        let cut = seek.begin(target: 90, command: 2)
        #expect(seek.complete(cut, finished: false) && !seek.seeking && seek.interrupted == 90)
        #expect(seek.carryPosition(current: 12) == 90)
        let later = seek.begin(target: 95, command: 2)
        #expect(seek.carryPosition(current: 12) == 95, "A seek on its way is where you are")
        #expect(seek.complete(later, finished: true) && seek.interrupted == nil && seek.carryPosition(current: 12) == 12)
        var reads = 0
        _ = seek.begin(target: 5, command: 3)
        #expect(seek.carryPosition(current: { reads += 1; return 0 }()) == 5 && reads == 0, "The playhead is read only when nothing else says")

        // An install supersedes the seek on its way and forgets an interrupted one.
        let pending = seek.begin(target: 40, command: 3)
        seek.itemInstalled()
        #expect(!seek.seeking && !seek.complete(pending, finished: true))
        let failed = seek.begin(target: 70, command: 3)
        _ = seek.complete(failed, finished: false)
        seek.itemInstalled()
        #expect(seek.interrupted == nil)
        // A release supersedes the seek on its way; an interrupted one stays until the next item goes in (as it always has).
        let cutAgain = seek.begin(target: 80, command: 4)
        _ = seek.complete(cutAgain, finished: false)
        let leaving = seek.begin(target: 85, command: 4)
        seek.itemReleased()
        #expect(!seek.seeking && !seek.complete(leaving, finished: true) && seek.interrupted == 80)
    }
}
