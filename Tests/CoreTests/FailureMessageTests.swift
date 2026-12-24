import Foundation
import Testing
import TubeCore

/// What a person reads when something fails, and what the log gets.
@Suite struct FailureMessageTests {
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
}
