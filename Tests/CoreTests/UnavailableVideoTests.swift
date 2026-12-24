import Foundation
import Testing
import TubeCore

@Suite struct UnavailableVideoTests {
    /// What a failed resolve says about the video, kept so the feeds can leave out what YouTube no longer serves.
    @Test func unavailableVideos() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        // The helper's own wording for a private video and a removed one, and the others it gives.
        let privateError = "ERROR: [youtube] privateVid1: Private video. If the owner of this video has granted you access, please sign in."
        let removedError = "ERROR: [youtube] removedVid1: Video unavailable. This video has been removed by the uploader"
        #expect(UnavailableVideos.reason(forFailure: privateError) == .privateVideo)
        #expect(UnavailableVideos.reason(forFailure: removedError) == .removed)
        #expect(UnavailableVideos.reason(forFailure: "ERROR: [youtube] abcdefghijk: Join this channel to get access to members-only content like this video") == .membersOnly)
        #expect(UnavailableVideos.reason(forFailure: "ERROR: [youtube] abcdefghijk: Sign in to confirm your age. This video may be inappropriate for some users.") == .ageRestricted)
        #expect(UnavailableVideos.reason(forFailure: "ERROR: [youtube] abcdefghijk: The uploader has not made this video available in your country") == .regionBlocked)
        // Nothing about the video itself: never kept.
        for raw in ["ERROR: [youtube] abcdefghijk: Premieres in 3 hours", FailureMessage.unreachable, "YouTube didn’t answer. Try again.",
                    FailureMessage.Kind.sessionRejected.message, "", "Sign in to confirm you’re not a bot"] {
            #expect(UnavailableVideos.reason(forFailure: raw) == nil, Comment(rawValue: raw))
        }
        #expect(UnavailableVideos.Reason.privateVideo.gone && UnavailableVideos.Reason.removed.gone)
        #expect(UnavailableVideos.reason(forFailure: FailureMessage.Kind.short.message) == .short && UnavailableVideos.Reason.short.gone, "Shorts are never shown")
        #expect(!UnavailableVideos.Reason.membersOnly.gone && !UnavailableVideos.Reason.ageRestricted.gone && !UnavailableVideos.Reason.regionBlocked.gone)

        var known = UnavailableVideos()
        #expect(known.record("privateVid1", .privateVideo, now: now) && known.record("removedVid1", .removed, now: now))
        #expect(known.record("members0001", .membersOnly, now: now) == true)
        #expect(!known.record("not an id", .removed, now: now) && !known.record("", .removed, now: now) && !known.record("abc/defghij", .removed, now: now), "only video IDs")
        #expect(known.goneIDs(now: now) == ["privateVid1", "removedVid1"], "members-only isn't gone")
        #expect(known.reason(for: "members0001", now: now) == .membersOnly && known.reason(for: "unknown0000", now: now) == nil)
        // The same finding again within a day changes nothing, so a second look-ahead doesn't write.
        #expect(known.record("privateVid1", .privateVideo, now: now.addingTimeInterval(3_600)) == false)
        #expect(known.record("privateVid1", .privateVideo, now: now.addingTimeInterval(2 * 86_400)) == true, "a day later it's a fresh sighting")
        #expect(known.record("members0001", .removed, now: now.addingTimeInterval(60)) == true, "a new reason replaces the old")
        // Re-checked after a week: due, it no longer counts, and pruning drops it.
        let week = now.addingTimeInterval(UnavailableVideos.recheckAfter + 120)
        #expect(known.goneIDs(now: week) == ["privateVid1"] && known.reason(for: "removedVid1", now: week) == nil)
        known.prune(now: week)
        #expect(known.entries.keys.sorted() == ["privateVid1"])
        // Played after all: cleared.
        #expect(known.clear("privateVid1") && !known.clear("privateVid1") && known.entries.isEmpty)
        // Bounded: the oldest go first.
        var many = UnavailableVideos()
        for index in 0..<(UnavailableVideos.limit + 20) {
            many.record(String(format: "vid%08d", index), .removed, now: now.addingTimeInterval(Double(index)))
        }
        #expect(many.entries.count == UnavailableVideos.limit && many.entries["vid00000000"] == nil && many.entries[String(format: "vid%08d", UnavailableVideos.limit + 19)] != nil)
        // Saved and read back.
        let data = try! JSONEncoder().encode(many)
        #expect(try! JSONDecoder().decode(UnavailableVideos.self, from: data) == many)
        #expect((try? JSONDecoder().decode(UnavailableVideos.self, from: Data("{\"entries\":{\"x\":{\"reason\":\"nope\",\"seen\":0}}}".utf8))) == nil)
    }
}
