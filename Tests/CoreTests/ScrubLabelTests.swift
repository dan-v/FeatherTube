import Testing
import TubeCore

@Suite struct ScrubLabelTests {
    /// What a progress line says about a point on it (`ScrubLabel`), the same for the transport's preview and the Floating Player's label.
    @Test func scrubLabel() {
        #expect(ScrubLabel.time(65, duration: 600, live: false) == "1:05")
        #expect(ScrubLabel.time(3725, duration: 7200, live: false) == "1:02:05")
        // Live: how far behind the edge, and at the edge (within 15 s) just LIVE.
        #expect(ScrubLabel.time(475, duration: 600, live: true) == "−2:05 behind live")
        #expect(ScrubLabel.time(590, duration: 600, live: true) == "LIVE")
        #expect(PlaybackTime.clock(position: 65, duration: 600, live: false) == "1:05 / 10:00")
        #expect(PlaybackTime.clock(position: 65, duration: 0, live: false) == "", "No length yet, no clock")
        // A swipe's offset, rounded to the second, with a real minus sign.
        #expect(ScrubLabel.offset(70.4, from: 5) == "+1:05" && ScrubLabel.offset(5, from: 35) == "−0:30" && ScrubLabel.offset(5, from: 5) == "+0:00")
        #expect(ScrubLabel.sponsor("sponsor", skips: true) == "Sponsor · skips" && ScrubLabel.sponsor("intro and sponsor", skips: false) == "Intro and sponsor")
        #expect(ScrubLabel.text(seconds: 65, duration: 600, live: false) == "1:05")
        #expect(ScrubLabel.text(seconds: 65, duration: 600, live: false, chapter: "Intro") == "1:05 · Intro")
        #expect(ScrubLabel.text(seconds: 65, duration: 600, live: false, chapter: "Intro", sponsor: "sponsor") == "1:05 · sponsor", "A sponsor segment's name beats the chapter's")
        #expect(ScrubLabel.text(seconds: 65, duration: 600, live: false, from: 5, chapter: "Intro") == "1:05  +1:00 · Intro")
        #expect(ScrubLabel.text(seconds: 475, duration: 600, live: true, from: 465) == "−2:05 behind live  +0:10")
    }
}
