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
        private(set) var sent: [URL] = [], lookups = 0, pausedAsks = 0
        private(set) lazy var reporter = WatchReporter(
            tracking: { _ in self.lookups += 1; return self.addresses }, send: { self.sent.append($0) }, enabled: { self.enabled }, signedIn: { self.signedIn },
            historyPaused: { self.pausedAsks += 1; return self.paused }, developmentSession: { false }, session: { self.session }, now: { self.clock })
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

    @Test func turnedOffPartWayWhatItKnewGoes() async {
        let reports = Reports()
        reports.open(video); reports.play(from: 0)
        reports.enabled = false
        reports.pause(at: 60)
        reports.enabled = true
        reports.leave(at: 60); await reports.reporter.settled()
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

/// **Watch Later cleans itself**, through a list of its own.
@MainActor @Suite struct WatchLaterCleanerTests {
    @MainActor final class List {
        let video = FeedVideo.sample(1), undo = UndoManager()
        var listed: Set<String>, changes: [Bool] = [], enabled = true, signedIn = true
        init() { listed = [video.id]; undo.groupsByEvent = false }
        private(set) lazy var cleaner = WatchLaterCleaner(
            isInWatchLater: { self.listed.contains($0) },
            setWatchLater: { video, saved in
                self.changes.append(saved)
                if saved { self.listed.insert(video.id) } else { self.listed.remove(video.id) }
            }, undoManager: { self.undo }, enabled: { self.enabled }, signedIn: { self.signedIn }, developmentSession: { false })
        func finish() { undo.beginUndoGrouping(); cleaner.finished(video, reachedEnd: true, position: 600); undo.endUndoGrouping() }
    }

    @Test func aFinishedVideoLeavesAndUndoPutsItBack() {
        let list = List()
        list.finish()
        #expect(list.changes == [false] && list.undo.undoActionName == "Remove from Watch Later")
        list.cleaner.finished(list.video, reachedEnd: false, position: 599)
        #expect(list.changes == [false], "the end and then leaving in the outro: one removal")
        list.undo.undo()
        #expect(list.changes == [false, true] && list.listed == [list.video.id])
    }

    @Test func whatStaysInTheList() {
        let list = List()
        list.enabled = false; list.finish()
        list.enabled = true; list.signedIn = false; list.finish()
        list.signedIn = true
        list.cleaner.finished(list.video, reachedEnd: false, position: 100)
        list.cleaner.finished(.sample(9), reachedEnd: true, position: 600)
        #expect(list.changes.isEmpty, "turned off, signed out, not finished, or never listed")
    }

    @Test func undoingARemovalThatFailedDoesNothing() {
        let list = List()
        list.finish()
        list.listed.insert(list.video.id)
        list.undo.undo()
        #expect(list.changes == [false])
    }
}
