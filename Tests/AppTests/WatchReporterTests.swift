import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// What the account is told about watching, and when, through a sender that sends nothing.
@MainActor @Suite struct WatchReporterTests {
    /// Addresses of the right shape that are never contacted.
    static let addresses = WatchTracking(playback: URL(string: "https://s.youtube.com/api/stats/playback?docid=x&len=180&ver=9")!,
                                         watchtime: URL(string: "https://s.youtube.com/api/stats/watchtime?docid=x&len=180")!)!
    let video = FeedVideo.sample(1).id

    /// A reporter whose surroundings the test sets, and what it sent.
    @MainActor final class Reports {
        var enabled = true, signedIn = true, paused: Bool? = false, session = UUID(), clock = Date(timeIntervalSince1970: 1_000_000)
        var addresses: WatchTracking? = WatchReporterTests.addresses
        /// Set, YouTube takes its time to say whether the account's history is paused.
        var slowPause: Answer<Bool?>?
        private(set) var sent: [URL] = [], lookups = 0, pausedAsks = 0
        private(set) lazy var reporter = WatchReporter(
            tracking: { _ in self.lookups += 1; return self.addresses }, send: { self.sent.append($0) }, enabled: { self.enabled }, signedIn: { self.signedIn },
            historyPaused: { self.pausedAsks += 1; if let slow = self.slowPause { return try? await slow() }; return self.paused }, developmentSession: { false }, session: { self.session }, now: { self.clock })
        var kinds: [String] { sent.map(\.lastPathComponent) }
        func value(_ index: Int, _ name: String) -> String? {
            guard sent.indices.contains(index) else { return nil }
            return URLComponents(url: sent[index], resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
        }
        func open(_ id: String?, duration: Double? = 180, continuing: Bool = false, at position: Double = 0) {
            reporter.itemChanging(to: id, duration: duration, continuing: continuing, position: position)
        }
        func play(from position: Double) { reporter.sync(playing: true, wanted: true, position: position) }
        func pause(at position: Double) { reporter.sync(playing: false, wanted: false, position: position) }
        func leave(at position: Double) { reporter.released(position: position) }
        /// The setting is switched, and the player says where it is.
        func turn(on: Bool, playing: Bool, at position: Double) { enabled = on; reporter.sync(playing: playing, wanted: true, position: position) }
        func watch(_ id: String?) async { open(id); play(from: 10); pause(at: 50); leave(at: 50); await reporter.settled() }
    }

    @Test func aWatchIsReportedOnceWithWhatWasReallyPlayed() async {
        let reports = Reports()
        await reports.watch(video)
        #expect(reports.lookups == 1 && reports.pausedAsks == 1 && reports.kinds == ["playback", "watchtime"])
        #expect(reports.value(0, "cmt") == "10.000" && reports.value(0, "ver") == "2" && reports.value(0, "el") == "detailpage" && reports.value(0, "docid") == "x")
        #expect(reports.value(0, "len") == "180")
        #expect(reports.value(1, "st") == "10.000" && reports.value(1, "et") == "50.000" && reports.value(1, "cmt") == "50.000", "positions that happened, never the video's length")
        #expect(reports.value(0, "cpn")?.count == 16 && reports.value(0, "cpn") == reports.value(1, "cpn"), "one watch, one name")
        #expect(reports.value(1, "final") == nil, "a pause isn't the last")
    }

    @Test func eachReportSaysHowLongAgoTheWatchBegan() async {
        let reports = Reports()
        reports.open(video); reports.play(from: 0)
        reports.clock += 42
        reports.pause(at: 40); await reports.reporter.settled()
        #expect(reports.sent.count == 2 && reports.value(0, "rt") == "42.000" && reports.value(1, "rt") == "42.000")
        #expect(reports.value(1, "final") == nil && reports.value(1, "state") == "paused")
        reports.play(from: 40)
        reports.clock += 100
        reports.leave(at: 140); await reports.reporter.settled()
        #expect(reports.sent.count == 3 && reports.value(2, "rt") == "142.000" && reports.value(2, "final") == "1" && reports.value(2, "st") == "40.000")
    }

