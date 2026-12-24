import Foundation
import Testing
import TubeCore

@Suite struct ViewLogicTests {
    @Test func viewLogic() {
        #expect(PlaybackTime.format(0) == "0:00" && PlaybackTime.format(59.9) == "0:59" && PlaybackTime.format(61) == "1:01")
        #expect(PlaybackTime.format(3599) == "59:59" && PlaybackTime.format(3661) == "1:01:01" && PlaybackTime.format(36_000) == "10:00:00")
        #expect(PlaybackTime.format(.nan) == "0:00" && PlaybackTime.format(.infinity) == "0:00" && PlaybackTime.format(-5) == "0:00")

        let helper = "WARNING: skipped\nERROR: [youtube] abcdefghijk: This channel does not exist"
        #expect(FailureMessage.pageSummary(helper) == "This page doesn’t exist on YouTube.")
        #expect(FailureMessage.pageSummary("ERROR: Unable to download webpage: <urlopen error [Errno 8] nodename nor servname provided, or not known>") == FailureMessage.unreachable)
        #expect(FailureMessage.pageSummary("ERROR: [youtube:tab] x: YouTube said: Sign in again") == "Sign in again")
        #expect(FailureMessage.pageSummary("\n  \nNetwork lost\n") == "Network lost")
        #expect(FailureMessage.pageSummary(String(repeating: "x", count: 900)).count == 400)
    }
}
