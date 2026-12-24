import Foundation
import Testing
import TubeCore

@Suite struct EdgeTests {
    @Test func backoffEdges() {
        let start = Date(timeIntervalSince1970: 1_000)
        func after(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        var backoff = RetryBackoff(base: 60, limit: 1000)
        // Each failure doubles from the time it happened: 60, 120, 240, 480, then the limit.
        for (failures, wait) in [(1, 60.0), (2, 120), (3, 240), (4, 480), (5, 960), (6, 1000), (7, 1000)] {
            backoff.recordFailure("k", now: start)
            #expect(!backoff.allows("k", now: after(wait - 0.001)) && backoff.allows("k", now: after(wait)), "\(failures) failures wait \(wait) s")
        }
        // A later failure counts from then, not from the first.
        backoff.recordFailure("k", now: after(5000))
        #expect(!backoff.allows("k", now: after(5999)) && backoff.allows("k", now: after(6000)))
        // Success forgets the count, so the next failure starts over; only that key.
        backoff.recordFailure("other", now: start)
        backoff.recordSuccess("k")
        backoff.recordFailure("k", now: start)
        #expect(backoff.allows("k", now: after(60)), "the wait starts from the base again")
        #expect(!backoff.allows("other", now: after(59)))
        backoff.recordSuccess("never failed")
        // Thousands of failures don't overflow past the limit into a zero or infinite wait.
        var many = RetryBackoff(base: 60, limit: 1800)
        for _ in 0..<5000 { many.recordFailure("k", now: start) }
        #expect(!many.allows("k", now: after(1799)) && many.allows("k", now: after(1800)))
        var small = RetryBackoff(base: 100, limit: 10)
        small.recordFailure("k", now: start)
        #expect(small.allows("k", now: after(10)), "the limit wins over a larger base")
        // At most 64 keys are remembered: the one that would have been allowed soonest goes first.
        var crowded = RetryBackoff(base: 60, limit: 60)
        for index in 0...64 { crowded.recordFailure("k\(index)", now: after(Double(index))) }
        #expect(crowded.allows("k0", now: start), "forgotten")
        #expect(!crowded.allows("k1", now: start) && !crowded.allows("k64", now: start), "the rest are remembered")
    }

    @Test func prefetchTable() {
        for lowPower in [false, true] { for hot in [false, true] { for starved in [false, true] { for expensive in [false, true] { for constrained in [false, true] {
            let conditions = PrefetchPolicy.Conditions(lowPower: lowPower, hot: hot, starved: starved, expensiveNetwork: expensive, constrainedNetwork: constrained)
            let open = !lowPower && !hot && !expensive && !constrained
            #expect(PrefetchPolicy.allows(.queue, conditions) == open, "\(conditions)")
            #expect(PrefetchPolicy.allows(.browsing, conditions) == (open && !starved), "\(conditions)")
        } } } } }
    }

    @Test func loopEdges() {
        var loop = ABLoop()
        loop.mark(at: .nan); loop.mark(at: .infinity)
        #expect(loop.isOff, "time that isn't known marks nothing")
        loop.mark(at: -3)
        #expect(loop.start == 0, "a start can't be before the video")
        loop = ABLoop(); loop.mark(at: 10); loop.mark(at: .nan)
        #expect(loop.start == 10 && loop.range == nil)
        loop.mark(at: 10.49)
        #expect(loop.range == nil, "just under the shortest loop")
        loop.mark(at: 10.5)
        #expect(loop.range == 10.0..<10.5, "exactly the shortest loop")
        loop = ABLoop(); loop.mark(at: 10); loop.mark(at: 9.5)
        #expect(loop.range == 9.5..<10.0, "exactly the shortest, the other way round")
        loop = ABLoop(); loop.mark(at: 10); loop.mark(at: 9.51)
        #expect(loop.range == nil && loop.start == 10)
        loop = ABLoop(); loop.mark(at: 10); loop.mark(at: 20); loop.mark(at: .nan)
        #expect(loop.range == 10.0..<20.0, "unknown time doesn't turn it off")

        var menu = ABLoop()
        menu.setStart(-4)
        #expect(menu.start == 0 && menu.range == nil)
        menu.setEnd(0.49)
        #expect(menu.end == nil)
        menu.setEnd(0.5)
        #expect(menu.range == 0.0..<0.5)
        menu = ABLoop(); menu.setEnd(0.2)
        #expect(menu.isOff, "an end too near the beginning doesn't turn looping on")
        menu = ABLoop(); menu.setStart(10); menu.setEnd(20)
        menu.setStart(19.5)
        #expect(menu.range == 19.5..<20.0, "the shortest loop stays")
        menu.setStart(19.51)
        #expect(menu.range == nil && menu.start == 19.51)
        menu = ABLoop(); menu.setStart(10); menu.setEnd(20); menu.setEnd(30)
        #expect(menu.range == 10.0..<30.0, "a new end moves it")

        var set = ABLoop(); set.setStart(10); set.setEnd(20)
        #expect(set.landing(skippingFrom: 15, to: 20) == 10, "landing exactly on the end goes round")
        #expect(set.landing(skippingFrom: 15, to: 19.99) == 19.99)
        #expect(set.landing(skippingFrom: 20, to: 25) == 25, "already at the end: the boundary observer's business")
        #expect(set.landing(skippingFrom: 5, to: 25) == 10, "from before the section too")
        var open = ABLoop(); open.setStart(10)
        #expect(open.landing(skippingFrom: 15, to: 25) == 25 && !open.keepsPlaying(0..<20), "no end, nothing to hold")
        #expect(set.keepsPlaying(10..<12) && !set.keepsPlaying(5..<10), "a segment's start is in it, its end isn't")
        #expect(set.endsWithVideo(duration: 20.5) && !set.endsWithVideo(duration: 20.51), "the last half second")
        #expect(set.endsWithVideo(duration: 19), "a listed length shorter than the end")
        #expect(!set.endsWithVideo(duration: .nan) && !set.endsWithVideo(duration: .infinity) && !open.endsWithVideo(duration: 10))
    }

    @Test func sponsorEdges() {
        // Stepping back over a stretch that was skipped goes past it, by what was really watched; back inside it, it would only skip again.
        let skipped: [Range<Double>] = [100..<160, 300..<330]
        #expect(SponsorRanges.steppingBack(10, from: 165, over: skipped) == 95)
        #expect(abs(SponsorRanges.steppingBack(5, from: 160.03, over: skipped) - 95.03) < 0.001, "where the skip leaves you")
        #expect(SponsorRanges.steppingBack(10, from: 180, over: skipped) == 170 && SponsorRanges.steppingBack(10, from: 50, over: skipped) == 40)
        #expect(SponsorRanges.steppingBack(200, from: 340, over: skipped) == 50, "over both")
        #expect(SponsorRanges.steppingBack(10, from: 130, over: skipped) == 120, "let play, it's like any other stretch")
        #expect(SponsorRanges.steppingBack(10, from: 5, over: skipped) == 0 && SponsorRanges.steppingBack(5, from: 31, over: [0..<30]) == 0)
        func segments(_ list: [(String, Double, Double)], submitted: Double? = nil) -> [SponsorSegment] {
            let body = list.map { #"{"segment":[\#($0.1),\#($0.2)],"category":"\#($0.0)"\#(submitted.map { #","videoDuration":\#($0)"# } ?? "")}"# }.joined(separator: ",")
            return try! JSONDecoder().decode([SponsorSegment].self, from: Data("[\(body)]".utf8))
        }
        let all = Set(SponsorRanges.allCategories)
        func labels(_ list: [(String, Double, Double)], categories: Set<String> = all) -> [String] {
            SponsorRanges.skipRanges(segments(list), duration: nil, categories: categories).map(\.label)
        }
        // Every category has a name of its own, and no name is the raw API word for one that reads badly.
        let names = SponsorRanges.allCategories.map { labels([($0, 1, 2)])[0] }
        #expect(names == ["sponsor", "self-promotion", "subscribe reminder", "intro", "end card", "preview"])
        // Order is by position, not arrival; the same kind twice is one kind; a kind returning after another isn't repeated.
        #expect(labels([("sponsor", 5, 9), ("intro", 1, 6)]) == ["intro and sponsor"])
        #expect(labels([("sponsor", 1, 5), ("sponsor", 4, 9)]) == ["sponsor"])
        #expect(labels([("sponsor", 1, 5), ("intro", 4, 9), ("sponsor", 8, 12)]) == ["sponsor and intro"])
        // Merged kinds count, not segments: a third kind makes the wording general.
        #expect(labels([("sponsor", 1, 5), ("intro", 4, 9), ("outro", 8, 12)]) == ["segment"])
        // A word Settings doesn't know, if it is ever asked for, never shows the raw API name.
        #expect(labels([("filler", 1, 2)], categories: ["filler"]) == ["segment"])
        #expect(labels([("filler", 1, 2), ("sponsor", 1.5, 3)], categories: ["filler", "sponsor"]) == ["segment and sponsor"])
        #expect(SkipRange(range: 0..<1, categories: []).label == "segment")
        // A category that's off leaves no trace in the label of what it touched.
        #expect(labels([("sponsor", 1, 5), ("intro", 4, 9)], categories: ["sponsor"]) == ["sponsor"])

        // Duration: exactly two seconds off still matches the video, a little more is another upload.
        func kept(submitted: Double, duration: Double = 100) -> Bool { !SponsorRanges.skipRanges(segments([("sponsor", 1, 2)], submitted: submitted), duration: duration).isEmpty }
        #expect(kept(submitted: 102) && kept(submitted: 98) && !kept(submitted: 102.01) && !kept(submitted: 97.99))
        #expect(kept(submitted: 0), "an unknown submitted length doesn't reject")
        func clipped(_ start: Double, _ end: Double, duration: Double = 100) -> [Range<Double>] { SponsorRanges.skipRanges(segments([("sponsor", start, end)]), duration: duration).map(\.range) }
        #expect(clipped(90, 101) == [90.0..<100.0], "exactly a second over ends with the video")
        #expect(clipped(100, 100.5).isEmpty && clipped(100.2, 100.5).isEmpty, "wholly past the end there is nothing left to skip")
        #expect(clipped(0, 100) == [0.0..<100.0], "the whole video is a range; what to do about it is the player's")
        #expect(clipped(5, 5).isEmpty && clipped(6, 5).isEmpty)
        #expect(SponsorRanges.skipRanges([], duration: 100).isEmpty)
    }

    @Test func playlistPageEdges() {
        func lockup(_ id: Any, title: Any = "Trips", sources: Any = [] as [Any]) -> [String: Any] {
            let image: [String: Any] = ["sources": sources]
            return ["lockupViewModel": ["contentId": id, "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST",
                                        "metadata": ["lockupMetadataViewModel": ["title": ["content": title]]],
                                        "contentImage": ["collectionThumbnailViewModel": ["primaryThumbnail": ["thumbnailViewModel": ["image": image]]]]]]
        }
        let more: [String: Any] = ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "next"]]]]
        func first(_ items: [[String: Any]]) -> [String: Any] { ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": items]]] }
        func later(_ items: [[String: Any]]) -> [String: Any] { ["onResponseReceivedActions": [["appendContinuationItemsAction": ["continuationItems": items]]]] }

        // A continuation reads like a first page, and the last page has no token.
        let second = PlaylistList.parse(later([lockup("PLtwo"), more]))
        #expect(second.playlists.map(\.id) == ["PLtwo"] && second.continuation == "next" && second.recognized)
        let last = PlaylistList.parse(later([lockup("PLthree")]))
        #expect(last.playlists.map(\.id) == ["PLthree"] && last.continuation == nil && last.recognized)
        // Nothing on the page but a token still pages; a page of nothing is empty rather than unreadable.
        let tokenOnly = PlaylistList.parse(later([more]))
        #expect(tokenOnly.playlists.isEmpty && tokenOnly.continuation == "next" && tokenOnly.recognized)
        let empty = PlaylistList.parse(first([]))
        #expect(empty.playlists.isEmpty && empty.continuation == nil && empty.recognized)
        // A response of another shape reads as unrecognized, so it fails instead of looking like an empty account.
        let other = PlaylistList.parse(["alerts": [["text": "Sign in"]]])
        #expect(other.playlists.isEmpty && !other.recognized)
        #expect(!PlaylistList.parse([:]).recognized)
        // One bad entry costs only itself.
        let mixed = PlaylistList.parse(first([lockup(12), lockup("PLnotitle", title: ""), lockup("PLnumber", title: 7), lockup("PLgood"), ["lockupViewModel": "junk"], more]))
        #expect(mixed.playlists.map(\.id) == ["PLgood"] && mixed.continuation == "next")
        let bare = mixed.playlists[0]
        #expect(bare.count == nil && bare.thumbnailURL == nil, "no badge and no picture are fine")
        // Sources with no width rank last rather than dropping the list's only picture.
        let pictured = PlaylistList.parse(first([lockup("PLpic", sources: [["url": "https://i.ytimg.com/a.jpg"], ["url": "https://i.ytimg.com/b.jpg", "width": 10]] as [Any])]))
        #expect(pictured.playlists[0].thumbnailURL?.lastPathComponent == "b.jpg")

        #expect(Playlist.validID("PL") && !Playlist.validID("P") && !Playlist.validID(""))
        #expect(Playlist.validID(String(repeating: "a", count: 64)) && !Playlist.validID(String(repeating: "a", count: 65)))
        for bad in ["PL abc", "PL/abc", "PL?x=1", "PLabc\n", "PL%2F", "PLé"] { #expect(!Playlist.validID(bad), Comment(rawValue: bad)) }
        #expect(Playlist(id: "PLx", title: "").page == "playlist:PLx" && Playlist.isPage("playlist:") && !Playlist.isPage("Playlist:PLx"))
    }

    /// A `personal.json` or backup from before the 2026-12-16 trim, with every key that version wrote, still loads and merges: keys
    /// this version no longer keeps are ignored, and what it does keep comes through.
    private func checkOldPersonalState(one: String, two: String) {
        let video = #"{"id":"00000000001","title":"T","channelID":"\#(one)","channelTitle":"Ch","duration":600,"timestamp":1700000000}"#
        let other = #"{"id":"00000000002","title":"Other","channelID":"\#(two)","channelTitle":"Ch2"}"#
        let old = #"""
        {"favorites":[{"id":"\#(one)","title":"Ch"}],
         "moments":[{"id":"6F1A6C1E-9B8E-4C6B-8F55-3D2C1B0A9F8E","video":\#(video),"seconds":95.5,"note":"A note","quote":"A line","created":700000000}],
         "hiddenChannels":[{"id":"\#(two)","title":"Ch2"}],
         "groups":[{"id":"0C7E2B5A-1D3F-4E6A-9B8C-7D6E5F4A3B2C","name":"Science","channelIDs":["\#(two)","\#(one)"]}],
         "collections":[{"id":"5D4C1F6B-7F43-4C51-9C1E-2B6A7E1D9A10","name":"Picks","videos":[\#(other)]},
                        {"id":"00000000-0000-4000-8000-0000574C4154","name":"Watch Later","videos":[\#(video)]}],
         "queuedUploadChannels":["\#(one)"],"notInterestedChannels":["\#(two)"],
         "channelRules":{"\#(one)":{"notifies":true,"downloadsNewest":3,"skipsInbox":true},"\#(two)":{"notifies":true,"skipsInbox":true,"introSkip":15,"downloadsNewest":5}}}
        """#
        guard var state = try? JSONDecoder().decode(PersonalState.self, from: Data(old.utf8)) else { Issue.record("an old personal state loads"); return }
        state.validate()
        #expect(state.hiddenChannels.map(\.id) == [two])
        let written = String(data: try! JSONEncoder().encode(state), encoding: .utf8)!
        #expect(["moments", "collections", "groups", "favorites", "queuedUploadChannels", "notifies", "downloadsNewest", "skipsInbox", "notInterestedChannels", "channelRules"].allSatisfy { !written.contains("\"\($0)\"") }, "what's no longer kept isn't written back")
        let reread = try! JSONDecoder().decode(PersonalState.self, from: Data(written.utf8))
        #expect(reread.hiddenChannels.map(\.id) == [two])
        // Restoring or merging an old backup: the same decoding, then a merge into this Mac's state.
        var here = PersonalState()
        here.merge(state); here.merge(state)
        #expect(here.hiddenChannels.map(\.id) == [two])
    }

    @Test func backupRoundTrips() {
        func through<T: Codable>(_ value: T) -> T { try! JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)) }
        let one = "UC" + String(repeating: "a", count: 22), two = "UC" + String(repeating: "b", count: 22)
        let video = FeedVideo(id: "00000000001", title: "Título ✓", channelID: one, channelTitle: "Ch", duration: 600, timestamp: 1_700_000_000)
        let other = FeedVideo(id: "00000000002", title: "Other", channelID: two, channelTitle: "Ch2", duration: nil, timestamp: nil)

        var personal = PersonalState()
        personal.hiddenChannels = [Channel(id: two, title: "Ch2")]
        personal.validate()
        var back = through(personal)
        back.validate()
        #expect(back.hiddenChannels.map(\.id) == [two])
        // Merging is idempotent for all of it, with what this Mac has first.
        var merged = back
        merged.merge(personal); merged.merge(personal)
        #expect(merged.hiddenChannels.count == 1)
        // Bounds hold on what arrives, however large.
        var flood = PersonalState()
        flood.hiddenChannels = (0..<3000).map { Channel(id: "UC" + String(format: "%022d", $0), title: "") }
        flood.validate()
        #expect(flood.hiddenChannels.count == 2000)
        // A file missing what every version wrote is damaged, not empty.
        #expect((try? JSONDecoder().decode(PersonalState.self, from: Data(#"{"favorites":[]}"#.utf8))) == nil)
        checkOldPersonalState(one: one, two: two)

        var playback = PlaybackState(queueLimit: 7)
        #expect(playback.enqueue(other) && playback.enqueue(video))
        playback.recordWatch(other, seconds: 5, completed: true, at: Date(timeIntervalSince1970: 1_000), settled: false)
        playback.recordWatch(video, seconds: 30, at: Date(timeIntervalSince1970: 2_000))
        playback.dismiss(["00000000003", "00000000004"])
        let restored = through(playback)
        #expect(restored.queue == playback.queue, "queue order")
        #expect(restored.history == playback.history, "records, including their dates")
        let shuffled = PlaybackState(history: playback.history.reversed())
        #expect(shuffled.history == playback.history, "newest first whatever the file's order")
        #expect(restored.dismissed == ["00000000003", "00000000004"] && restored.isDismissed("00000000004"), "the lookup comes back with the list")
        #expect(restored.resumePosition(for: video.id) == playback.resumePosition(for: video.id) && restored.isWatched(other.id))
        // Older files, and absurd limits in a damaged one.
        #expect(through(PlaybackState()).dismissed.isEmpty)
        let old = try! JSONDecoder().decode(PlaybackState.self, from: Data(#"{"queue":[],"history":[]}"#.utf8))
        #expect(old.dismissed.isEmpty && old.queue.isEmpty && old.history.isEmpty)
        let wild = try! JSONDecoder().decode(PlaybackState.self, from: Data(#"{"queueLimit":-5,"historyLimit":1}"#.utf8))
        #expect(wild.queueLimit == 500, "the limit is the app's, whatever an older file says")
        let unique = PlaybackState(queue: [video, video], history: [WatchRecord(video: video, seconds: 1, completed: false), WatchRecord(video: video, seconds: 2, completed: false)])
        #expect(unique.queue.count == 1 && unique.history.count == 1, "the same video once")
    }

    /// Each of these trapped, or kept a nonsense value, before: found by feeding extremes to the public entry points.
    @Test func extremeValues() {
        #expect(!PlaybackTime.format(1e300).isEmpty && PlaybackTime.format(-5) == "0:00" && PlaybackTime.format(.nan) == "0:00")
        let sheet = Storyboard.Sheet(url: URL(string: "https://i.ytimg.com/a.jpg")!, duration: 10)
        #expect(Storyboard(sheets: [sheet], columns: 1 << 32, rows: 1 << 32, fps: 1) == nil)
        var loop = ABLoop(); loop.mark(at: 0); loop.mark(at: -1)
        #expect(loop.end == nil, "a press before the start of the video is at its start")
        let id = "dQw4w9WgXcQ"
        for bad in ["t=1e300", "t=0x10", "t=99999999999999h"] { #expect(VideoLink.startTime("https://youtu.be/\(id)?\(bad)") == nil, Comment(rawValue: bad)) }
        #expect(VideoLink.startTime("https://youtu.be/\(id)?t=42s") == 42 && VideoLink.startTime("https://youtu.be/\(id)?t=1m2s") == 62 && VideoLink.startTime("https://youtu.be/\(id)?t=1.5") == 1.5)
        let cues = [CaptionCue(start: 0, end: 100, text: "long"), CaptionCue(start: 40, end: 41, text: "short")]
        #expect(WebVTT.active(in: cues, at: 80)?.text == "long", "a long cue outlasts a short one inside it")
        let now = Date(timeIntervalSince1970: 1_000_000)
        let urls = ["https://x.invalid/?expire=nan", "https://x.invalid/?expire=1001200"].map { URL(string: $0)! }
        #expect(StreamExpiry.reuseUntil(urls, now: now).timeIntervalSince1970 == 1_000_600, "a bad expiry doesn't hide a good one")
        #expect((try? BackupPreferences.validate("maxHeight", 720.5 as NSNumber)) == nil && (try? BackupPreferences.validate("maxHeight", 720 as NSNumber)) != nil)
    }
}