    @Test func turnedOffOrSignedOutNothingIsReadOrSent() async {
        let off = Reports(), signedOut = Reports()
        off.enabled = false; signedOut.signedIn = false
        for reports in [off, signedOut] {
            await reports.watch(video)
            #expect(reports.sent.isEmpty && reports.lookups == 0 && reports.pausedAsks == 0)
        }
    }

    @Test func aHistoryPausedOnYouTubeIsLeftAlone() async {
        let paused = Reports(), unknown = Reports()
        paused.paused = true; unknown.paused = nil
        await paused.watch(video); await unknown.watch(video)
        #expect(paused.sent.isEmpty && paused.lookups == 0 && paused.pausedAsks == 1)
        #expect(unknown.sent.count == 2, "not known: YouTube itself keeps a paused history out")
    }

    @Test func aQualitySwitchGoesOnBeingTheSameWatch() async {
        let reports = Reports()
        reports.open(video); reports.play(from: 0)
        reports.open(video, continuing: true, at: 40); reports.play(from: 40)
        reports.open(video, continuing: true, at: 60); reports.play(from: 60)
        reports.reporter.sync(playing: false, wanted: true, position: 70)   // a seek or a stall
        await reports.reporter.settled()
        #expect(reports.sent.isEmpty, "only a pause, a stop or the end sends")
        reports.play(from: 200)
        reports.reporter.ended(position: 210); reports.leave(at: 210)
        await reports.reporter.settled()
        #expect(reports.lookups == 1 && reports.kinds == ["playback", "watchtime"])
        #expect(reports.value(1, "st") == "0.000,200.000" && reports.value(1, "et") == "70.000,210.000")
    }

    @Test func tryingAgainIsTheSameWatchAndReplayingANewOne() async {
        let reports = Reports()
        reports.open(video); reports.play(from: 0)
        reports.open(video, at: 20); reports.play(from: 20)
        reports.reporter.ended(position: 30)
        reports.open(video, at: 30); reports.play(from: 0)
        reports.leave(at: 10)
        await reports.reporter.settled()
        #expect(reports.kinds == ["playback", "watchtime", "playback", "watchtime"])
        #expect(reports.value(1, "et") == "30.000" && reports.value(0, "cpn") != reports.value(2, "cpn"))
    }

    /// Space at the end, or a seek back from it: no other item goes in.
    @Test func playedAgainFromItsEndItsAnotherWatch() async {
        let reports = Reports()
        reports.open(video); reports.play(from: 0)
        reports.reporter.ended(position: 180); reports.pause(at: 180)
        reports.clock += 3600
        reports.play(from: 0)
        reports.clock += 10
        reports.leave(at: 10)
        await reports.reporter.settled()
        #expect(reports.kinds == ["playback", "watchtime", "playback", "watchtime"] && reports.value(1, "final") == "1")
        #expect(reports.value(2, "cpn") != reports.value(0, "cpn") && reports.value(3, "cpn") == reports.value(2, "cpn"))
        #expect(reports.value(3, "et") == "10.000" && reports.value(3, "rt") == "10.000", "it began when it played, not at the end")
    }

    @Test func aLiveStreamAndItsRecordingAreTwoWatches() async {
        let reports = Reports()
        reports.open(video, duration: nil); reports.play(from: 3000)
        reports.open(video, at: 3020); reports.play(from: 0)
        reports.leave(at: 10)
        await reports.reporter.settled()
        #expect(reports.kinds == ["playback", "watchtime", "playback", "watchtime"] && reports.value(0, "cpn") != reports.value(2, "cpn"))
        #expect(reports.value(1, "et") == "3020.000" && reports.value(3, "st") == "0.000" && reports.value(3, "et") == "10.000")
    }

    @Test func aFileOfThisMacsIsNotReported() async {
        let reports = Reports()
        await reports.watch(nil)
        #expect(reports.sent.isEmpty && reports.lookups == 0)
    }

