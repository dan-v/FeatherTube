import Foundation
import Testing
@testable import TubeCore

@Suite struct PlayerStateTests {
    /// A video playing: opened, in, its first frame on screen.
    func playing() -> PlayerState {
        var state = PlayerState()
        open(&state)
        state.itemInstalled(continuing: false); state.firstFrame(displayable: true); state.openEnded()
        return state
    }
    func open(_ state: inout PlayerState, switching: Bool = false) {
        state.take(switching: switching, newVideo: !switching)
        let asked = state.request(.selection(keepingCurrentPlayback: switching))
        state.opening()
        state.adopt(switching: switching)
        if !switching { state.accept(requestedAt: asked) }
    }

    // MARK: Play and pause

    @Test func aToggleSaysWhatThePlayerShouldDo() {
        var state = playing()
        #expect(state.toggle(atEnd: false) == .pause && !state.wantsToPlay)
        #expect(state.toggle(atEnd: false) == .play && state.wantsToPlay)
        state.finished(pausing: true)
        #expect(state.toggle(atEnd: false) == .restart && state.wantsToPlay && !state.ended, "over: from the start")
        var empty = PlayerState()
        #expect(empty.toggle(atEnd: false) == .none && !empty.wantsToPlay)
    }

    /// Reading the player's clock can take 10-20 ms, so pausing doesn't.
    @Test func pausingNeverAsksWhereThePlayheadIs() {
        var state = playing(), asked = 0
        func atEnd() -> Bool { asked += 1; return false }
        _ = state.toggle(atEnd: atEnd())
        _ = state.rateSet(playing: false, atEnd: atEnd())
        #expect(asked == 0)
        _ = state.toggle(atEnd: atEnd())
        #expect(asked == 1)
    }

    /// The clock shows the end until the seek lands.
    @Test func onTheWayBackFromTheEndItIsntOver() {
        var state = playing()
        state.finished(pausing: true)
        let ticket = state.seekBegan(to: 50)
        #expect(state.toggle(atEnd: true) == .play)
        #expect(state.rateSet(playing: false, atEnd: true) == .pause && state.rateSet(playing: true, atEnd: true) == .play)
        state.leave()
        #expect(state.comeBack(hasItem: true, atEnd: true) == .play)
        #expect(state.seekLanded(ticket, finished: true) && state.toggle(atEnd: true) == .pause)
        #expect(state.toggle(atEnd: true) == .restart, "there now, and over")
    }

    @Test func aRateSetElsewhereIsAPersonsUnlessAFrameIsHeld() {
        var state = playing()
        #expect(state.rateSet(playing: true, atEnd: false) == .none, "as it is")
        #expect(state.rateSet(playing: false, atEnd: false) == .pause && !state.wantsToPlay)
        #expect(state.rateSet(playing: true, atEnd: true) == .restart && state.wantsToPlay)
        open(&state, switching: true)
        #expect(state.rateSet(playing: false, atEnd: false) == .none && state.wantsToPlay, "the app paused the old stream to copy its picture")
    }

    @Test func leavingPausesAndComingBackCarriesOn() {
        var state = playing()
        state.leave()
        #expect(!state.wantsToPlay && state.pausedByLeaving)
        #expect(state.comeBack(hasItem: true, atEnd: false) == .play && state.wantsToPlay && !state.pausedByLeaving)
        #expect(state.comeBack(hasItem: true, atEnd: false) == .none, "once")
        state.leave(); _ = state.toggle(atEnd: false); _ = state.toggle(atEnd: false)
        #expect(state.comeBack(hasItem: true, atEnd: false) == .none && !state.wantsToPlay, "paused since by the person: it stays so")
    }

    @Test func leftWhileOpeningItPlaysOnceYouAreBack() {
        var state = PlayerState()
        open(&state)
        state.leave()
        #expect(state.comeBack(hasItem: false, atEnd: false) == .play)
        state.leave(); state.openEnded()
        #expect(state.comeBack(hasItem: false, atEnd: false) == .none, "nothing to play")
    }

    @Test func aRetryWhileAwayWaitsForThePerson() {
        var state = playing()
        state.failed("Offline"); state.retryAfterNetwork(away: true)
        #expect(!state.wantsToPlay && state.pausedByLeaving)
        #expect(state.comeBack(hasItem: true, atEnd: false) == .play && state.wantsToPlay)
    }

