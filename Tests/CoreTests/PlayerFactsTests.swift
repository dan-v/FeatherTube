import Testing
import TubeCore

@Suite struct PlayerFactsTests {
    /// The player's phase and the predicates that cross its concerns (`PlayerFacts`): every phase, and the order they're decided in.
    @Test func playerFacts() {
        func facts(_ change: (inout PlayerFacts) -> Void) -> PlayerFacts { var f = PlayerFacts(); change(&f); return f }
        /// An item that's playing well: ready, its first frame on screen, wanted.
        let playing = facts { $0.hasItem = true; $0.itemReady = true; $0.hasFirstFrame = true; $0.hasDisplayFrame = true; $0.wantsToPlay = true; $0.av = .playing }
        /// The same, paused by the person.
        let paused = facts { $0 = playing; $0.wantsToPlay = false; $0.av = .paused }

        // Every phase.
        #expect(PlayerPhase.derive(PlayerFacts()) == .idle)
        #expect(PlayerPhase.derive(facts { $0.loading = true }) == .resolving)
        #expect(PlayerPhase.derive(facts { $0.failed = true }) == .failed, "An open that failed before any item")
        #expect(PlayerPhase.derive(facts { $0.hasItem = true; $0.wantsToPlay = true }) == .preparing)
        #expect(PlayerPhase.derive(facts { $0 = playing; $0.av = .waiting(.minimizeStalls) }) == .buffering)
        #expect(PlayerPhase.derive(playing) == .playing)
        #expect(PlayerPhase.derive(paused) == .paused)
        #expect(PlayerPhase.derive(facts { $0 = paused; $0.ended = true }) == .ended)
        #expect(PlayerPhase.derive(facts { $0 = playing; $0.failed = true }) == .failed)

        // The order. With no item an open under way outranks an old failure (the failure is cleared as it starts anyway).
        #expect(PlayerPhase.derive(facts { $0.loading = true; $0.failed = true }) == .resolving)
        // A failure over the end; the end over a first frame still to come; no first frame over waiting.
        #expect(PlayerPhase.derive(facts { $0 = playing; $0.ended = true; $0.failed = true }) == .failed)
        #expect(PlayerPhase.derive(facts { $0.hasItem = true; $0.wantsToPlay = true; $0.ended = true }) == .ended)
        #expect(PlayerPhase.derive(facts { $0.hasItem = true; $0.wantsToPlay = true; $0.av = .waiting(nil) }) == .preparing)
        // Paused with no first frame yet is just paused: nothing is on its way.
        #expect(PlayerPhase.derive(facts { $0.hasItem = true }) == .paused)
        // A seek on its way buffers only while it should play; paused, a seek is still paused.
        #expect(PlayerPhase.derive(facts { $0 = playing; $0.seeking = true; $0.av = .paused }) == .buffering)
        #expect(PlayerPhase.derive(facts { $0 = paused; $0.seeking = true }) == .paused)
        // Waiting buffers whatever the reason, and even paused (AVPlayer says so before its rate is set).
        #expect(PlayerPhase.derive(facts { $0 = paused; $0.av = .waiting(.other) }) == .buffering)
        // An old item still in while the next video resolves shows the old item's phase (the Floating Player keeps it).
        #expect(PlayerPhase.derive(facts { $0 = playing; $0.loading = true }) == .playing)

        // Busy, and waiting for a picture.
        let busy: [PlayerPhase: Bool] = [.idle: false, .resolving: true, .preparing: true, .buffering: true, .playing: false, .paused: false, .ended: false, .failed: false]
        for (phase, expected) in busy { #expect(phase.isBusy == expected, "isBusy \(phase)") }
        #expect(PlayerPhase.resolving.waitsForPicture(hasItem: false, frameHeld: false))
        #expect(PlayerPhase.resolving.waitsForPicture(hasItem: false, frameHeld: true), "No item: nothing is held")
        #expect(!PlayerPhase.resolving.waitsForPicture(hasItem: true, frameHeld: false), "The old item plays on while the next resolves")
        #expect(PlayerPhase.buffering.waitsForPicture(hasItem: true, frameHeld: false))
        #expect(!PlayerPhase.buffering.waitsForPicture(hasItem: true, frameHeld: true), "A held frame has its own sign")
        #expect(!PlayerPhase.preparing.waitsForPicture(hasItem: true, frameHeld: true))
        #expect(!PlayerPhase.paused.waitsForPicture(hasItem: true, frameHeld: false))

        // The stage takes over from the hero only with a frame on screen that won't move, and a picture at all.
        #expect(playing.readyForStageHandoff)
        #expect(!facts { $0 = playing; $0.hasDisplayFrame = false }.readyForStageHandoff, "Ready without a surface isn't a frame on screen")
        #expect(!facts { $0 = playing; $0.seeking = true }.readyForStageHandoff)
        #expect(!facts { $0 = playing; $0.loading = true }.readyForStageHandoff)
        #expect(!facts { $0 = playing; $0.audioOnlyInstalled = true }.readyForStageHandoff)

        // A stall on the network: only a stall or a rate being judged, and only while it should play and nothing else explains it.
        let stalled = facts { $0 = playing; $0.av = .waiting(.minimizeStalls) }
        #expect(stalled.stalledOnNetwork)
        #expect(facts { $0 = stalled; $0.av = .waiting(.evaluatingRate) }.stalledOnNetwork)
        #expect(!facts { $0 = stalled; $0.av = .waiting(.other) }.stalledOnNetwork)
        #expect(!facts { $0 = stalled; $0.av = .waiting(nil) }.stalledOnNetwork)
        #expect(!facts { $0 = stalled; $0.av = .paused }.stalledOnNetwork && !playing.stalledOnNetwork)
        for spoil in [\PlayerFacts.loading, \.ended, \.failed, \.itemFailed] {
            #expect(!facts { $0 = stalled; $0[keyPath: spoil] = true }.stalledOnNetwork, "No stall while \(spoil)")
        }
        #expect(!facts { $0 = stalled; $0.wantsToPlay = false }.stalledOnNetwork, "Paused, waiting isn't a stall")
    }
}