    /// Switched in Settings while a video plays on, when nothing else happens that the player would tell the reporter of.
    @Test func whatPlayedWhileTurnedOffIsNeverReported() async throws {
        let reports = Reports(), model = PlayerModel.quiet(reports: reports.reporter) { _ in .minute() }
        func plays(on seconds: Double) async {
            let from = model.seconds
            await until({ model.seconds > from + seconds })
        }
        model.openVideo(.sample(1, duration: 60))
        await until({ model.phase == .playing && model.seconds > 0 })
        model.player.rate = 8
        await plays(on: 6)
        reports.enabled = false; model.historySettingChanged()
        await plays(on: 6)
        reports.enabled = true
        let on = model.seconds - 0.001   // told to the millisecond
        model.historySettingChanged()
        await plays(on: 6)
        model.stop()
        await reports.reporter.settled()
        #expect(reports.kinds == ["playback", "watchtime"])
        #expect(try #require(reports.value(0, "cmt").flatMap(Double.init)) >= on, "it begins where it was turned on again")
        #expect(try #require(reports.value(1, "st").flatMap(Double.init)) >= on)
    }

    @Test func turnedOnAgainItsAnotherWatchFromThere() async {
        let reports = Reports()
        reports.open(video); reports.play(from: 0); reports.pause(at: 40); reports.play(from: 40)
        await reports.reporter.settled()
        reports.turn(on: false, playing: true, at: 60)
        reports.clock += 100
        reports.turn(on: true, playing: true, at: 90)
        reports.clock += 10
        reports.leave(at: 100); await reports.reporter.settled()
        #expect(reports.kinds == ["playback", "watchtime", "playback", "watchtime"] && reports.value(2, "cpn") != reports.value(0, "cpn"))
        #expect(reports.value(1, "et") == "40.000" && reports.value(3, "st") == "90.000" && reports.value(3, "et") == "100.000")
        #expect(reports.value(3, "rt") == "10.000", "nor how long it was off")
    }

    @Test func aVideoThatEndedWhileTurnedOffIsntReportedLater() async {
        let reports = Reports()
        reports.open(video); reports.play(from: 0)
        reports.turn(on: false, playing: true, at: 20)
        reports.reporter.ended(position: 180)
        reports.turn(on: true, playing: false, at: 180)
        reports.leave(at: 180); await reports.reporter.settled()
        #expect(reports.sent.isEmpty && reports.lookups == 0)
    }

    /// The video may be closed by then.
    @Test(arguments: [false, true]) func aReportWaitingItsTurnIsDroppedWithTheSetting(closed: Bool) async {
        let reports = Reports(), slow = Answer<Bool?>()
        reports.slowPause = slow
        reports.open(video); reports.play(from: 0); reports.pause(at: 60)
        if closed { reports.leave(at: 60) }
        await until({ slow.isWaiting })
        reports.turn(on: false, playing: false, at: 60)
        reports.turn(on: true, playing: false, at: 60)
        slow.give(false); await reports.reporter.settled()
        #expect(reports.sent.isEmpty && reports.lookups == 0)
    }

    @Test func anotherAccountIsntToldOfTheLastOnesWatching() async {
        let reports = Reports()
        reports.open(video); reports.play(from: 0)
        reports.session = UUID()
        reports.leave(at: 60); await reports.reporter.settled()
        #expect(reports.sent.isEmpty && reports.lookups == 0)
    }

    @Test func withNowhereToReportItAsksOnlyOnce() async {
        let reports = Reports()
        reports.addresses = nil
        reports.open(video); reports.play(from: 0); reports.pause(at: 40); reports.play(from: 40)
        reports.leave(at: 90); await reports.reporter.settled()
        #expect(reports.sent.isEmpty && reports.lookups == 1)
    }

    /// On, unless the setting it replaced was set either way.
    @Test func theSettingStartsOnUnlessItWasTurnedOff() {
        let fresh = FakePreferences(), off = FakePreferences()
        WatchReporter.registerDefault(fresh)
        #expect(fresh.bool(forKey: WatchReporter.settingKey))
        off.set(false, forKey: WatchHistorySetting.previousKey)
        WatchReporter.registerDefault(off)
        #expect(!off.bool(forKey: WatchReporter.settingKey))
        off.set(true, forKey: WatchReporter.settingKey)
        WatchReporter.registerDefault(off)
        #expect(off.bool(forKey: WatchReporter.settingKey), "a choice made with the new setting stands")
    }
}
