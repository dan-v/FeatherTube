import Foundation
import Testing
import TubeCore

@Suite struct RelatedVideoTests {
    @Test func relatedVideos() {
        func lockup(_ id: String, type: String = "LOCKUP_CONTENT_TYPE_VIDEO", badge: String? = "20:33", url: String = "/watch?v=x",
                    channelID: String = "UCYO_jab_esuFRV4b17AJtAw", endpointURL: String = "") -> [String: Any] {
            let overlays: [[String: Any]] = badge.map { [["thumbnailBottomOverlayViewModel": ["badges": [["thumbnailBadgeViewModel": ["text": $0]]]]]] } ?? []
            return ["lockupViewModel": [
                "contentId": id, "contentType": type,
                "contentImage": ["thumbnailViewModel": ["overlays": overlays, "image": ["sources": [
                    ["url": "https://i.ytimg.com/vi/\(id)/hqdefault.jpg?sqp=a", "width": 336, "height": 188],
                    ["url": "https://i.ytimg.com/vi/\(id)/hq720.jpg?sqp=b", "width": 720, "height": 404],
                    ["url": "https://i.ytimg.com/vi/\(id)/maxres.jpg", "width": 1280, "height": 720]]]]],
                "rendererContext": ["commandContext": ["onTap": ["innertubeCommand": ["commandMetadata": ["webCommandMetadata": ["url": url]], "urlEndpoint": ["url": endpointURL]]]]],
                "metadata": ["lockupMetadataViewModel": [
                    "title": ["content": "Video \(id)"],
                    "image": ["decoratedAvatarViewModel": ["avatar": ["avatarViewModel": ["image": ["sources": [["url": "https://yt3.ggpht.com/a3b1b", "width": 68]]]]], "rendererContext": ["commandContext": ["onTap": ["innertubeCommand": ["browseEndpoint": ["browseId": channelID]]]]]]],
                    "metadata": ["contentMetadataViewModel": ["metadataRows": [
                        ["metadataParts": [["text": ["content": "3Blue1Brown"]]]],
                        ["metadataParts": [["text": ["content": "9.7M"]], ["text": ["content": "9y ago"]]]]
                    ]]]
                ]]
            ]]
        }
        let response: [String: Any] = ["contents": ["twoColumnWatchNextResults": ["secondaryResults": ["secondaryResults": ["results": [
            lockup("IHZwWFHWa-w"),
            lockup("aircAruvnKk"),                                      // the current video
            lockup("IHZwWFHWa-w"),                                      // duplicate
            lockup("PLZHQObOWTQDNU6R1_67000Dx_ZCJB-3pi", type: "LOCKUP_CONTENT_TYPE_COURSE"),
            lockup("wjZofJX0v4M", badge: "LIVE"),                       // no playable duration
            lockup("kyQ0CRkYhy4", url: "/shorts/kyQ0CRkYhy4"),
            lockup("kyQ0CRkYhy5", url: "https://www.youtube.com/shorts/kyQ0CRkYhy5"),
            lockup("kyQ0CRkYhy6", url: "//m.youtube.com/shorts/kyQ0CRkYhy6"),
            lockup("kyQ0CRkYhy7", endpointURL: "/shorts/kyQ0CRkYhy7"),
            lockup("kyQ0CRkYhy8", url: "/%73horts/kyQ0CRkYhy8"),
            lockup("kyQ0CRkYhy9", url: "https://m.youtube.com/%73horts/kyQ0CRkYhy9"),
            lockup("kyQ0CRkYhya", endpointURL: "https://www.youtube.com//shorts/kyQ0CRkYhya"),
            lockup("bad id!!!!!"),
            lockup("Ilg3gGewQ5U", badge: "1:02:03", channelID: "not-a-channel"),
            ["continuationItemRenderer": [:]]
        ]]]]]]
        let related = RelatedVideos.parse(response, excluding: "aircAruvnKk")
        #expect(related.map(\.video.id) == ["IHZwWFHWa-w", "Ilg3gGewQ5U"], "Only distinct regular videos other than the current one remain")
        #expect(related[0].video.channelTitle == "3Blue1Brown" && related[0].video.channelID == "UCYO_jab_esuFRV4b17AJtAw")
        #expect(related[0].video.duration == 1233 && related[1].video.duration == 3723)
        #expect(related[0].facts == "9.7M views · 9y ago")
        #expect(related[0].video.avatarURL?.absoluteString == "https://yt3.ggpht.com/a3b1b", "Listings carry the channel's avatar")
        #expect(related[0].video.thumbnailURL?.absoluteString == "https://i.ytimg.com/vi/IHZwWFHWa-w/hq720.jpg?sqp=b", "Cards use the smallest listed image of at least 640 px")
        #expect(related[1].video.channelID.isEmpty, "Malformed channel IDs are not trusted for navigation")
        #expect(RelatedVideos.parse(response, excluding: "x", limit: 1).count == 1)
        #expect(RelatedVideos.parse([:], excluding: "x").isEmpty)
        let signedIn: [String: Any] = ["contents": ["twoColumnWatchNextResults": ["secondaryResults": ["secondaryResults": ["results": [
            ["itemSectionRenderer": ["sectionIdentifier": "sid-wn-chips", "contents": [lockup("IHZwWFHWa-w"), lockup("Ilg3gGewQ5U")]]]
        ]]]]]]
        #expect(RelatedVideos.parse(signedIn, excluding: "x").count == 2, "Signed-in responses nest results in an item section")
    }

