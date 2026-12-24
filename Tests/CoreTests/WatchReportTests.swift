import Foundation
import Testing
import TubeCore

@Suite struct WatchReportTests {
    @Test func watchReports() {
        let tracking = WatchTracking(playback: URL(string: "https://s.youtube.com/api/stats/playback?docid=x&cpn=old&el=shorts&len=100")!,
                                     watchtime: URL(string: "https://s.youtube.com/api/stats/watchtime?docid=x&len=100")!)!
        func fields(_ url: URL) -> [String: String] {
            Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { _, last in last })
        }

        // Where a report may go: web data decides where the session's cookies are sent.
        for bad in ["http://s.youtube.com/api/stats/playback", "https://s.youtube.com.example.com/api/stats/playback", "https://example.com/api/stats/playback", "https://s.youtube.com/other"] {
            #expect(WatchTracking(playback: URL(string: bad)!, watchtime: tracking.watchtime) == nil, Comment(rawValue: bad))
        }
        let response = #"{"videoDetails":{"videoId":"aaaaaaaaaaa"},"playbackTracking":{"videostatsPlaybackUrl":{"baseUrl":"https://s.youtube.com/api/stats/playback?x=1"},"videostatsWatchtimeUrl":{"baseUrl":"https://s.youtube.com/api/stats/watchtime?x=1"}}}"#
        #expect(WatchTracking(playerResponse: Data(response.utf8), videoID: "aaaaaaaaaaa")?.watchtime.path == "/api/stats/watchtime")
        #expect(WatchTracking(playerResponse: Data(response.utf8), videoID: "bbbbbbbbbbb") == nil, "Another video's addresses")
        #expect(WatchTracking(playerResponse: Data(response.replacingOccurrences(of: "s.youtube.com", with: "evil.example").utf8), videoID: "aaaaaaaaaaa") == nil)
        for broken in ["", "[]", "{}", #"{"videoDetails":{"videoId":"aaaaaaaaaaa"}}"#, #"{"videoDetails":{"videoId":"aaaaaaaaaaa"},"playbackTracking":{"videostatsPlaybackUrl":{"baseUrl":7}}}"#] {
            #expect(WatchTracking(playerResponse: Data(broken.utf8), videoID: "aaaaaaaaaaa") == nil, Comment(rawValue: broken))
        }

        // A first report opens the watch and gives the ranges that played; existing fields stay, replaced ones don't repeat.
        var ledger = WatchLedger()
        ledger.playing(true, at: 12); ledger.playing(false, at: 40)
        let first = ledger.report(leaving: false)!
        #expect(first.playbackStart == 12 && first.ranges == [WatchRange(start: 12, end: 40)])
        let urls = first.urls(tracking: tracking, cpn: "c")
        #expect(urls.count == 2 && urls[0].path == "/api/stats/playback" && urls[1].path == "/api/stats/watchtime")
        let opening = fields(urls[0]), time = fields(urls[1])
        #expect(opening["ver"] == "2" && opening["cpn"] == "c" && opening["cmt"] == "12.000" && opening["el"] == "detailpage" && opening["docid"] == "x" && opening["st"] == nil)
        #expect(urls[0].query?.components(separatedBy: "cpn=").count == 2 && urls[0].query?.components(separatedBy: "el=").count == 2, "Replaced, not added")
        #expect(time["st"] == "12.000" && time["et"] == "40.000" && time["cmt"] == "40.000" && time["len"] == "100", "Never the video's length as a position")
        #expect(time["final"] == nil && time["state"] == "paused" && time["rt"] == "0.000" && opening["state"] == nil && opening["final"] == nil)
        #expect(ledger.report(leaving: true) == nil, "Nothing new, nothing to say")

