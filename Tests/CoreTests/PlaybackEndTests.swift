import Testing
import TubeCore

@Suite struct PlaybackEndTests {
    /// What an item's end does (`PlaybackEnd`): which ends aren't ones, a live stream's edge, the loop, and the video's end with what
    /// it uses up and whether the queue follows; then the queue's step from a download, and the two "at the end" rules.
    @Test func playbackEnd() {
        let playing = PlaybackEnd.Facts(duration: 180, wantsToPlay: true, continuesQueue: true)
        let finish = PlaybackEnd.finish(.init(consumesStops: true, pauses: true, continues: true))
        #expect(PlaybackEnd.decide(playing, time: 179.8) == finish, "The end, playing on with the queue")
        #expect(PlaybackEnd.decide(playing, time: .nan) == finish, "No time to go by: the notification says it")

        // A live stream's "end" is its edge, caught up with: back behind it, only playing and with nothing opening.
        let live = PlaybackEnd.Facts(live: true, liveEdge: 3_600, duration: .nan, wantsToPlay: true)
        #expect(PlaybackEnd.decide(live, time: 3_599) == .liveEdge(edge: 3_600))
        var paused = live; paused.wantsToPlay = false
        var opening = live; opening.loading = true
        var noWindow = live; noWindow.liveEdge = nil
        var endless = live; endless.liveEdge = .infinity
        for facts in [paused, opening, noWindow, endless] { #expect(PlaybackEnd.decide(facts, time: 0) == .ignore) }

        // Not an end: a seek back from it is on its way, or playback isn't within half a second of it.
        var reads = 0
        var seekingBack = playing; seekingBack.seekTarget = 60
        #expect(PlaybackEnd.decide(seekingBack, time: { reads += 1; return 180 }()) == .ignore && reads == 0, "A seek back wins, without reading the time")
        var seekingToEnd = playing; seekingToEnd.seekTarget = 179.7
        #expect(PlaybackEnd.decide(seekingToEnd, time: 179.8) == finish, "A seek into the last half second is still the end")
        #expect(PlaybackEnd.decide(playing, time: 120) == .ignore, "Not near the end yet")
        #expect(PlaybackEnd.decide(playing, time: 179.5) == finish && PlaybackEnd.decide(playing, time: 179.49) == .ignore)

        // Ended already: a second notification (or a stall on the last frame after it) does nothing.
        var ended = playing; ended.ended = true
        #expect(PlaybackEnd.decide(ended, time: 180) == .ignore)

        // The loop's section runs to the end: it wraps, and nothing ends.
        var looping = playing; looping.loopEndsWithVideo = true
        #expect(PlaybackEnd.decide(looping, time: 180) == .wrapLoop)
        looping.ended = true
        #expect(PlaybackEnd.decide(looping, time: 180) == .ignore, "Ended wins over the loop")

        // The stops are used up by the video's own end; each keeps the queue from following.
        var stopAfter = playing; stopAfter.stopsAfterThisVideo = true
        var upNextStop = playing; upNextStop.queueStopsHere = true
        var off = playing; off.continuesQueue = false
        var pausedEnd = playing; pausedEnd.wantsToPlay = false
        for facts in [stopAfter, upNextStop, off, pausedEnd] {
            #expect(PlaybackEnd.decide(facts, time: 180) == .finish(.init(consumesStops: true, pauses: true, continues: false)))
        }
        // An old item's end while the next video opens (the Floating Player keeps it): its end, but it uses up no stop, leaves the
        // player to the open and starts no queue.
        var outgoing = stopAfter; outgoing.loading = true
        #expect(PlaybackEnd.decide(outgoing, time: 180) == .finish(.init(consumesStops: false, pauses: false, continues: false)))
        var outgoingQueue = playing; outgoingQueue.loading = true
        #expect(PlaybackEnd.decide(outgoingQueue, time: 180) == .finish(.init(consumesStops: false, pauses: false, continues: false)))

        // At the end for Play (within 0.05 s), and a stall on the last frame (within 0.25 s), only with a known duration.
        #expect(PlaybackEnd.isAtEnd(time: 179.96, duration: 180) && !PlaybackEnd.isAtEnd(time: 179.9, duration: 180))
        #expect(!PlaybackEnd.isAtEnd(time: 0, duration: 0) && !PlaybackEnd.isAtEnd(time: .nan, duration: 180) && !PlaybackEnd.isAtEnd(time: 10, duration: .nan))
        #expect(PlaybackEnd.stalledAtLastFrame(time: 179.8, duration: 180) && !PlaybackEnd.stalledAtLastFrame(time: 179.7, duration: 180))
        #expect(!PlaybackEnd.stalledAtLastFrame(time: 0, duration: 0) && !PlaybackEnd.stalledAtLastFrame(time: 3_600, duration: .infinity))
    }
}
