import Foundation
import Testing
import TubeCore

@Suite struct HomeArtworkTests {
    /// The signed-in Home's cards keep their pictures and avatars. Samples are the 2026-11-16 probe's shapes, scrubbed: tracking,
    /// menus, dialogs, `sqp`/`rs` signatures and the avatar paths cut down, everything the readers look at kept.
    @Test func homeArtwork() {
        // A plain card: a decorated avatar, two i.ytimg.com sources (360 and 720 wide).
        let single = #"""
        {"richItemRenderer":{"content":{"lockupViewModel":{"contentId":"homeVideo01","contentType":"LOCKUP_CONTENT_TYPE_VIDEO",
         "contentImage":{"thumbnailViewModel":{"image":{"sources":[
           {"url":"https://i.ytimg.com/vi/homeVideo01/hqdefault.jpg?sqp=s360&rs=r","width":360,"height":202},
           {"url":"https://i.ytimg.com/vi/homeVideo01/hq720.jpg?sqp=s720&rs=r","width":720,"height":404}]},
          "overlays":[{"thumbnailBottomOverlayViewModel":{"badges":[{"thumbnailBadgeViewModel":{"text":"26:23","badgeStyle":"THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT"}}]}},{}]}},
         "metadata":{"lockupMetadataViewModel":{"title":{"content":"A video on Home"},
          "image":{"decoratedAvatarViewModel":{"avatar":{"avatarViewModel":{"image":{"sources":[{"url":"https://yt3.ggpht.com/documentary=s68-c-k-c0x00ffffff-no-rj","width":68,"height":68}]}}},
           "a11yLabel":"Go to channel A Documentary Channel",
           "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UC0000000000000000000011"}}}}}}},
          "metadata":{"contentMetadataViewModel":{"metadataRows":[{"metadataParts":[{"text":{"content":"A Documentary Channel"}}]},
           {"metadataParts":[{"text":{"content":"412K views"}},{"text":{"content":"12 hours ago"}}]}]}}}},
         "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"commandMetadata":{"webCommandMetadata":{"url":"/watch?v=homeVideo01"}},"watchEndpoint":{"videoId":"homeVideo01"}}}}}}}}}
        """#
        // A collaboration: an avatar stack, the channels behind a "Collaborators" dialog, and the "Now playing" badge.
        let stack = #"""
        {"richItemRenderer":{"content":{"lockupViewModel":{"contentId":"homeVideo02","contentType":"LOCKUP_CONTENT_TYPE_VIDEO",
         "contentImage":{"thumbnailViewModel":{"image":{"sources":[
           {"url":"https://i.ytimg.com/vi/homeVideo02/hqdefault.jpg?sqp=s360&rs=r","width":360,"height":202},
           {"url":"https://i.ytimg.com/vi/homeVideo02/hq720.jpg?sqp=s720&rs=r","width":720,"height":404}]},
          "overlays":[{"thumbnailBottomOverlayViewModel":{"badges":[{"thumbnailBadgeViewModel":{"text":"4:38","badgeStyle":"THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT","animatedText":"Now playing"}}]}},{}]}},
         "metadata":{"lockupMetadataViewModel":{"title":{"content":"A song, live"},
          "image":{"avatarStackViewModel":{"avatars":[{"avatarViewModel":{"image":{"sources":[{"url":"https://yt3.ggpht.com/lateshow=s68-c-k-c0x00ffffff-no-rj","width":68,"height":68}]}}},
            {"avatarViewModel":{"image":{"sources":[{"url":"https://yt3.ggpht.com/singer=s68-c-k-c0x00ffffff-no-rj","width":68,"height":68}]}}}],
           "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"showDialogCommand":{"panelLoadingStrategy":{"inlineContent":{"dialogViewModel":{"customContent":{"listViewModel":{"listItems":[
            {"listItemViewModel":{"title":{"content":"A Late Show"},"rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UC0000000000000000000012"}}}}}}}]}}}}}}}}}}}},
          "metadata":{"contentMetadataViewModel":{"metadataRows":[{"metadataParts":[{"text":{"content":"A Late Show and A Singer"}}]},
           {"metadataParts":[{"text":{"content":"301K views"}},{"text":{"content":"21 hours ago"}}]}]}}}},
         "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"watchEndpoint":{"videoId":"homeVideo02"}}}}}}}}}
        """#
        // The first page as it came: a lone miniplayer command in the actions (a video was playing), the cards under contents.
        let home = #"""
        {"onResponseReceivedActions":[{"showMiniplayerCommand":{"miniplayerCommand":{"commandMetadata":{"webCommandMetadata":{"url":"/watch?v=homeVideo02"}},"watchEndpoint":{"videoId":"homeVideo02"}},"showPremiumBranding":false}}],
         "contents":{"twoColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"richGridRenderer":{"contents":[
           \#(single),\#(stack),
           {"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"next-page"}}}}]}}}}]}}}
        """#
        func json(_ text: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any] }
        let page = BrowseFeed.parse(json(home))
        #expect(page.recognized && page.videos.map(\.id) == ["homeVideo01", "homeVideo02"], "\(page.videos.map(\.id))")
        #expect(page.continuation == "next-page")
        for video in page.videos {
            // The listed 720-wide source, not the bare hq720.jpg a helper card falls back to.
            #expect(video.thumbnailURL?.host == "i.ytimg.com" && video.thumbnailURL?.query?.contains("sqp=s720") == true, Comment(rawValue: video.id))
            #expect(video.avatarURL?.host == "yt3.ggpht.com", Comment(rawValue: video.id))
        }
        #expect(page.videos[0].channelID == "UC0000000000000000000011" && page.videos[0].channelTitle == "A Documentary Channel")
        #expect(page.videos[1].channelID == "UC0000000000000000000012" && page.videos[1].avatarURL?.path == "/lateshow=s68-c-k-c0x00ffffff-no-rj")
        // Without the command: the same.
        var plain = json(home); plain["onResponseReceivedActions"] = nil
        #expect(BrowseFeed.parse(plain).videos.count == 2)
        // A continuation page keeps reading its actions, not an empty shell under contents.
        let more = json(#"{"contents":{"twoColumnBrowseResultsRenderer":{"tabs":[]}},"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[\#(single)]}}]}"#)
        #expect(BrowseFeed.parse(more).videos.map(\.id) == ["homeVideo01"])
        // Search reads its containers the same way.
        let search = json(#"{"onResponseReceivedCommands":[{"showMiniplayerCommand":{}}],"contents":{"twoColumnSearchResultsRenderer":{"primaryContents":{"sectionListRenderer":{"contents":[{"itemSectionRenderer":{"contents":[\#(single)]}}]}}}}}"#)
        #expect(SearchResults.parse(search).videos.map(\.id) == ["homeVideo01"])
        #expect(BrowseFeed.parse(json(#"{"onResponseReceivedActions":[{"showMiniplayerCommand":{}}]}"#)).videos.isEmpty)

        // A picture view starting its load: a cache filled after its body ran (by the look-ahead, or another card with the same
        // avatar) is published as state; the old guard returned and the card stayed empty until a hover.
        #expect(CardArtwork.loadStart(published: false, cached: true) == .adopt)
        #expect(CardArtwork.loadStart(published: true, cached: true) == .showing && CardArtwork.loadStart(published: true, cached: false) == .showing)
        #expect(CardArtwork.loadStart(published: false, cached: false) == .load)
    }

    @Test func whichAnswersMeanThereIsNoPicture() {
        #expect([200, 400, 403, 404, 410].allSatisfy(CardArtwork.isGone))
        #expect(![0, 408, 425, 429, 500, 503].contains(where: CardArtwork.isGone), "those may have one later")
    }
}