    @Test func theConnectionsReturnUndoesOnlyTheFailuresOwnPause() {
        var state = playing()
        state.failed("Offline"); state.failed("Offline")
        state.retryAfterNetwork(away: false)
        #expect(state.wantsToPlay, "it can be told of one failure twice")
        state.failed("Offline")
        #expect(state.sleep() == .none, "nothing to pause")
        state.retryAfterNetwork(away: false)
        #expect(!state.wantsToPlay, "the Mac slept since")
        _ = state.toggle(atEnd: false)
        #expect(state.sleep() == .pause)
        state.failed("Offline"); state.retryAfterNetwork(away: false); state.retryAfterNetwork(away: true)
        #expect(!state.wantsToPlay && !state.pausedByLeaving, "paused when it failed")
        // The queue's next video, under a Floating Player that shows the last one's end. It played on, or it stopped there.
        _ = state.toggle(atEnd: false)
        state.finished(pausing: false)
        _ = state.showOpenFailure("Offline", .init(), hasItem: true)
        #expect(!state.wantsToPlay)
        state.retryAfterNetwork(away: false)
        #expect(state.wantsToPlay)
        state.finished(pausing: true)
        let next = state.request(.selection(keepingCurrentPlayback: true))
        for revision in [nil, next.map { $0 &- 1 }] { state.retryAfterNetwork(away: false, answering: revision); #expect(!state.wantsToPlay) }
        var away = state
        away.accept(requestedAt: away.retryAfterNetwork(away: true, answering: next))
        #expect(!away.wantsToPlay && away.pausedByLeaving)
        let again = state.retryAfterNetwork(away: false, answering: next)
        #expect(state.wantsToPlay && again == state.intent.revision, "and no later word than that")
    }

    // MARK: Opening

    @Test func aPauseWhileItOpensWins() {
        var state = PlayerState()
        state.take(switching: false, newVideo: true)
        let asked = state.request(.selection(keepingCurrentPlayback: false))
        state.opening()
        #expect(state.wantsToPlay && PlayerFacts(state).phase == .resolving)
        _ = state.toggle(atEnd: false)
        state.accept(requestedAt: asked)
        #expect(!state.wantsToPlay)
    }

    /// Over a paused video that stays up meanwhile: what was clicked plays, on the first try or the second. A recovery of what's playing
    /// goes on as it was.
    @Test func anOpenTriedAgainAnswersToTheSameCommand() {
        var state = playing()
        _ = state.toggle(atEnd: false)
        state.take(switching: false, newVideo: true)
        let asked = state.request(.selection(keepingCurrentPlayback: true))
        state.opening(); state.openFailed()
        let recovery = state.request(.unchanged)
        #expect(!state.wantsToPlay && recovery == nil)
        state.accept(requestedAt: recovery)
        #expect(!state.wantsToPlay)
        state.accept(requestedAt: asked)
        #expect(state.wantsToPlay)
    }

    @Test func anotherVideoDropsTheLastOnesChoicesButNotAudioOnly() {
        var state = playing()
        state.choose(quality: 2160); state.choose(audio: "en"); state.choose(listening: true); state.leave()
        state.take(switching: false, newVideo: true)
        #expect(state.source.wanted == .init(listening: true) && !state.pausedByLeaving)
    }

    @Test func aSwitchHoldsThePictureUntilTheNewOneIsThere() {
        var state = playing()
        open(&state, switching: true)
        state.cover(true); state.install(listening: false); state.itemInstalled(continuing: true)
        #expect(state.source.covered && state.wantsToPlay && state.watchRecorded, "the same watch goes on")
        let ticket = state.seekBegan(to: 30)
        state.firstFrame(displayable: true)
        let early = state.settle(itemFailed: false), landed = state.seekLanded(ticket, finished: true), settled = state.settle(itemFailed: false)
        #expect(!early && landed && settled && !state.source.covered, "not before it's where the old one was")
    }

    // MARK: Ending and failing

    @Test func aSeekUndoesTheEnd() {
        var state = playing()
        state.finished(pausing: false)
        #expect(state.ended && state.wantsToPlay)
        _ = state.seekBegan(to: 10)
        #expect(!state.ended && PlayerFacts(state).seeking)
    }

    @Test func anOpensFailureTakesTheStageOnlyIfItsEmpty() {
        var empty = PlayerState()
        open(&empty); empty.openFailed()
        #expect(empty.showOpenFailure("Private", .init(), hasItem: false) == .none && empty.failure == "Private")

        var state = playing()
        state.choose(quality: 720)
        #expect(state.showOpenFailure("No", .init(rollsBack: true), hasItem: true) == .none)
        #expect(state.failure == nil && state.wantsToPlay && state.source.wanted.quality == nil, "it plays on, the menu back to what plays")
        #expect(state.showOpenFailure("Broken", .init(stopsFailedItem: true), hasItem: true) == .pause)
        #expect(state.failure == "Broken" && !state.wantsToPlay)
        state.opening()
        #expect(state.failure == nil)
    }

    @Test func stoppedIsTheFirstStateAgain() {
        var state = playing()
        state.choose(quality: 1080); state.leave(); state.failed("x")
        state.itemReleased(); state.stopped()
        #expect(PlayerFacts(state) == PlayerFacts(PlayerState()) && !state.selected && PlayerFacts(state).phase == .idle && state.source == SourceSwitch())
    }

    // MARK: Whatever happens

    /// Every event there is, in made-up orders: what views and AVPlayer rely on holds after each.
    @Test(arguments: 0..<40) func theseAlwaysHold(_ seed: Int) {
        var random = Repeatable(seed: UInt64(seed) + 1), state = PlayerState(), tickets: [SeekState.Ticket] = [], asked: UInt64?
        func flip() -> Bool { random.next() & 1 == 0 }
        for step in 0..<500 {
            let event = Int(random.next() % 28)
            switch event {
            case 0: _ = state.toggle(atEnd: flip())
            case 1: _ = state.rateSet(playing: flip(), atEnd: flip())
            case 2: state.leave()
            case 3: _ = state.comeBack(hasItem: flip(), atEnd: flip())
            case 4: state.retryAfterNetwork(away: flip())
            case 5: state.choose(quality: flip() ? 720 : nil)
            case 6: state.choose(audio: flip() ? "en" : nil)
            case 7: state.choose(listening: flip())
            case 8: state.take(switching: flip(), newVideo: false)
            case 9: state.take(switching: false, newVideo: true); state.itemReleased()
            case 10: asked = state.request(flip() ? .unchanged : .selection(keepingCurrentPlayback: flip()))
            case 11: state.opening()
            case 12: state.openEnded()
            case 13: state.accept(requestedAt: asked)
            case 14: let switching = flip(); state.adopt(switching: switching); if switching { state.cover(flip()) }
            case 15: state.install(listening: flip())
            case 16: state.itemInstalled(continuing: flip())
            case 17: state.openedFile()
            case 18: tickets.append(state.seekBegan(to: Double(step)))
            case 19: if let ticket = tickets.randomElement(using: &random) {
                let latest = ticket == tickets.last, landed = state.seekLanded(ticket, finished: flip())
                #expect(latest || !landed, "only the last seek's answer counts")
            }
            case 20: state.firstFrame(displayable: flip())
            case 21: if state.settle(itemFailed: flip()) { #expect(state.hasFirstFrame) }
            case 22: _ = state.dropHold()
            case 23: state.finished(pausing: flip())
            case 24: state.failed("x")
            case 25:
                _ = state.sleep()
                var back = state
                back.retryAfterNetwork(away: flip(), answering: asked)
                #expect(!state.wantsToPlay && !back.wantsToPlay, "nobody asked to hear it")
            case 26: state.openFailed(); _ = state.showOpenFailure("x", .init(rollsBack: flip(), stopsFailedItem: flip()), hasItem: flip())
            default: state.itemReleased(); state.stopped()
                #expect(!state.wantsToPlay && !state.loading && !state.selected)
            }
            #expect(!state.hasDisplayFrame || state.hasFirstFrame, "a frame on screen is a first frame (\(event))")
            #expect(!state.source.covered || state.source.holding, "a still is up only over a switch (\(event))")
            #expect(state.seek.seeking == (state.seek.target != nil) && PlayerFacts(state).seeking == state.seek.seeking)
            #expect(state.selected || !state.loading, "an open has a video (\(event))")
        }
    }
}
