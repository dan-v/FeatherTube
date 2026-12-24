import Foundation
import Testing
import TubeCore

@Suite struct RecoveryTests {
    /// Recovering from a failure or a stall: the once-per-window ledger (`RecoveryLedger`), what waits (`RecoveryWait`), and where
    /// each failure goes (`FailureRoute`).
    @Test func recovery() {
        // Once per window per video (6c3da79); a reused stream resolved afresh counts; another video starts clean.
        let start = Date(timeIntervalSince1970: 1_000_000)
        var ledger = RecoveryLedger()
        #expect(ledger.claim("a", now: start, window: 120) == true, "The first failure recovers")
        #expect(!ledger.canClaim("a", now: start + 119, window: 120) && !ledger.claim("a", now: start + 119, window: 120), "Not again within the window")
        #expect(ledger.claim("b", now: start + 1, window: 120) == true, "Another video has its own")
        #expect(ledger.claim("a", now: start + 120, window: 120) == true, "Again once it's passed: a long video can outlive its URLs")
        ledger.note("c", now: start)
        #expect(!ledger.canClaim("c", now: start + 10, window: 120), "A reused stream resolved afresh was this window's recovery")
        #expect(ledger.retryDelay("c", now: start + 10, window: 120, settle: 1) == 110, "A retry waits out the window")
        #expect(ledger.retryDelay("c", now: start + 200, window: 120, settle: 5) == 5 && ledger.retryDelay("z", now: start, window: 120, settle: 1) == 1,
                     "…or only lets the connection settle")
        ledger.reset()
        #expect(ledger.canClaim("a", now: start + 121, window: 120) && ledger.canClaim("c", now: start + 11, window: 120))

