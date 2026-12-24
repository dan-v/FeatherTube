import Foundation
import Testing
import TubeCore

@Suite struct PlaylistPageTests {
    @Test func playlistPage() {
        // Counts, as YouTube words them.
        #expect(PlaylistTotals.videoCount("16 videos") == 16 && PlaylistTotals.videoCount("1 video") == 1)
        #expect(PlaylistTotals.videoCount("1,234 videos") == 1_234 && PlaylistTotals.videoCount("No videos") == 0)
        #expect(PlaylistTotals.videoCount("449 episodes") == 449 && PlaylistTotals.videoCount("1 episode") == 1 && PlaylistTotals.videoCount("12 lessons") == 12)
        // A playlist page's next-page token in the newer view-model form (the old `continuationItemRenderer` form is checked elsewhere).
        let viewModelPage: [String: Any] = ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["content": ["sectionListRenderer": ["contents": [
            ["itemSectionRenderer": ["contents": [["continuationItemViewModel": ["continuationCommand": ["innertubeCommand": ["continuationCommand": ["token": "page2"]]]]]]]]
        ]]]]]]]]]
        #expect(AccountList.parse(viewModelPage).continuation == "page2")
        // A later page now also carries the page's shell under "contents"; its videos and token are in the appended actions.
        let laterPage: [String: Any] = ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": []]],
            "onResponseReceivedActions": [["appendContinuationItemsAction": ["continuationItems": [
                ["continuationItemViewModel": ["continuationCommand": ["innertubeCommand": ["continuationCommand": ["token": "page3"]]]]]]]]]]
        #expect(AccountList.parse(laterPage).continuation == "page3")
        #expect(PlaylistTotals.videoCount("Updated today") == nil && PlaylistTotals.videoCount(nil) == nil && PlaylistTotals.videoCount("12M views") == nil)

        // Running time: hours and minutes, "at least" while a length is unknown or pages are still to come.
        #expect(PlaylistTotals.duration([3_600 * 4, 600, 120], complete: true) == "4 h 12 min")
        #expect(PlaylistTotals.duration([1_500, 1_020], complete: true) == "42 min")
        #expect(PlaylistTotals.duration([3_600, 3_600, 3_600], complete: true) == "3 h")
        #expect(PlaylistTotals.duration([20], complete: true) == "1 min", "Never 0 min")
        #expect(PlaylistTotals.duration([3_600 * 4, 720, nil], complete: true) == "at least 4 h 12 min", "A live or unknown length")
        #expect(PlaylistTotals.duration([2_520], complete: false) == "at least 42 min", "More pages to load")
        #expect(PlaylistTotals.duration([nil, nil], complete: true) == nil && PlaylistTotals.duration([], complete: true) == nil)
        #expect(PlaylistTotals.duration([.nan, -5, .infinity, 600], complete: true) == "at least 10 min", "Nonsense lengths count as unknown")

        // Continue from: the last one played if unfinished, else the next unfinished one after it.
        let day = { (n: Double) in Date(timeIntervalSince1970: 1_700_000_000 + n * 86_400) }
        #expect(PlaylistTotals.continueIndex([.unwatched, .unwatched]) == nil, "Nothing played")
        #expect(PlaylistTotals.continueIndex([]) == nil)
        #expect(PlaylistTotals.continueIndex([.watched(day(1)), .watched(day(2)), .unwatched, .unwatched]) == 2)
        #expect(PlaylistTotals.continueIndex([.watched(day(1)), .partial(day(3)), .unwatched]) == 1, "Unfinished: resume it")
        #expect(PlaylistTotals.continueIndex([.watched(day(5)), .watched(day(2)), .unwatched]) == 2, "Skips finished ones after the last played")
        #expect(PlaylistTotals.continueIndex([.unwatched, .partial(day(1)), .watched(day(4)), .partial(day(2))]) == 3, "Partly watched counts as still to finish")
        #expect(PlaylistTotals.continueIndex([.unwatched, .watched(day(2))]) == nil, "Finished the last one: nothing after it")
        #expect(PlaylistTotals.continueIndex([.partial(day(1))]) == 0, "Resuming the first is still worth offering")

        // Play order: from the chosen video to the end, then what was queued, once each, within the queue's limit.
        let v = { (id: String) in FeedVideo(id: id, title: id, channelID: "UC_x5XG1OV2P6uZZ5FSM9Ttw", channelTitle: "C", duration: 60, timestamp: nil) }
        let list = ["aaaaaaaaaaa", "bbbbbbbbbbb", "ccccccccccc", "ddddddddddd"].map(v)
        let all = PlaylistTotals.playOrder(list, from: 0, queued: [v("zzzzzzzzzzz"), v("ccccccccccc")], limit: 100)
        #expect(all?.first.id == "aaaaaaaaaaa" && all?.queue.map(\.id) == ["bbbbbbbbbbb", "ccccccccccc", "ddddddddddd", "zzzzzzzzzzz"])
        let resumed = PlaylistTotals.playOrder(list, from: 2, queued: [v("aaaaaaaaaaa")], limit: 100)
        #expect(resumed?.first.id == "ccccccccccc" && resumed?.queue.map(\.id) == ["ddddddddddd", "aaaaaaaaaaa"], "Continuing leaves out what comes before")
        #expect(PlaylistTotals.playOrder(list, from: 0, queued: [], limit: 2)?.queue.count == 2, "Within the limit")
        #expect(PlaylistTotals.playOrder(list, from: 3, queued: [], limit: 10)?.queue.isEmpty == true)
        #expect(PlaylistTotals.playOrder(list, from: 4, queued: [], limit: 10) == nil && PlaylistTotals.playOrder([], from: 0, queued: [], limit: 10) == nil)
        #expect(PlaylistTotals.playOrder(list, from: 1, queued: [v("bbbbbbbbbbb")], limit: 10)?.queue.map(\.id) == ["ccccccccccc", "ddddddddddd"], "The first isn't queued again")

        // Shuffle: a permutation, the same for the same seed, different for others.
        let numbers = Array(0..<50)
        let one = PlaylistTotals.shuffled(numbers, seed: 42)
        #expect(one.sorted() == numbers && one != numbers)
        #expect(PlaylistTotals.shuffled(numbers, seed: 42) == one, "Deterministic")
        #expect(PlaylistTotals.shuffled(numbers, seed: 43) != one)
        #expect(PlaylistTotals.shuffled([7], seed: 1) == [7] && PlaylistTotals.shuffled([Int](), seed: 1).isEmpty)
        // Over many seeds, any video can come first.
        var firsts = Set<Int>()
        for seed in 0..<400 { firsts.insert(PlaylistTotals.shuffled(Array(0..<5), seed: UInt64(seed))[0]) }
        #expect(firsts == Set(0..<5))

        // The page's own header, old and new forms.
        let old: [String: Any] = ["header": ["playlistHeaderRenderer": [
            "title": ["simpleText": "Essence of linear algebra"], "ownerText": ["runs": [["text": "3Blue1Brown"]]],
            "numVideosText": ["runs": [["text": "16"], ["text": " videos"]]]]]]
        #expect(PlaylistDetails.parse(old) == PlaylistDetails(title: "Essence of linear algebra", owner: "3Blue1Brown", count: "16 videos"))
        let rows: [[String: Any]] = [
            ["metadataParts": [["avatarStack": ["avatarStackViewModel": ["text": ["content": "by Someone Else"]]]]]],
            ["metadataParts": [["text": ["content": "Playlist"]], ["text": ["content": "1,204 videos"]], ["text": ["content": "88K views"]]]]]
        let new: [String: Any] = ["header": ["pageHeaderRenderer": ["pageTitle": "Trips",
            "content": ["pageHeaderViewModel": ["metadata": ["contentMetadataViewModel": ["metadataRows": rows]]]]]]]
        #expect(PlaylistDetails.parse(new) == PlaylistDetails(title: "Trips", owner: "Someone Else", count: "1,204 videos"))
        let bare: [String: Any] = ["metadata": ["playlistMetadataRenderer": ["title": " Mix "]]]
        #expect(PlaylistDetails.parse(bare) == PlaylistDetails(title: "Mix", owner: nil, count: nil), "The metadata's title when there's no header")
        #expect(PlaylistDetails.parse([:]) == nil && PlaylistDetails.parse(["header": ["playlistHeaderRenderer": ["title": ["simpleText": ""]]]]) == nil)
    }
}
