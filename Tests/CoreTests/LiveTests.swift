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
}
