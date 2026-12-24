import Foundation
import Testing
import TubeCore

/// Recovering from a failure or a stall: once a window for each video (`RecoveryLedger`), what's waited for (`RecoveryWait`), and where each
/// failure goes (`FailureRoute`).
@Suite struct RecoveryTests {
    let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func aVideoRecoversOnceAWindow() {
        var ledger = RecoveryLedger()
        #expect(ledger.claim("a", now: start, window: 120) == true)
        #expect(!ledger.canClaim("a", now: start + 119, window: 120) && !ledger.claim("a", now: start + 119, window: 120))
        #expect(ledger.claim("b", now: start + 1, window: 120) == true, "another video has its own")
        #expect(ledger.claim("a", now: start + 120, window: 120) == true, "again once it's passed: a long video can outlive its URLs")
        ledger.note("c", now: start)
        #expect(!ledger.canClaim("c", now: start + 10, window: 120), "a reused stream resolved afresh was this window's recovery")
        ledger.reset()
        #expect(ledger.canClaim("a", now: start + 121, window: 120) && ledger.canClaim("c", now: start + 11, window: 120))
    }

    @Test func aRetryWaitsOutTheWindowOrLetsTheConnectionSettle() {
        var ledger = RecoveryLedger()
        ledger.note("a", now: start)
        #expect(ledger.retryDelay("a", now: start + 10, window: 120, settle: 1) == 110)
        #expect(ledger.retryDelay("a", now: start + 200, window: 120, settle: 5) == 5 && ledger.retryDelay("b", now: start, window: 120, settle: 1) == 1)
    }

    /// Patience, then listening. A stall that ends lets go of both, and a failure's listening stays.
    @Test func whatAStallWaitsFor() {
        let idle = RecoveryWait.none
        #expect(idle.stallChanged(stalled: true, streaming: true) == .stallPatience)
        #expect(idle.stallChanged(stalled: true, streaming: false) == .none, "a file doesn't wait for the network")
        #expect(idle.stallChanged(stalled: false, streaming: true) == .none)
        #expect(RecoveryWait.stallPatience.stallChanged(stalled: true, streaming: true) == .stallPatience, "patience isn't restarted")
        #expect(RecoveryWait.stallPatience.stallChanged(stalled: false, streaming: true) == .none, "AVPlayer carried on by itself")
        #expect(RecoveryWait.stallPatience.patienceEnded(stillStalled: true) == .listening(stall: true))
        #expect(RecoveryWait.stallPatience.patienceEnded(stillStalled: false) == .none)
        #expect(RecoveryWait.listening(stall: false).patienceEnded(stillStalled: true) == .listening(stall: false))
        #expect(RecoveryWait.listening(stall: true).stallChanged(stalled: true, streaming: true) == .listening(stall: true))
        #expect(RecoveryWait.listening(stall: true).stallChanged(stalled: false, streaming: true) == .none, "the stall's listening ends with it")
        #expect(RecoveryWait.listening(stall: false).stallChanged(stalled: false, streaming: true) == .listening(stall: false), "a failure's isn't a stall's to end")
        #expect(RecoveryWait.listening(stall: false).stallChanged(stalled: true, streaming: true) == .listening(stall: false), "nor is there patience on top")
    }

    // MARK: Where an open's failure goes

    /// An open's failure with these facts true of it. `claimable`: whether the window's recovery is left; with no answer here, it isn't to be asked.
    private func open(_ facts: WritableKeyPath<FailureRoute.OpenFailure, Bool>..., claimable: Bool? = nil) -> FailureRoute {
        var failure = FailureRoute.OpenFailure()
        for fact in facts { failure[keyPath: fact] = true }
        return FailureRoute.open(failure, claimable: answer(claimable, "the recovery"))
    }
    private func answer(_ given: Bool?, _ question: String) -> Bool {
        if given == nil { Issue.record("Asked about \(question), which doesn't decide this one") }
        return given ?? true
    }

    @Test func aCodecThatCannotBeDecodedIsReplacedOnce() {
        #expect(open(\.decoding, \.av1Retryable, \.resolved, \.wantsToPlay) == .retryWithoutAV1)
        #expect(open(\.decoding, \.resolved, \.wantsToPlay) == .show(.init()), "H.264 failing too isn't resolved again")
        #expect(open(\.decoding, \.connectionFailure, \.wantsToPlay) == .show(.init()), "nor does it wait for the network")
    }

