import Foundation
import Testing
import TubeCore

@Suite struct SearchExtrasTests {
    @Test func searchExtras() {
        // Search mixes channels and playlists in among videos and shelves.
        let channel = "UC" + String(repeating: "a", count: 22)
        let playlist: [String: Any] = ["lockupViewModel": [
            "contentId": "PLabc", "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST",
            "metadata": ["lockupMetadataViewModel": ["title": ["content": "Study mix"], "metadata": ["contentMetadataViewModel": ["metadataRows": [
                ["metadataParts": [["text": ["content": "Someone Else"]], ["text": ["content": "Playlist"]]]], ["metadataParts": [["text": ["content": "View full playlist"]]]]]]]]],
            "contentImage": ["collectionThumbnailViewModel": ["primaryThumbnail": ["thumbnailViewModel": [
                "image": ["sources": [["url": "https://i.ytimg.com/p.jpg", "width": 480]]],
                "overlays": [["thumbnailOverlayBadgeViewModel": ["thumbnailBadges": [["thumbnailBadgeViewModel": ["text": "17 videos"]]]]]]]]]]]]
        let course: [String: Any] = ["lockupViewModel": ["contentId": "PLcourse", "contentType": "LOCKUP_CONTENT_TYPE_COURSE",
                                                         "metadata": ["lockupMetadataViewModel": ["title": ["content": "A course"]]]]]
        var mixed = playlist["lockupViewModel"] as! [String: Any]
        mixed["contentId"] = "RDabc"
        let mix: [String: Any] = ["lockupViewModel": mixed]
        let search: [String: Any] = ["contents": ["twoColumnSearchResultsRenderer": ["primaryContents": ["sectionListRenderer": ["contents": [
            ["itemSectionRenderer": ["contents": [
                ["channelRenderer": ["channelId": channel, "title": ["simpleText": "Lofi Girl"], "subscriberCountText": ["simpleText": "@LofiGirl"],
                                     "videoCountText": ["simpleText": "15.8M subscribers"], "thumbnail": ["thumbnails": [["url": "//yt3.ggpht.com/s88"], ["url": "//yt3.ggpht.com/s176"]]]]],
                ["videoRenderer": ["videoId": "wjZofJX0v4M", "title": ["simpleText": "A video"]]],
                ["shelfRenderer": ["content": ["items": [["channelRenderer": ["channelId": "UC" + String(repeating: "b", count: 22), "title": ["simpleText": "Shelved"]]]]]]],
                playlist, course, playlist, mix,
                ["channelRenderer": ["channelId": "not-a-channel", "title": ["simpleText": "Bad"]]]
            ]]]
        ]]]]]]
        let extras = SearchExtras.parse(search)
        #expect(extras.channels.map(\.channel.id) == [channel], "Channels in the results, not in shelves; valid IDs only")
        #expect(extras.channels[0].handle == "@LofiGirl" && extras.channels[0].subscribers == "15.8M subscribers")
        #expect(extras.channels[0].channel.avatarURL?.absoluteString == "https://yt3.ggpht.com/s176")
        #expect(extras.playlists.map(\.id) == ["PLabc"], "Playlists once each; courses and mixes aren't playlists here")
        #expect(extras.playlists[0].owner == "Someone Else" && extras.playlists[0].count == "17 videos")
    }
}
