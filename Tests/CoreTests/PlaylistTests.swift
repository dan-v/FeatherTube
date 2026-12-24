import Foundation
import Testing
import TubeCore

@Suite struct PlaylistTests {
    @Test func playlists() {
        func listed(_ id: String, _ title: String, type: String = "LOCKUP_CONTENT_TYPE_PLAYLIST") -> [String: Any] {
            let badge: [String: Any] = ["thumbnailBadgeViewModel": ["text": "12 videos"]]
            let overlay: [String: Any] = ["thumbnailOverlayBadgeViewModel": ["thumbnailBadges": [badge]]]
            let image: [String: Any] = ["sources": [["url": "https://i.ytimg.com/small.jpg", "width": 168], ["url": "https://i.ytimg.com/large.jpg", "width": 480]]]
            return ["lockupViewModel": ["contentId": id, "contentType": type,
                                        "metadata": ["lockupMetadataViewModel": ["title": ["content": title]]],
                                        "contentImage": ["collectionThumbnailViewModel": ["primaryThumbnail": ["thumbnailViewModel": ["image": image, "overlays": [overlay]]]]]]]
        }
        let more: [String: Any] = ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "next"]]]]
        let response: [String: Any] = ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [
            listed("WL", "Watch later"), listed("PLabc-_1", "Trips"), listed("PLabc-_1", "Trips again"), listed("PL/../bad", "Odd id"),
            listed("abcdefghijk", "A video", type: "LOCKUP_CONTENT_TYPE_VIDEO"), more]]]]
        let page = PlaylistList.parse(response)
        #expect(page.playlists.map(\.id) == ["PLabc-_1"], "Watch Later, duplicates, unusable IDs and non-playlists aren't listed")
        #expect(page.playlists[0].title == "Trips" && page.playlists[0].count == "12 videos")
        #expect(page.playlists[0].thumbnailURL?.lastPathComponent == "large.jpg", "The largest listed picture")
        #expect(page.continuation == "next" && page.recognized)
        #expect(Playlist.isPage(page.playlists[0].page) && !Playlist.isPage("UCabc") && !Playlist.isPage("latest"))

        // A playlist's rows name no channel in their metadata, only behind the avatar's label.
        let avatar: [String: Any] = ["decoratedAvatarViewModel": ["a11yLabel": "Go to channel 3Blue1Brown", "avatar": ["avatarViewModel": ["image": ["sources": [["url": "https://yt3.ggpht.com/a=s68"]]]]]]]
        let rows: [[String: Any]] = [["metadataParts": [["text": ["content": "12M"]], ["text": ["content": "10y ago"]]]]]
        let duration: [String: Any] = ["thumbnailBottomOverlayViewModel": ["badges": [["thumbnailBadgeViewModel": ["text": "9:52"]]]]]
        let row: [String: Any] = ["lockupViewModel": [
            "contentId": "fNk_zzaMoSs", "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
            "contentImage": ["thumbnailViewModel": ["overlays": [duration]]],
            "metadata": ["lockupMetadataViewModel": ["title": ["content": "Vectors"], "image": avatar,
                                                     "metadata": ["contentMetadataViewModel": ["metadataRows": rows]]]]]]
        let videos = AccountList.parse(["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [row, more]]]], now: Date(timeIntervalSince1970: 2_000_000_000))
        #expect(videos.videos.map(\.channelTitle) == ["3Blue1Brown"], "The channel comes from the avatar's label")
        #expect(videos.videos[0].duration == 592 && videos.continuation == "next")
    }

    @Test func subscriptionList() {
        // The channels page: both renderers, a scheme added to the avatar, invalid IDs and duplicates dropped, the next page noted.
        let first = "UC0000000000000000000001", other = "UC0000000000000000000002"
        let channelsPage: [String: Any] = ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [
            ["channelRenderer": ["channelId": first, "title": ["simpleText": "One"], "thumbnail": ["thumbnails": [["url": "//yt3.example/small"], ["url": "//yt3.example/large"]]]]],
            ["channelRenderer": ["channelId": first, "title": ["simpleText": "One again"]]],
            ["gridChannelRenderer": ["channelId": other, "title": ["runs": [["text": "Tw"], ["text": "o"]]]]],
            ["channelRenderer": ["channelId": "not-a-channel", "title": ["simpleText": "Bad"]]],
            ["channelRenderer": ["channelId": "UC0000000000000000000003", "title": ["simpleText": ""]]],
            ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "next"]]]]
        ]]]]
        let parsedChannels = SubscriptionList.parse(channelsPage)
        #expect(parsedChannels.channels.map(\.id) == [first, other] && parsedChannels.channels.map(\.title) == ["One", "Two"])
        #expect(parsedChannels.channels[0].avatarURL?.absoluteString == "https://yt3.example/large" && parsedChannels.continuation == "next" && parsedChannels.recognized)
        #expect(!SubscriptionList.parse(["something": "else"]).recognized && SubscriptionList.parse([:]).channels.isEmpty)
        // What decides whether the helper is worth starting.
        for (domain, code) in [(NSURLErrorDomain, URLError.notConnectedToInternet.rawValue), (NSURLErrorDomain, URLError.networkConnectionLost.rawValue), (NSPOSIXErrorDomain, 1)] { #expect(FailureMessage.isUnreachable(domain: domain, code: code)) }
        for (domain, code) in [(NSURLErrorDomain, URLError.badServerResponse.rawValue), ("FeatherTube.HTTP", 403), (NSCocoaErrorDomain, 3840)] { #expect(!FailureMessage.isUnreachable(domain: domain, code: code)) }
    }
}