    @Test func aStreamThatFailedIsResolvedAfreshOnceAWindow() {
        #expect(open(\.resolved, \.av1Retryable, claimable: true) == .reresolve)
        #expect(open(\.resolved, \.hasItem, \.itemIsFailed, claimable: false) == .show(.init(stopsFailedItem: true)),
                "the failed item still in, its recovery spent: paused, not a spinner for good")
        #expect(open(\.wantsToPlay) == .show(.init()), "a video that never resolved would only fail the same way")
    }

    @Test func whatCouldNotConnectWaitsForTheNetwork() {
        #expect(open(\.connectionFailure, \.wantsToPlay) == .waitForNetwork(.init()))
        #expect(open(\.connectionFailure, \.wantsToPlay, \.resolved) == .waitForNetwork(.init()), "resolving afresh would need it too")
        #expect(open(\.connectionFailure) == .show(.init()), "paused: nobody is waiting")
        #expect(open(\.connectionFailure, \.wantsToPlay, \.hasItem, \.itemIsFailed) == .waitForNetwork(.init(stopsFailedItem: true)))
        #expect(open(\.connectionFailure, \.wantsToPlay, \.hasItem, \.keptSelectionPlaysOn) == .show(.init(restoresKept: true)),
                "a failed click in the Floating Player: its video has its menus back, and plays on")
    }

    @Test func theQueuesNextVideoWaitsForTheNetworkOverTheOneThatEnded() {
        #expect(open(\.connectionFailure, \.queue, \.ended, \.hasItem) == .waitForNetwork(.init()))
        #expect(open(\.connectionFailure, \.queue, \.hasItem) == .show(.init()))
        #expect(open(\.connectionFailure, \.ended, \.hasItem) == .show(.init()), "a click over it while paused isn't the queue's")
    }

    @Test func theQueueGoesOnPastAVideoYouTubeWontPlay() {
        #expect(open(\.refused, \.queue, \.ended, \.hasItem) == .show(.init(goesOn: true)))
        #expect(open(\.refused, \.queue, \.ended, \.hasItem, \.superseded) == .show(.init()), "paused meanwhile: nothing starts by itself")
        #expect(open(\.refused, \.wantsToPlay) == .show(.init()), "one that was clicked says why")
    }

    /// Its first try gets less time where there's a second.
    @Test func aSlowServerHasLessTimeOnlyWhereItIsAskedAgain() {
        func waits(_ facts: WritableKeyPath<FailureRoute.OpenFailure, Bool>...) -> Bool {
            var failure = FailureRoute.OpenFailure()
            for fact in facts { failure[keyPath: fact] = true }
            return failure.waitsForNetwork
        }
        #expect(waits(\.wantsToPlay) && waits(\.queue, \.ended, \.hasItem) && waits(\.wantsToPlay, \.hasItem, \.itemIsFailed))
        #expect(!waits() && !waits(\.wantsToPlay, \.hasItem) && !waits(\.queue, \.hasItem))
    }

    @Test func aFailedSwitchGivesTheMenusBack() {
        #expect(open(\.switching, \.hasItem) == .show(.init(rollsBack: true)))
        #expect(open(\.switching, \.hasItem, \.itemIsFailed, \.connectionFailure, \.wantsToPlay)
                == .waitForNetwork(.init(rollsBack: true, stopsFailedItem: true)))
    }

    // MARK: Where the playing item's goes

    /// What has no answer here isn't to be asked: reading the item's log takes a moment, and waiting for the network comes before the recovery.
    private func item(decoding: Bool = false, av1Retryable: Bool = false, wantsToPlay: Bool = true, lostConnection: Bool? = nil, claimable: Bool? = nil) -> FailureRoute {
        FailureRoute.item(decoding: decoding, av1Retryable: av1Retryable, wantsToPlay: wantsToPlay,
                          lostConnection: answer(lostConnection, "the item's log"), claimable: answer(claimable, "the recovery"))
    }

    @Test func thePlayingItemsFailure() {
        #expect(item(decoding: true, av1Retryable: true) == .retryWithoutAV1)
        #expect(item(decoding: true) == .show(.init()), "H.264 failing too isn't resolved again")
        #expect(item(lostConnection: true) == .waitForNetwork(.init()))
        #expect(item(av1Retryable: true, lostConnection: false, claimable: true) == .reresolve)
        #expect(item(lostConnection: false, claimable: false) == .show(.init()))
        #expect(item(wantsToPlay: false, claimable: true) == .reresolve, "paused, it doesn't wait for the network")
    }
}