    @Test func browseFeed() {
        func lockup(_ id: String, parts: [String], rows extra: [[String]] = [], badge: String = "12:34", shorts: Bool = false) -> [String: Any] {
            ["richItemRenderer": ["content": ["lockupViewModel": [
                "contentId": id, "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                "contentImage": ["thumbnailViewModel": ["overlays": [["thumbnailBottomOverlayViewModel": ["badges": [["thumbnailBadgeViewModel": ["text": badge]]]]]]]],
                "rendererContext": ["commandContext": ["onTap": ["innertubeCommand": ["commandMetadata": ["webCommandMetadata": ["url": shorts ? "/shorts/\(id)" : "/watch?v=\(id)"]]]]]],
                "metadata": ["lockupMetadataViewModel": [
                    "title": ["content": "Video \(id)"],
                    "metadata": ["contentMetadataViewModel": ["metadataRows": ([parts] + extra).map { ["metadataParts": $0.map { ["text": ["content": $0]] }] }]]
                ]]
            ]]]]
        }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let response: [String: Any] = ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["content": ["richGridRenderer": ["contents": [
            ["richSectionRenderer": ["content": ["richShelfRenderer": ["contents": [lockup("feedVideo00", parts: ["Most relevant", "1M", "4d ago"])]]]]],
            lockup("feedVideo01", parts: ["A News Show", "127K", "7h ago"]),
            lockup("feedVideo02", parts: ["A Podcast", "and A Guest", "89K", "3 weeks ago"]),
            lockup("feedVideo03", parts: ["A Golfer", "27K", "Streamed 2 days ago"]),
            lockup("kyQ0CRkYhy4", parts: ["Someone", "1M", "1h ago"], shorts: true),
            ["reelShelfRenderer": ["items": [lockup("kyQ0CRkYhy8", parts: ["Someone", "1M", "1h ago"])]]],
            ["shortsLockupViewModel": ["content": lockup("kyQ0CRkYhy9", parts: ["Someone", "1M", "1h ago"])]],
            lockup("feedVideo01", parts: ["A News Show", "127K", "7h ago"]),
            ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "NEXT"]]]]
        ]]]]]]]]]
        let page = BrowseFeed.parse(response, now: now)
        #expect(page.videos.map(\.id) == ["feedVideo01", "feedVideo02", "feedVideo03"], "Document order, deduplicated, shelves and Shorts dropped")
        #expect(page.videos[0].channelTitle == "A News Show" && page.videos[0].duration == 754)
        #expect(page.videos[0].timestamp == now.timeIntervalSince1970 - 7 * 3600)
        #expect(page.videos[0].timestampResolution == 3_600)
        #expect(page.videos[1].channelTitle == "A Podcast" && page.videos[1].timestamp == now.timeIntervalSince1970 - 21 * 86_400)
        #expect(page.videos[2].timestamp == now.timeIntervalSince1970 - 2 * 86_400, "Streamed ages parse")
        #expect(page.continuation == "NEXT")
        #expect(BrowseFeed.parse([:], now: now).videos.isEmpty)
        // A channel's own Videos tab: no channel part, and sometimes the age alone before an empty row.
        let channelTab: [String: Any] = ["contents": ["richGridRenderer": ["contents": [
            lockup("tabVideo001", parts: ["4 days ago"], rows: [[]]),
            lockup("tabVideo002", parts: ["177K views", "4 days ago"]),
            lockup("tabVideo003", parts: ["A Talk Show and Its Guest"], rows: [["7.7K views", "1 hour ago"]]),
            lockup("IHZwWFHWa-w", parts: ["3Blue1Brown", "1M", "Chicago"]),
            ["lockupViewModel": (lockup("Ilg3gGewQ5U", parts: ["A Podcast", "and A Guest", "89K", "3 weeks ago"])["richItemRenderer"] as! [String: Any])["content"]
                .flatMap { ($0 as! [String: Any])["lockupViewModel"] as? [String: Any] }
                .map { lockup -> [String: Any] in
                    var lockup = lockup, metadata = (lockup["metadata"] as! [String: Any])["lockupMetadataViewModel"] as! [String: Any]
                    metadata["image"] = ["avatarStackViewModel": ["avatars": [["avatarViewModel": ["image": ["sources": [["url": "https://yt3.ggpht.com/pint"]]]]],
                                                                             ["avatarViewModel": ["image": ["sources": [["url": "https://yt3.ggpht.com/stripe"]]]]]]]]
                    lockup["metadata"] = ["lockupMetadataViewModel": metadata]
                    return lockup
                } as Any]
        ]]]]
        let tab = BrowseFeed.parse(channelTab, now: now).videos
        #expect(tab[0].channelTitle.isEmpty && tab[0].timestamp == now.timeIntervalSince1970 - 4 * 86_400, "An age alone on the first row still dates the video")
        #expect(tab[1].channelTitle.isEmpty && tab[1].timestamp == now.timeIntervalSince1970 - 4 * 86_400)
        #expect(tab[2].channelTitle == "A Talk Show and Its Guest" && tab[2].timestamp == now.timeIntervalSince1970 - 3600)
        #expect(tab[3].channelTitle == "3Blue1Brown" && tab[3].timestamp == nil, "Names that look like counts or ages stay channel names")
        #expect(tab[4].avatarURL?.absoluteString == "https://yt3.ggpht.com/pint", "Collaborations show the first channel's avatar")
    }

    @Test func searchResults() {
        func row(_ id: String, length: String? = "27:14", url: String? = nil) -> [String: Any] {
            var renderer: [String: Any] = [
                "videoId": id, "title": ["runs": [["text": "Result "], ["text": id]]],
                "ownerText": ["runs": [["text": "3Blue1Brown", "navigationEndpoint": ["browseEndpoint": ["browseId": "UCYO_jab_esuFRV4b17AJtAw"]]]]],
                "publishedTimeText": ["simpleText": "2y ago"],
                "channelThumbnailSupportedRenderers": ["channelThumbnailWithLinkRenderer": ["thumbnail": ["thumbnails": [["url": "https://yt3.ggpht.com/s3b1b", "width": 68]]]]]
            ]
            if let length { renderer["lengthText"] = ["simpleText": length] }
            if let url { renderer["navigationEndpoint"] = ["commandMetadata": ["webCommandMetadata": ["url": url]]] }
            return ["videoRenderer": renderer]
        }
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let response: [String: Any] = ["contents": ["twoColumnSearchResultsRenderer": ["primaryContents": ["sectionListRenderer": ["contents": [
            ["itemSectionRenderer": ["contents": [
                row("wjZofJX0v4M"),
                ["shelfRenderer": ["content": ["verticalListRenderer": ["items": [row("eMlx5fFNoYc")]]]]],
                ["reelShelfRenderer": ["items": [row("kyQ0CRkYhy4")]]],
                ["shortsLockupViewModel": ["content": row("kyQ0CRkYhy8")]],
                row("LPZh9BOjkQs", url: "/shorts/LPZh9BOjkQs"),
                row("aircAruvnKk", length: nil),
                row("Ilg3gGewQ5U", length: "1:02:03")
            ]]],
            ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "MORE"]]]]
        ]]]]]]
        let page = SearchResults.parse(response, now: now)
        #expect(page.videos.map(\.id) == ["wjZofJX0v4M", "Ilg3gGewQ5U"], "Plain rows only: shelves, Shorts and live/undated lengths dropped")
        #expect(AccountList.parse(response, now: now).videos == page.videos)
        #expect(page.videos[0].title == "Result wjZofJX0v4M" && page.videos[0].channelID == "UCYO_jab_esuFRV4b17AJtAw")
        #expect(page.videos[0].duration == 1634 && page.videos[1].duration == 3723)
        #expect(page.videos[0].avatarURL?.absoluteString == "https://yt3.ggpht.com/s3b1b")
        let hiddenOnly: [String: Any] = ["onResponseReceivedCommands": [
            ["appendContinuationItemsAction": ["continuationItems": [
                ["shortsLockupViewModel": ["content": row("kyQ0CRkYhy8")]],
                ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "REGULAR_NEXT"]]]]
            ]]]
        ]]
        let continuation = SearchResults.parse(hiddenOnly, now: now)
        #expect(continuation.recognized && continuation.videos.isEmpty && continuation.continuation == "REGULAR_NEXT")
        let saved = #"{"id":"wjZofJX0v4M","title":"t","channelID":"","channelTitle":"c","duration":1,"timestamp":null}"#
        #expect((try? JSONDecoder().decode(FeedVideo.self, from: Data(saved.utf8)))?.avatarURL == nil, "Saved videos without avatars still decode")
        #expect(page.videos[0].timestamp == now.timeIntervalSince1970 - 2 * 365 * 86_400)
        #expect(page.continuation == "MORE" && page.recognized)
        let none = SearchResults.parse(["contents": ["twoColumnSearchResultsRenderer": ["primaryContents": ["sectionListRenderer": ["contents": [
            ["itemSectionRenderer": ["contents": [["backgroundPromoRenderer": ["title": ["runs": [["text": "No results found"]]]]]]]]]]]]]], now: now)
        #expect(none.videos.isEmpty && none.recognized, "A search with no results is a real empty answer")
        #expect(!SearchResults.parse(["unexpected": ["layout": true]], now: now).recognized, "An unknown layout is not")
    }

    @Test func accountLists() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let row: [String: Any] = ["playlistVideoRenderer": [
            "videoId": "listVideo01", "title": ["runs": [["text": "A long talk"]]],
            "shortBylineText": ["runs": [["text": "A Company", "navigationEndpoint": ["browseEndpoint": ["browseId": "UC0000000000000000000014"]]]]],
            "lengthText": ["simpleText": "46:35"], "videoInfo": ["runs": [["text": "162K"], ["text": " • "], ["text": "7mo ago"]]]
        ]]
        let list: [String: Any] = ["playlistVideoListRenderer": ["contents": [row]]]
        let section: [String: Any] = ["itemSectionRenderer": ["contents": [list]]]
        let tab: [String: Any] = ["tabRenderer": ["content": ["sectionListRenderer": ["contents": [section]]]]]
        let response: [String: Any] = ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [tab]]]]
        let page = AccountList.parse(response, now: now)
        #expect(page.videos.map(\.id) == ["listVideo01"] && page.videos[0].channelTitle == "A Company")
        #expect(page.videos[0].channelID == "UC0000000000000000000014" && page.videos[0].duration == 2795)
        #expect(page.videos[0].timestamp == now.timeIntervalSince1970 - 7 * 30 * 86_400, "Playlist rows carry their age in videoInfo")
        let empty = AccountList.parse(["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["content": ["sectionListRenderer": ["contents": []]]]]]]]], now: now)
        #expect(empty.videos.isEmpty && empty.recognized, "An empty Watch Later is recognized as empty")
    }
}
