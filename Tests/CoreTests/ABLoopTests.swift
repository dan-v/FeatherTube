import Testing
import TubeCore

@Suite struct ABLoopTests {
    @Test func loop() {
        var loop = ABLoop()
        #expect(loop.isOff && loop.range == nil)
        loop.mark(at: 10)
        #expect(!loop.isOff && loop.range == nil, "only a start so far")
        loop.mark(at: 10.2)
        #expect(loop.range == nil, "too short to be a loop")
        loop.mark(at: 20)
        #expect(loop.range == 10.0..<20.0)
        loop.mark(at: 15)
        #expect(loop.isOff, "the third press turns it off")

        loop.mark(at: 30); loop.mark(at: 5)
        #expect(loop.range == 5.0..<30.0, "an earlier second mark swaps them")

        var menu = ABLoop()
        menu.setEnd(40)
        #expect(menu.range == 0.0..<40.0, "an end alone loops from the beginning")
        menu.setStart(39.9)
        #expect(menu.range == nil && menu.start == 39.9, "a start past the end drops the end")
        menu.setEnd(10)
        #expect(menu.range == nil, "an end before the start is ignored")
        menu.setEnd(50)
        #expect(menu.range == 39.9..<50.0)
        menu.setStart(.nan); menu.setEnd(.infinity)
        #expect(menu.range == 39.9..<50.0)

        var skipping = ABLoop()
        skipping.setStart(10); skipping.setEnd(20)
        #expect(skipping.landing(skippingFrom: 15, to: 25) == 10, "a skip through the end goes round")
        #expect(skipping.landing(skippingFrom: 15, to: 18) == 18)
        #expect(skipping.landing(skippingFrom: 21, to: 30) == 30, "already outside: not its business")
        #expect(ABLoop().landing(skippingFrom: 15, to: 25) == 25)

        #expect(skipping.endsWithVideo(duration: 20.3) && !skipping.endsWithVideo(duration: 100))
        #expect(!ABLoop().endsWithVideo(duration: 20))
        // A section starting inside a segment plays it; one that only overlaps its end doesn't hold it open.
        var inside = ABLoop(); inside.setStart(320); inside.setEnd(380)
        #expect(inside.keepsPlaying(306..<394) && !inside.keepsPlaying(330..<394) && !ABLoop().keepsPlaying(0..<10))
    }
}
