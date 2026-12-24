import Foundation
import Testing
import TubeCore

private extension OpenPlan {
    var isResolve: Bool { if case .resolve = self { true } else { false } }
}

@Suite struct OpenPlanTests {
    /// What an open does before anything resolves (`OpenPlan`): a link's time on the video playing, or a resolve, and what
    /// that resolve carries on from the video playing now.
    @Test func openPlan() {
        let a = URL(string: "https://www.youtube.com/watch?v=aaaaaaaaaaa")!, b = URL(string: "https://www.youtube.com/watch?v=bbbbbbbbbbb")!
        func plan(_ trigger: OpenTrigger, continuing: Bool = false, underway: Bool = false, url: URL = a, current: URL? = a, item: Bool = true,
                  sameReady: Bool = false, time: Double? = nil, floating: Bool = false) -> OpenPlan {
            OpenPlan.make(trigger: trigger, continuing: continuing, switchUnderway: underway, url: url, currentURL: current, hasItem: item,
                          sameVideoReady: sameReady, linkTime: time, floatingOpen: floating)
        }
        func resolve(_ plan: OpenPlan, _ line: Int = #line) -> OpenPlan.Resolve {
            guard case .resolve(let resolve) = plan else { fatalError("Expected a resolve on line \(line): \(plan)") }
            return resolve
        }

        // The startup log and scripts/startup-report.py read these.
        #expect([OpenTrigger.user, .queue, .quality, .audio, .listening, .networkRecovery, .codecFallback].map(\.rawValue)
                     == ["user", "queue", "quality", "audio", "listening", "network_recovery", "codec_fallback"])
        #expect(OpenTrigger.networkRecovery.isRecovery && OpenTrigger.codecFallback.isRecovery)
        #expect(OpenTrigger.user.keepsOpeningStart && OpenTrigger.queue.keepsOpeningStart && !OpenTrigger.networkRecovery.keepsOpeningStart)

        for trigger in [OpenTrigger.quality, .audio, .listening, .codecFallback] {
            #expect(resolve(plan(trigger, continuing: true)).switching, "\(trigger) stays on the stream")
        }

        // A link with a time to the video already playing and ready only moves there.
        #expect(plan(.user, sameReady: true, time: 42) == .seekInPlace(42))
        // Without a time it opens again; not ready (or ended, or another open under way) it opens too; the queue never seeks.
        #expect(plan(.user, sameReady: true).isResolve && plan(.user, sameReady: false, time: 42).isResolve)
        #expect(plan(.queue, sameReady: true, time: 42).isResolve)

        // Another video: everything per video starts afresh, and the item goes at once with the selection asking to autoplay.
        let other = resolve(plan(.user, url: b))
        #expect(other.newVideo && other.releasesItem && !other.switching && !other.keepsFloatingSelection
                     && other.revision == .selection(keepingCurrentPlayback: false))
        // The Floating Player plays on until the switch: its item stays, what it had is kept for if the click fails, and its controls stay truthful.
        let floating = resolve(plan(.user, url: b, floating: true))
        #expect(floating.newVideo && !floating.releasesItem && floating.keepsFloatingSelection && floating.revision == .selection(keepingCurrentPlayback: true))
        #expect(!resolve(plan(.user, url: b, current: nil, item: false, floating: true)).keepsFloatingSelection, "Nothing playing, nothing kept")
        // The first video: nothing to release or keep.
        let first = resolve(plan(.user, url: a, current: nil, item: false))
        #expect(first.newVideo && !first.releasesItem && first.revision == .selection(keepingCurrentPlayback: false))

        // A switch carries on the installed item; a recovery keeps the intent as it was (a pause since the failure holds).
        let quality = resolve(plan(.quality, continuing: true))
        #expect(quality.switching && !quality.newVideo && !quality.releasesItem && quality.revision == .selection(keepingCurrentPlayback: true))
        let recovery = resolve(plan(.networkRecovery, continuing: true))
        #expect(recovery.switching && recovery.revision == .unchanged)
        #expect(resolve(plan(.codecFallback, continuing: true)).revision == .unchanged)
        // A recovery before any item went in isn't a switch: there's nothing to carry on from.
        let early = resolve(plan(.networkRecovery, continuing: false, item: false))
        #expect(!early.switching && !early.releasesItem && early.revision == .unchanged)
        // Another video starts with its recoveries to come. Tried again over the Floating Player's, it has had one: given it back each
        // time, one that can't play is asked for without end.
        let again = resolve(plan(.networkRecovery, url: b, floating: true))
        #expect(other.forgetsRecoveries && floating.forgetsRecoveries && first.forgetsRecoveries)
        #expect(again.newVideo && !again.forgetsRecoveries && !again.releasesItem && again.revision == .unchanged)
        #expect(!quality.forgetsRecoveries && !recovery.forgetsRecoveries && !resolve(plan(.codecFallback, url: b, floating: true)).forgetsRecoveries)

        // A person's open of the video whose switch is preparing stays that switch; another video's doesn't (a language
        // picked while the next video resolves switches nothing).
        #expect(resolve(plan(.user, underway: true)).switching, "Opening the same video mid-switch carries the switch on")
        #expect(!resolve(plan(.user, underway: true, url: b)).switching && !resolve(plan(.audio, continuing: true, url: b)).switching)
        #expect(!resolve(plan(.user)).switching, "A person's open of the same video, nothing under way, is a fresh start of it")

        // A recovery before the video's first item keeps the start its open asked for (a link's time), whatever else is still in; once its
        // own is, the switch carries on from it.
        func start(of url: URL, current: URL, item: Bool, asked: (url: URL, seconds: Double)?) -> Double? {
            OpenPlan.reopenStart(url, currentURL: current, hasItem: item, openingStart: asked)
        }
        #expect(start(of: a, current: a, item: false, asked: (a, 95)) == 95 && start(of: b, current: a, item: true, asked: (b, 95)) == 95)
        #expect(start(of: a, current: a, item: true, asked: (a, 95)) == nil)
        #expect(start(of: a, current: a, item: false, asked: (b, 95)) == nil && start(of: a, current: a, item: false, asked: nil) == nil)
    }
}
