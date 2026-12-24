import Foundation
import Testing
import TubeCore

@Suite struct LiveTests {
    /// Shapes from real responses (November 2026): a related lockup and a search row for streams in progress, cut to the
    /// fields the parsers read. Live entries have a LIVE badge and no length; anything else without a length is still dropped.
    @Test func liveListings() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let live = #"{"contentType": "LOCKUP_CONTENT_TYPE_VIDEO", "contentId": "rFZHOHl-L8A", "contentImage": {"thumbnailViewModel": {"overlays": [{"thumbnailBottomOverlayViewModel": {"badges": [{"thumbnailBadgeViewModel": {"text": "LIVE", "badgeStyle": "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE"}}]}}]}}, "metadata": {"lockupMetadataViewModel": {"title": {"content": "lofi hip hop radio"}, "metadata": {"contentMetadataViewModel": {"metadataRows": [{"metadataParts": [{"text": {"content": "Lofi Girl"}}]}, {"metadataParts": [{"text": {"content": "10K watching"}}]}]}}}}}"#
        // The same card with an unrecognised badge: no length, not live, so not a playable listing.
        let unknown = live.replacingOccurrences(of: "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE", with: "THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT")
            .replacingOccurrences(of: "rFZHOHl-L8A", with: "aaaaaaaaaaa")
        let response = try! JSONSerialization.jsonObject(with: Data(#"{"contents": [{"lockupViewModel": \#(live)}, {"lockupViewModel": \#(unknown)}]}"#.utf8)) as! [String: Any]
        let videos = BrowseFeed.parse(response, now: now).videos
        #expect(videos.map(\.id) == ["rFZHOHl-L8A"], "A live lockup parses; a lengthless non-live one doesn't")
        #expect(videos[0].live == true && videos[0].duration == nil && videos[0].timestamp == now.timeIntervalSince1970,
                     "Live: no length, listed as of now")
        #expect(videos[0].channelTitle == "Lofi Girl")
        #expect(videos[0].views == "10K watching", "\(videos[0].views ?? "nil")")
        // A channel's own Live tab (Lofi Girl, recorded November 2026): one row, the audience alone. It was read as the channel's name,
        // so the count was lost.
        let tab = live.replacingOccurrences(of: #"{"metadataParts": [{"text": {"content": "Lofi Girl"}}]}, "#, with: "")
        let onTab = BrowseFeed.parse(try! JSONSerialization.jsonObject(with: Data(#"{"contents": [{"lockupViewModel": \#(tab)}]}"#.utf8)) as! [String: Any], now: now).videos
        #expect(onTab.first?.views == "10K watching" && onTab.first?.channelTitle == "" && onTab.first?.live == true, "\(onTab)")
        let recorded = live.replacingOccurrences(of: "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE", with: "THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT")
            .replacingOccurrences(of: #""text": "LIVE""#, with: #""text": "12:34""#).replacingOccurrences(of: "10K watching", with: "1.2M views")
            .replacingOccurrences(of: "rFZHOHl-L8A", with: "eeeeeeeeeee")
        let plain = BrowseFeed.parse(try! JSONSerialization.jsonObject(with: Data(#"{"contents": [{"lockupViewModel": \#(recorded)}]}"#.utf8)) as! [String: Any], now: now).videos
        #expect(plain.first?.views == "1.2M views" && plain.first?.live == nil && plain.first?.duration == 754, "\(plain)")
        // A recording of a stream that ran for years: its badge groups the hours. Read as no length, it was dropped from the Live tab.
        let years = recorded.replacingOccurrences(of: #""text": "12:34""#, with: #""text": "20,772:51:34""#)
        let long = BrowseFeed.parse(try! JSONSerialization.jsonObject(with: Data(#"{"contents": [{"lockupViewModel": \#(years)}]}"#.utf8)) as! [String: Any], now: now).videos
        #expect(long.first?.duration == Double(20_772 * 3600 + 51 * 60 + 34), "\(long)")

        let row = #"{"contents":[{"videoRenderer":{"videoId":"J4lbi9rXDr8","title":{"runs":[{"text":"Radio"}]},"lengthText":null,"publishedTimeText":null,"viewCountText":{"runs":[{"text":"80"},{"text":" watching"}]},"badges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_LIVE_NOW","label":"LIVE"}}]}},{"videoRenderer":{"videoId":"bbbbbbbbbbb","title":{"runs":[{"text":"No length"}]}}}]}"#
        let rows = SearchResults.parse(try! JSONSerialization.jsonObject(with: Data(row.utf8)) as! [String: Any], now: now).videos
        #expect(rows.map(\.id) == ["J4lbi9rXDr8"] && rows[0].live == true, "The older row format's LIVE badge too")
        #expect(rows[0].views == "80 watching", "\(rows[0].views ?? "nil")")
        // A bare count (search's rows) is labelled like every other list; anything else is shown as given.
        #expect(FeedVideo.labeledViews("652K") == "652K views" && FeedVideo.labeledViews("1,234") == "1,234 views")
        #expect(FeedVideo.labeledViews("1.2M views") == "1.2M views" && FeedVideo.labeledViews("80 watching") == "80 watching" && FeedVideo.labeledViews("No views") == "No views")

        // A length filter is asking for recordings; with none, the stream stays.
        #expect(SearchFilter(length: .any).admits(videos[0], now: now))
        #expect(!SearchFilter(length: .short).admits(videos[0], now: now) && !SearchFilter(length: .long).admits(videos[0], now: now))
        // Older saved files have no such key.
        let saved = try! JSONDecoder().decode(FeedVideo.self, from: Data(#"{"id":"aaaaaaaaaaa","title":"t","channelID":"","channelTitle":"","duration":60,"timestamp":1}"#.utf8))
        #expect(saved.live == nil)
    }

    /// As the helper says it, and as the player showed it, options and all.
    static let botCheck = "ERROR: [youtube] abcdefghijk: Sign in to confirm you’re not a bot. This helps protect our community. Use --cookies-from-browser or --cookies for the authentication. See  https://github.com/yt-dlp/yt-dlp/wiki/FAQ  for how to manually pass cookies"

    /// Whatever the helper says, a page and the player say something a person can act on.
    @Test func theHelpersWordsStayInTheLog() {
        for raw in [Self.botCheck, "ERROR: [youtube:tab] @someone: Unable to extract yt initial data; please report this issue on https://github.com/yt-dlp/yt-dlp/issues. Confirm you are on the latest version using  yt-dlp -U",
                    "WARNING: [youtube] Falling back to --ignore-errors", "Traceback (most recent call last):\n  File \"x.py\"",
                    "ERROR: unable to download video data: HTTP Error 403: Forbidden"] {
            for said in [FailureMessage.summary(raw), FailureMessage.pageSummary(raw)] {
                #expect(said == FailureMessage.unexplained || said == FailureMessage.Kind.botCheck.message, "\(said)")
            }
        }
        #expect(FailureMessage.logReason("ERROR: [youtube] abcdefghijk: Something new") == "Something new")
        #expect(FailureMessage.Kind.botCheck.retryable && !FailureMessage.Kind.botCheck.videoSpecific && RequestPacer.isThrottle(message: Self.botCheck))
    }

    /// Up Next names what it goes on past, whatever its title says, and the notice shows that as it is.
    @Test func whatWasSkippedAndWhy() {
        #expect(FailureMessage.skipped("Home", because: FailureMessage.Kind.privateVideo.message) == "Skipped “Home”. This video is private.")
        #expect(FailureMessage.skipped("Final", because: FailureMessage.paid(channel: "Peacock", live: true)) == "Skipped “Final”. This is a paid Peacock broadcast.")
        for kind in FailureMessage.Kind.allCases where kind.videoSpecific {
            let said = FailureMessage.skipped("Video unavailable. This video is private", because: kind.message)
            #expect(FailureMessage.summary(said) == said && said.count < 130, "\(said)")
        }
    }

    /// Helper errors become one of a few causes the player can act on; anything unrecognised is said plainly.
    @Test func failureKinds() {
        let cases: [(String, FailureMessage.Kind)] = [
            ("ERROR: [youtube] abcdefghijk: Sign in to confirm your age. This video may be inappropriate for some users.", .ageRestricted),
            ("ERROR: [youtube] abcdefghijk: The uploader has not made this video available in your country", .regionBlocked),
            ("ERROR: [youtube] abcdefghijk: Premieres in 3 hours", .upcoming),
            ("ERROR: [youtube] abcdefghijk: This live event will begin in a few moments.", .upcoming),
            ("ERROR: [youtube] abcdefghijk: Video unavailable. This video has been removed by the uploader", .removed),
            ("ERROR: [youtube] abcdefghijk: Private video. Sign in if you've been granted access to this video", .privateVideo),
            ("ERROR: [youtube] abcdefghijk: Join this channel to get access to members-only content like this video", .membersOnly),
            ("ERROR: [youtube] aaaaaaaaaaa: This video is unavailable", .removed),
            ("ERROR: [youtube] removedVid1: Video unavailable. This video is private", .privateVideo),
            ("ERROR: Something new went wrong", .other),
            (Self.botCheck, .botCheck),
        ]
        for (raw, kind) in cases {
            let message = FailureMessage.summary(raw)
            #expect(FailureMessage.Kind(message: message) == kind, "\(raw) -> \(message)")
        }
        #expect(FailureMessage.summary("ERROR: Something new went wrong") == FailureMessage.unexplained)
        #expect(FailureMessage.summary("Something of the app’s own.") == "Something of the app’s own.")
        // A rate limit starts as a removed video's message does, and must not hide the video: no cause of its own, worth retrying.
        for raw in ["ERROR: [youtube] abcdefghijk: Video unavailable. This content isn't available, try again later. Your account has been rate-limited by YouTube for up to an hour. It is recommended to use `-t sleep`",
                    "ERROR: [youtube] abcdefghijk: Video unavailable. YouTube is requiring a captcha challenge before playback"] {
            let kind = FailureMessage.Kind(message: FailureMessage.summary(raw))
            #expect(kind == .other && kind.retryable && !kind.videoSpecific && FailureMessage.summary(raw) == FailureMessage.rateLimited)
            #expect(UnavailableVideos.reason(forFailure: raw) == nil && RequestPacer.isThrottle(message: raw))
        }
        // The log gets the cause, or the words without the ID and address.
        #expect(FailureMessage.logReason("ERROR: [youtube] abcdefghijk: Premieres in 3 hours") == "upcoming")
        #expect(FailureMessage.logReason("WARNING: x\nERROR: [youtube] abcdefghijk: Requested format is not available. See https://example.com/abcdefghijk") == "Requested format is not available. See YouTube")
        #expect(FailureMessage.Kind(message: FailureMessage.unreachable) == .offline && FailureMessage.Kind.offline.retryable)
        #expect(FailureMessage.Kind(message: FailureMessage.Kind.sessionRejected.message) == .sessionRejected)
        #expect(!FailureMessage.Kind.removed.retryable)
        // What the app says of its own accord comes through as it is, and is known again.
        for kind in FailureMessage.Kind.allCases where kind != .other { #expect(FailureMessage.Kind(message: FailureMessage.summary(kind.message)) == kind) }
        // A private or removed video's failure is that video's; the network, the session and the unexplained aren't.
        #expect(FailureMessage.Kind.privateVideo.videoSpecific && FailureMessage.Kind.removed.videoSpecific && FailureMessage.Kind.upcoming.videoSpecific)
        #expect(FailureMessage.Kind.short.videoSpecific && !FailureMessage.Kind.short.retryable, "a Short stays one")
        #expect(!FailureMessage.Kind.offline.videoSpecific && !FailureMessage.Kind.sessionRejected.videoSpecific && !FailureMessage.Kind.other.videoSpecific)
    }

    /// The suggest endpoint's JSONP, as returned (November 2026), and recent-search bookkeeping.
    @Test func searchSuggestions() {
        let body = #"window.google.ac.h(["swift concur",[["swift concurrency",0,[512]],["Swift Concurrency",0,[512]],["swift concur",0],["swift concurrency explained",0,[512]]],{"k":1,"q":"x"}])"#
        #expect(SearchSuggestions.parse(body, query: "swift concur") == ["swift concurrency", "swift concurrency explained"])
        #expect(SearchSuggestions.parse(body, query: "x", limit: 1).count == 1)
        #expect(SearchSuggestions.parse("<html>nope</html>", query: "x").isEmpty && SearchSuggestions.parse("f([1])", query: "x").isEmpty)
        #expect(SearchSuggestions.url(for: "a b&c")?.query?.contains("q=a%20b%26c") == true)
        var recent = SearchSuggestions.remembering("Swift", in: [])
        recent = SearchSuggestions.remembering("rust", in: recent)
        recent = SearchSuggestions.remembering("swift", in: recent)
        #expect(recent == ["swift", "rust"], "\(recent)")
        #expect(SearchSuggestions.remembering("  ", in: recent) == recent)
        #expect(SearchSuggestions.remembering("x", in: (0..<30).map(String.init)).count == 20)
    }

    @Test func dailyBackups() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 UTC
        #expect(DailyBackups.name(for: day) == "2027-01-15")
        #expect(DailyBackups.isDue(existing: ["2027-01-14"], now: day) && !DailyBackups.isDue(existing: ["2027-01-15"], now: day))
        let names = (1...9).map { String(format: "2027-01-%02d", $0) } + ["notes.txt"]
        #expect(DailyBackups.expired(names) == ["2027-01-01", "2027-01-02"], "\(DailyBackups.expired(names))")
        #expect(DailyBackups.expired(["2027-01-01"]).isEmpty)
        func stopped(_ existing: [String], began: Double = -100) -> String? {
            DailyBackups.stoppedSince(existing: existing, began: day + began * 86_400, now: day).map(DailyBackups.name)
        }
        #expect(stopped(["2027-01-12", "2027-01-11"]) == nil && stopped(["2027-01-11", "2027-01-10", "Notes"]) == "2027-01-11")
        #expect(stopped([], began: -3) == nil && stopped([], began: -5) == "2027-01-10")
    }
}
