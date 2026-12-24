import Foundation
import Testing
import TubeCore

@Suite struct DismissTests {
    @Test func dismissed() {
        var state = PlaybackState()
        #expect(state.dismiss(["dQw4w9WgXcQ", "jNQXAC9IVRw", "not-an-id"]) == ["dQw4w9WgXcQ", "jNQXAC9IVRw"], "Malformed IDs are ignored")
        #expect(state.dismiss(["dQw4w9WgXcQ"]).isEmpty, "Dismissing twice reports nothing new to undo")
        #expect(state.isDismissed("jNQXAC9IVRw") && !state.isWatched("jNQXAC9IVRw"), "Dismissed is not watched")
        let saved = try! JSONEncoder().encode(state)
        let restored = try! JSONDecoder().decode(PlaybackState.self, from: saved)
        #expect(restored.isDismissed("dQw4w9WgXcQ") && restored.dismissed.count == 2, "Dismissals persist")
        state.undismiss(["dQw4w9WgXcQ"])
        #expect(!state.isDismissed("dQw4w9WgXcQ") && state.isDismissed("jNQXAC9IVRw"))
        let old = try! JSONDecoder().decode(PlaybackState.self, from: Data(#"{"queue":[],"history":[]}"#.utf8))
        #expect(old.dismissed.isEmpty, "Files from before Dismiss still load")
    }

    @Test func aReplacedQueueHoldsWhatItCanOnceEach() {
        var state = PlaybackState(queueLimit: 3)
        for n in 1...3 { state.enqueue(.sample(n)) }
        let before = state.queue
        state.replaceQueue(with: [])
        #expect(state.queue.isEmpty)
        state.replaceQueue(with: before.reversed())
        #expect(state.queue == [.sample(3), .sample(2), .sample(1)])
        let broken = FeedVideo(id: "not-an-id", title: "", channelID: "", channelTitle: "", duration: nil, timestamp: nil)
        state.replaceQueue(with: [broken, .sample(4), .sample(4), .sample(5), .sample(6), .sample(7)])
        #expect(state.queue == [.sample(4), .sample(5), .sample(6)])
    }

    @Test func networkReturn() {
        let wifi = NetworkPath(satisfied: true, interface: "en0"), cable = NetworkPath(satisfied: true, interface: "en7"), none = NetworkPath(satisfied: false, interface: nil)
        var path = NetworkPathChanges()
        #expect(path.report(wifi) == .online && path.report(wifi) == .none, "Up from the start isn't a return")
        #expect(path.report(none) == .offline && path.report(none) == .none)
        #expect(path.report(wifi) == .returned && path.report(wifi) == .none)
        #expect(path.report(cable) == .returned && path.report(cable) == .none, "Another way out, with no gap between")
        var down = NetworkPathChanges()
        #expect(down.report(none) == .offline && down.report(wifi) == .returned)
        var late = NetworkPathChanges(missed: true)
        #expect(late.report(wifi) == .returned && late.report(wifi) == .none, "It had changed before anyone listened")

        #expect(NetworkPathChanges.retryDelay(sinceLastRecovery: nil, window: 120, settle: 1) == 1)
        #expect(NetworkPathChanges.retryDelay(sinceLastRecovery: 30, window: 120, settle: 1) == 90, "The recovery limit holds")
        #expect(NetworkPathChanges.retryDelay(sinceLastRecovery: 500, window: 120, settle: 5) == 5)

        func error(_ domain: String, _ code: Int, wrapping underlying: Error? = nil) -> NSError {
            NSError(domain: domain, code: code, userInfo: underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:])
        }
        func said(_ text: String) -> NSError { NSError(domain: "helper", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
        #expect(FailureMessage.isConnectionFailure(error(NSURLErrorDomain, URLError.notConnectedToInternet.rawValue)))
        #expect(FailureMessage.isConnectionFailure(error("AVFoundationErrorDomain", -11800, wrapping: error(NSURLErrorDomain, URLError.networkConnectionLost.rawValue))), "AVFoundation wraps it")
        #expect(FailureMessage.isConnectionFailure(said("ERROR: Unable to download webpage: <urlopen error [Errno 8] nodename nor servname provided, or not known>")))
        #expect(FailureMessage.isConnectionFailure(said("ERROR: [youtube] x: Unable to download API page: (caused by TransportError('timed out'))")))
        #expect(FailureMessage.isConnectionFailure(said(FailureMessage.unreachable)))
        #expect(!FailureMessage.isConnectionFailure(error("AVFoundationErrorDomain", -11833)), "A decoder failure")
        #expect(!FailureMessage.isConnectionFailure(error("CoreMediaErrorDomain", -12938, wrapping: error("CoreMediaErrorDomain", 403))), "An answer")
        #expect(!FailureMessage.isConnectionFailure(said("ERROR: Unable to download webpage: HTTP Error 403: Forbidden")))
        #expect(!FailureMessage.isConnectionFailure(said("ERROR: [youtube] x: Private video. Sign in if you've been granted access")))
        #expect(!FailureMessage.isConnectionFailure(said("YouTube didn’t answer. Try again.")), "That says nothing about the network")
    }
}