        // The rest of what the web player says: seconds since the watch began, the length where the address has none (YouTube's own
        // `len` stays), and `final` on the watch's last request.
        var timed = WatchLedger()
        timed.playing(true, at: 0); timed.playing(false, at: 30)
        let bare = WatchTracking(playback: URL(string: "https://s.youtube.com/api/stats/playback?docid=x&ns=yt")!,
                                 watchtime: URL(string: "https://s.youtube.com/api/stats/watchtime?docid=x&ns=yt")!)!
        let leavingURLs = timed.report(leaving: true)!.urls(tracking: bare, cpn: "c", at: WatchReport.Moment(length: 212.5, elapsed: 31.25, leaving: true))
        let leavingOpen = fields(leavingURLs[0]), leavingTime = fields(leavingURLs[1])
        #expect(leavingOpen["len"] == "212.500" && leavingOpen["rt"] == "31.250" && leavingOpen["ns"] == "yt" && leavingOpen["cmt"] == "0.000")
        #expect(leavingTime["final"] == "1" && leavingTime["len"] == "212.500" && leavingTime["rt"] == "31.250" && leavingTime["et"] == "30.000")
        timed = WatchLedger()
        timed.playing(true, at: 0); timed.playing(false, at: 30)
        let kept = timed.report(leaving: true)!.urls(tracking: tracking, cpn: "c", at: WatchReport.Moment(length: 999, elapsed: .nan, leaving: true))
        #expect(fields(kept[1])["len"] == "100" && kept[1].query?.components(separatedBy: "len=").count == 2 && fields(kept[1])["rt"] == "0.000",
                     "The address's own length, once; a clock that can't be read is zero")

        // A signed-in player answer's account extras: the TV client's (`PlayerSource`) and the web client's have the same shape.
        let signedIn = #"{"videoDetails":{"videoId":"aaaaaaaaaaa"},"playerConfig":{"playbackStartConfig":{"startSeconds":3211,"startPosition":{"streamTimeMillis":"3211000"}}},"playbackTracking":{"videostatsPlaybackUrl":{"baseUrl":"https://s.youtube.com/api/stats/playback?docid=aaaaaaaaaaa&len=4000"},"videostatsWatchtimeUrl":{"baseUrl":"https://s.youtube.com/api/stats/watchtime?docid=aaaaaaaaaaa&len=4000"}}}"#
        let extras = AccountPlayerExtras(playerResponse: Data(signedIn.utf8), videoID: "aaaaaaaaaaa")
        #expect(extras?.startSeconds == 3211 && extras?.tracking?.watchtime.path == "/api/stats/watchtime")
        #expect(AccountPlayerExtras(playerResponse: Data(signedIn.utf8), videoID: "bbbbbbbbbbb") == nil, "Another video's")
        let startOnly = AccountPlayerExtras(playerResponse: Data(signedIn.replacingOccurrences(of: "s.youtube.com", with: "evil.example").utf8), videoID: "aaaaaaaaaaa")
        #expect(startOnly?.tracking == nil && startOnly?.startSeconds == 3211, "An address elsewhere is dropped, the position kept")
        // Kept from the TV answer only when YouTube read it as the account's: `logged_in` 1. Signed out, or not saying, nothing.
        func tracked(_ loggedIn: String?) -> Data {
            let params = loggedIn.map { #","responseContext":{"serviceTrackingParams":[{"service":"GFEEDBACK","params":[{"key":"logged_in","value":"\#($0)"}]}]}"# } ?? ""
            return Data((String(signedIn.dropLast()) + params + "}").utf8)
        }
        #expect(AccountPlayerExtras(accountAnswer: tracked("1"), videoID: "aaaaaaaaaaa")?.startSeconds == 3211)
        #expect(AccountPlayerExtras(accountAnswer: tracked("0"), videoID: "aaaaaaaaaaa") == nil, "Read as signed out")
        #expect(AccountPlayerExtras(accountAnswer: tracked(nil), videoID: "aaaaaaaaaaa") == nil, "Doesn't say")
        for nothing in [#"{"videoDetails":{"videoId":"aaaaaaaaaaa"}}"#, #"{"videoDetails":{"videoId":"aaaaaaaaaaa"},"playerConfig":{"playbackStartConfig":{"startSeconds":0}}}"#, "", "[]"] {
            #expect(AccountPlayerExtras(playerResponse: Data(nothing.utf8), videoID: "aaaaaaaaaaa") == nil, Comment(rawValue: nothing))
        }

        // The account's position, only where this Mac has none, and never a newer local one.
        let video = FeedVideo(id: "aaaaaaaaaaa", title: "t", channelID: "", channelTitle: "c", duration: 4000, timestamp: nil)
        #expect(AccountResume.position(account: 3211, local: nil, duration: 4000) == 3208, "A few seconds early, as a local resume")
        #expect(AccountResume.position(account: 3211, local: WatchRecord(video: video, seconds: 2, completed: false), duration: 4000) == 3208, "Opened for a moment here isn't a position")
        #expect(AccountResume.position(account: 3211, local: WatchRecord(video: video, seconds: 600, completed: false), duration: 4000) == nil, "A position here wins")
        #expect(AccountResume.position(account: 3211, local: WatchRecord(video: video, seconds: 3500, completed: false), duration: 4000) == nil, "Further on here wins too")
        #expect(AccountResume.position(account: 3211, local: WatchRecord(video: video, seconds: 0, completed: true), duration: 4000) == nil, "Finished here wins")
        #expect(AccountResume.position(account: 3, local: nil, duration: 4000) == nil && AccountResume.position(account: nil, local: nil, duration: 4000) == nil)
        #expect(AccountResume.position(account: 3990, local: nil, duration: 4000) == nil && AccountResume.position(account: 5000, local: nil, duration: 4000) == nil, "Not at the end")
        #expect(AccountResume.position(account: .nan, local: nil, duration: 4000) == nil && AccountResume.position(account: 60, local: nil, duration: nil) == 57)
        // As a start uses it: this Mac's position first, and the account's says so.
        let localRecord = WatchRecord(video: video, seconds: 600, completed: false)
        #expect(AccountResume.start(localResume: 600, account: 3211, record: localRecord, duration: 4000).map { $0.seconds == 597 && !$0.fromAccount } == true)
        #expect(AccountResume.start(localResume: nil, account: 3211, record: nil, duration: 4000).map { $0.seconds == 3208 && $0.fromAccount } == true)
        #expect(AccountResume.start(localResume: nil, account: nil, record: nil, duration: 4000) == nil)
        // Finished here: no local resume, and the account's older position doesn't bring it back.
        #expect(AccountResume.start(localResume: nil, account: 3211, record: WatchRecord(video: video, seconds: 3990, completed: true), duration: 4000) == nil)
        var stateWithWatch = PlaybackState()
        stateWithWatch.recordWatch(video, seconds: 3995)
        #expect(stateWithWatch.resumePosition(for: video.id) == nil
                     && AccountResume.start(localResume: nil, account: 3211, record: stateWithWatch.record(for: video.id), duration: 4000) == nil,
                     "Watched to the end here, as History records it")

        // Paused or not, from the History page's own action (the shape of a signed-in FEhistory answer, 2026-11).
        func historyPage(_ label: String, _ icon: String) -> [String: Any] {
            let dialog: [String: Any] = ["confirmDialogEndpoint": ["content": ["confirmDialogRenderer": ["title": ["runs": [["text": "Pause watch history?"]]],
                                         "confirmButton": ["buttonRenderer": ["text": ["simpleText": "Pause"]]]]]]]
            let buttons: [[String: Any]] = [
                ["buttonRenderer": ["icon": ["iconType": "DELETE"], "text": ["runs": [["text": "Clear all watch history"]]]]],
                ["buttonRenderer": ["icon": ["iconType": icon], "text": ["runs": [["text": label]]], "navigationEndpoint": dialog]],
                ["buttonRenderer": ["icon": ["iconType": "SETTINGS"], "text": ["runs": [["text": "Manage all history"]]]]]]
            return ["contents": ["twoColumnBrowseResultsRenderer": ["secondaryContents": ["browseFeedActionsRenderer": ["contents": buttons]]]]]
        }
        #expect(WatchHistoryState.paused(inHistoryPage: historyPage("Pause watch history", "PAUSE_OUTLINED")) == false)
        #expect(WatchHistoryState.paused(inHistoryPage: historyPage("Turn on watch history", "PLAY_ARROW_OUTLINED")) == true)
        #expect(WatchHistoryState.paused(inHistoryPage: historyPage("Watch history", "PLAY_ARROW")) == true, "The glyph, when the words are new")
        #expect(WatchHistoryState.paused(inHistoryPage: historyPage("Something else", "PLAY_ARROW")) == nil)
        #expect(WatchHistoryState.paused(inHistoryPage: [:]) == nil && WatchHistoryState.paused(inHistoryPage: ["contents": ["buttonRenderer": ["text": ["simpleText": "Pause watch history"]]]]) == nil,
                     "Only the feed's actions count")

        // The setting: on by default; an old choice either way is kept.
        #expect(WatchHistorySetting.initialValue(previous: nil) && WatchHistorySetting.initialValue(previous: true) && !WatchHistorySetting.initialValue(previous: false))
        #expect(!BackupPreferences.keys.contains(WatchHistorySetting.key))

        // A watch too short to count: pause or leave, nothing goes, and what's there still counts toward the first report.
        ledger = WatchLedger()
        ledger.playing(true, at: 0); ledger.playing(false, at: 3)
        #expect(ledger.report(leaving: false) == nil && ledger.report(leaving: true) == nil)
        ledger.playing(true, at: 3); ledger.playing(false, at: 6)
        #expect(ledger.report(leaving: true)?.ranges == [WatchRange(start: 0, end: 6)], "Adjacent ranges (a stall, a quality switch) are one")

        // After the first, a pause needs a batch of watching; leaving sends what's left.
        ledger = WatchLedger()
        ledger.playing(true, at: 0); ledger.playing(false, at: 10)
        #expect(ledger.report(leaving: false) != nil)
        ledger.playing(true, at: 10); ledger.playing(false, at: 20)
        #expect(ledger.report(leaving: false) == nil, "A short pause sends nothing")
        let last = ledger.report(leaving: true)
        #expect(last?.playbackStart == nil && last?.ranges == [WatchRange(start: 10, end: 20)])
        #expect(last?.urls(tracking: tracking, cpn: "c").map(\.path) == ["/api/stats/watchtime"], "One watch opens once")

        // Seeks leave a gap, in either direction, and a rewatched stretch is reported as it happened. A speed change isn't an event: media time stays true.
        ledger = WatchLedger()
        ledger.playing(true, at: 0); ledger.playing(false, at: 10)
        ledger.playing(true, at: 100); ledger.playing(false, at: 110)
        ledger.playing(true, at: 5); ledger.playing(false, at: 8)
        let seeks = ledger.report(leaving: true)!
        #expect(seeks.ranges == [WatchRange(start: 0, end: 10), WatchRange(start: 100, end: 110), WatchRange(start: 5, end: 8)])
        #expect(fields(seeks.urls(tracking: tracking, cpn: "c")[1])["st"] == "0.000,100.000,5.000" && fields(seeks.urls(tracking: tracking, cpn: "c")[1])["cmt"] == "8.000")

        // Positions that can't be real add nothing.
        ledger = WatchLedger()
        ledger.playing(true, at: 50); ledger.playing(false, at: 0)        // read from the next item
        ledger.playing(true, at: .nan); ledger.playing(false, at: 60)
        ledger.playing(true, at: 1); ledger.playing(false, at: .infinity)
        ledger.playing(true, at: -5); ledger.playing(false, at: 100)
        #expect(ledger.report(leaving: true) == nil)

        // However it goes: a bounded number of requests and a bounded URL, with the leaving one kept.
        ledger = WatchLedger()
        var reports = 0
        for start in 0..<100 {
            ledger.playing(true, at: Double(start * 100)); ledger.playing(false, at: Double(start * 100) + 40)
            if ledger.report(leaving: false) != nil { reports += 1 }
        }
        #expect(reports == WatchLedger.reportLimit - 1)
        ledger.playing(true, at: 90_000); ledger.playing(false, at: 90_040)
        let leaving = ledger.report(leaving: true)
        #expect(leaving != nil && leaving!.ranges.count <= 16 && leaving!.ranges.last?.end == 90_040)
        #expect(ledger.report(leaving: true) == nil, "And then no more")

        let cpn = WatchReport.newCPN()
        #expect(cpn.count == 16 && cpn != WatchReport.newCPN() && cpn.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        // A choice to tell YouTube things, or change the account, doesn't arrive by restoring a file.
        #expect(!BackupPreferences.keys.contains("reportsWatching") && !BackupPreferences.keys.contains("cleansWatchLater"))

        // Whether a finished video leaves Watch Later.
        func cleans(enabled: Bool = true, signedIn: Bool = true, development: Bool = false, listed: Bool = true, end: Bool = false, at: Double = 590, of: Double? = 600) -> Bool {
            WatchLaterCleanup.qualifies(enabled: enabled, signedIn: signedIn, developmentSession: development, inWatchLater: listed, reachedEnd: end, position: at, duration: of)
        }
        #expect(cleans(end: true, at: 0, of: nil), "Reaching the end needs nothing else: not even a known length")
        #expect(cleans(at: 590) && cleans(at: 540), "Stopping in the outro is finished, as in History")
        #expect(!cleans(at: 500) && !cleans(at: 10), "Not this far from the end")
        #expect(!cleans(at: 590, of: nil) && !cleans(at: .nan) && !cleans(at: 590, of: .infinity))
        #expect(!cleans(enabled: false, end: true) && !cleans(signedIn: false, end: true) && !cleans(development: true, end: true) && !cleans(listed: false, end: true))
        // Agrees with what history records: the same positions count as watched there.
        for (position, duration) in [(590.0, 600.0), (540.0, 600.0), (539.0, 600.0), (500.0, 600.0), (10.0, 600.0), (170.0, 180.0), (100.0, 180.0)] {
            var state = PlaybackState()
            state.recordWatch(FeedVideo(id: "aaaaaaaaaaa", title: "t", channelID: "", channelTitle: "c", duration: duration, timestamp: nil), seconds: position)
            #expect(state.isWatched("aaaaaaaaaaa") == cleans(at: position, of: duration))
        }
    }
}