        // What waits: a stall's patience, then listening; a stall that ends lets go of both, and a failure's listening stays.
        let idle = RecoveryWait.none
        #expect(idle.stallChanged(stalled: true, streaming: true) == .stallPatience)
        #expect(idle.stallChanged(stalled: true, streaming: false) == .none, "A file doesn't wait for the network")
        #expect(idle.stallChanged(stalled: false, streaming: true) == .none)
        #expect(RecoveryWait.stallPatience.stallChanged(stalled: true, streaming: true) == .stallPatience, "Patience isn't restarted")
        #expect(RecoveryWait.stallPatience.stallChanged(stalled: false, streaming: true) == .none, "AVPlayer carried on by itself")
        #expect(RecoveryWait.stallPatience.patienceEnded(stillStalled: true) == .listening(stall: true))
        #expect(RecoveryWait.stallPatience.patienceEnded(stillStalled: false) == .none)
        #expect(RecoveryWait.listening(stall: false).patienceEnded(stillStalled: true) == .listening(stall: false))
        #expect(RecoveryWait.listening(stall: true).stallChanged(stalled: true, streaming: true) == .listening(stall: true))
        #expect(RecoveryWait.listening(stall: true).stallChanged(stalled: false, streaming: true) == .none, "The stall's listening ends with it")
        #expect(RecoveryWait.listening(stall: false).stallChanged(stalled: false, streaming: true) == .listening(stall: false),
                     "A failure's listening isn't a stall's to end")
        #expect(RecoveryWait.listening(stall: false).stallChanged(stalled: true, streaming: true) == .listening(stall: false),
                     "Already listening: no patience on top")

        // An open's failure. Every combination of the facts that route it, against the rules spelled out once more.
        var claims = 0
        for bits in 0..<(1 << 13) {
            func bit(_ n: Int) -> Bool { bits & (1 << n) != 0 }
            var f = FailureRoute.OpenFailure()
            f.refused = bit(0); f.superseded = bit(12)
            f.decoding = bit(1); f.av1Retryable = bit(2); f.connectionFailure = bit(3); f.resolved = bit(4)
            f.switching = bit(5); f.keptSelectionPlaysOn = bit(6); f.hasItem = bit(7); f.itemIsFailed = bit(7) && bit(8); f.ended = bit(9)
            f.wantsToPlay = bit(10); f.queue = bit(11)
            let claimable = bits % 3 != 0
            var asked = false
            let route = FailureRoute.open(f, claimable: { asked = true; return claimable }())
            let unreachable = !f.decoding && f.connectionFailure
            let expected: FailureRoute
            if f.decoding && f.av1Retryable { expected = .retryWithoutAV1 }
            else if !f.decoding && !unreachable && f.resolved && claimable { expected = .reresolve }
            else {
                let queueAdvance = f.queue && f.ended
                let shown = FailureRoute.Shown(rollsBack: f.switching, restoresKept: f.keptSelectionPlaysOn, stopsFailedItem: f.hasItem && f.itemIsFailed,
                                               goesOn: f.queue && f.refused && !f.superseded)
                expected = unreachable && (f.wantsToPlay || queueAdvance) && (!f.hasItem || f.itemIsFailed || queueAdvance) ? .waitForNetwork(shown) : .show(shown)
            }
            #expect(route == expected, "Open failure \(f): \(route), expected \(expected)")
            #expect(asked == (!(f.decoding && f.av1Retryable) && !f.decoding && !unreachable && f.resolved),
                         "The window is asked about only when a resolve afresh is next in line")
            if asked { claims += 1 }
        }
        #expect(claims > 0)
        // The cases the history is about, by name.
        var spinner = FailureRoute.OpenFailure(); spinner.resolved = true; spinner.hasItem = true; spinner.itemIsFailed = true
        #expect(FailureRoute.open(spinner, claimable: false) == .show(.init(stopsFailedItem: true)),
                     "The failed item still in, its recovery spent: paused, not a spinner for good")
        var floating = FailureRoute.OpenFailure(); floating.keptSelectionPlaysOn = true; floating.hasItem = true; floating.wantsToPlay = true
        floating.connectionFailure = true
        #expect(FailureRoute.open(floating, claimable: true) == .show(.init(restoresKept: true)),
                     "A failed click in the Floating Player: its video has its menus back, and plays on rather than waiting")
        var next = FailureRoute.OpenFailure(); next.queue = true; next.ended = true; next.hasItem = true; next.connectionFailure = true
        #expect(FailureRoute.open(next, claimable: true) == .waitForNetwork(.init()), "The queue's next video waits for the network")
        next.connectionFailure = false; next.refused = true
        #expect(FailureRoute.open(next, claimable: true) == .show(.init(goesOn: true)), "One YouTube won't play doesn't stop the queue")
        next.superseded = true
        #expect(FailureRoute.open(next, claimable: true) == .show(.init()), "Paused meanwhile: nothing starts by itself")
        var cold = FailureRoute.OpenFailure(); cold.connectionFailure = true; cold.wantsToPlay = true
        #expect(FailureRoute.open(cold, claimable: true) == .waitForNetwork(.init()),
                     "Couldn't connect: one more try if the path is up, or once it is")
        #expect(cold.waitsForNetwork && next.waitsForNetwork && !floating.waitsForNetwork, "A slow server has less time only where it's asked again")
        var decodedAgain = FailureRoute.OpenFailure(); decodedAgain.decoding = true; decodedAgain.resolved = true
        #expect(FailureRoute.open(decodedAgain, claimable: true) == .show(.init()), "H.264 failing too isn't resolved again")

        // The playing item's failure.
        for bits in 0..<32 {
            func bit(_ n: Int) -> Bool { bits & (1 << n) != 0 }
            var lostAsked = false, claimAsked = false
            let route = FailureRoute.item(decoding: bit(0), av1Retryable: bit(1), wantsToPlay: bit(2),
                                          lostConnection: { lostAsked = true; return bit(3) }(), claimable: { claimAsked = true; return bit(4) }())
            let expected: FailureRoute = bit(0) && bit(1) ? .retryWithoutAV1
                : !bit(0) && bit(2) && bit(3) ? .waitForNetwork(.init())
                : !bit(0) && bit(4) ? .reresolve : .show(.init())
            #expect(route == expected, "Item failure \(bits): \(route)")
            #expect(lostAsked == (!(bit(0) && bit(1)) && !bit(0) && bit(2)), "The item's log is read only when it decides")
            #expect(claimAsked == (!(bit(0) && bit(1)) && !bit(0) && !(bit(2) && bit(3))), "Waiting for the network first doesn't spend the window")
        }
    }
}
