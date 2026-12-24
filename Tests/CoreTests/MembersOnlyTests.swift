import Foundation
import Testing
import TubeCore

@Suite struct MembersOnlyTests {
    /// The lockup has the shape of one in a channel's members-only playlist, cut to the fields the parser reads.
    @Test func membersOnly() {
        let members = #"{"contentType": "LOCKUP_CONTENT_TYPE_VIDEO", "contentId": "memberVid01", "contentImage": {"thumbnailViewModel": {"overlays": [{"thumbnailBottomOverlayViewModel": {"badges": [{"thumbnailBadgeViewModel": {"text": "9:46"}}]}}]}}, "metadata": {"lockupMetadataViewModel": {"title": {"content": "A video for members"}, "metadata": {"contentMetadataViewModel": {"metadataRows": [{"metadataParts": [{"text": {"content": "A Tech Channel"}}]}, {"metadataParts": [{"text": {"content": "17h ago"}}]}, {"badges": [{"badgeViewModel": {"badgeText": "Members only", "badgeStyle": "BADGE_MEMBERS_ONLY"}}]}]}}}}}"#
        let ordinary = members.replacingOccurrences(of: #", {"badges": [{"badgeViewModel": {"badgeText": "Members only", "badgeStyle": "BADGE_MEMBERS_ONLY"}}]}"#, with: "")
            .replacingOccurrences(of: "memberVid01", with: "aaaaaaaaaaa")
        #expect(!ordinary.contains("BADGE_MEMBERS_ONLY"), "The ordinary copy has no badge row")
        let response = try! JSONSerialization.jsonObject(with: Data(#"{"contents": [{"lockupViewModel": \#(members)}, {"lockupViewModel": \#(ordinary)}]}"#.utf8)) as! [String: Any]
        let videos = BrowseFeed.parse(response, now: Date(timeIntervalSince1970: 1_800_000_000)).videos
        #expect(videos.map(\.id) == ["memberVid01", "aaaaaaaaaaa"], "Both lockups parse")
        #expect(videos[0].membersOnly == true && videos[0].title == "A video for members" && videos[0].duration == 586)
        #expect(videos[1].membersOnly == nil, "No badge, no mark")
        // Older saved files have no such key and still decode.
        let saved = try! JSONDecoder().decode(FeedVideo.self, from: Data(#"{"id":"aaaaaaaaaaa","title":"t","channelID":"","channelTitle":"","duration":60,"timestamp":1}"#.utf8))
        #expect(saved.membersOnly == nil)
        let renderer = try! JSONSerialization.jsonObject(with: Data(#"{"contents":[{"videoRenderer":{"videoId":"bbbbbbbbbbb","title":{"runs":[{"text":"Old format"}]},"lengthText":{"simpleText":"1:00"},"badges":[{"metadataBadgeRenderer":{"style":"BADGE_STYLE_TYPE_MEMBERS_ONLY","label":"Members only"}}]}}]}"#.utf8)) as! [String: Any]
        #expect(SearchResults.parse(renderer, now: Date()).videos.first?.membersOnly == true, "The older row format's badge too")
    }
}
