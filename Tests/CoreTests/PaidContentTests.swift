import Foundation
import Testing
import TubeCore

@Suite struct PaidContentTests {
    /// Paid content (Primetime Channels, rentals, purchases): left out of the lists that say so, the player's answer for the rest,
    /// and the live card's picture. Samples are the probes' own shapes (2026-11-15), scrubbed: tracking, feedback tokens, offer IDs and
    /// menus taken out, everything the readers look at kept.
    @Test func paidContent() {
        // The anonymous WEB `player` answer for a live Peacock NFL game. visionOS and TVHTML5 said the same without `errorScreen`,
        // and TVHTML5's videoDetails had no author.
        let web = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"This video requires payment to watch","errorScreen":{"playerLegacyDesktopYpcOfferRenderer":{"itemTitle":"","offerId":"scrubbed","overlayDurationMsec":10000}},"playableInEmbed":false},"videoDetails":{"videoId":"paidGame001","title":"One Team vs. Another","author":"Peacock","channelId":"UC0000000000000000000013","isLive":true,"isLiveContent":true}}"#
        let tv = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"This video requires payment to watch","playableInEmbed":false},"videoDetails":{"videoId":"paidGame001","isLive":true,"isLiveContent":true}}"#
        // A "Buy or rent" movie, visionOS: the same reason, not live.
        let rental = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"This video requires payment to watch","playableInEmbed":true},"videoDetails":{"videoId":"YNOs36xDlNE","author":"YouTube Movies","isLiveContent":false}}"#
        guard case .miss(let miss) = InnerTubePlayer.parse(Data(web.utf8), videoID: "paidGame001") else { Issue.record("paid is a miss"); return }
        #expect(miss == .paid(channel: "Peacock", live: true) && miss.label == "paid", "\(miss)")
        #expect(miss.finalMessage == "This is a paid Peacock broadcast. FeatherTube can’t play paid channels, rentals or purchases.")
        guard case .miss(let anonymousTV) = InnerTubePlayer.parse(Data(tv.utf8), videoID: "paidGame001") else { Issue.record("Unexpected answer"); return }
        #expect(anonymousTV == .paid(channel: nil, live: true) && anonymousTV.finalMessage == "This is a paid broadcast. " + FailureMessage.paidTail)
        guard case .miss(let movie) = InnerTubePlayer.parse(Data(rental.utf8), videoID: "YNOs36xDlNE") else { Issue.record("Unexpected answer"); return }
        #expect(movie.finalMessage == "This is a paid video from YouTube Movies. " + FailureMessage.paidTail, "\(movie)")
        // Only the offer screen says so: still paid. Other refusals stay misses the helper decides, and say nothing final.
        #expect(PaidContent.isPaid(playability: ["status": "UNPLAYABLE", "errorScreen": ["ypcTrailerRenderer": [:] as [String: Any]]]))
        #expect(!PaidContent.isPaid(playability: ["status": "OK", "reason": "This video requires payment to watch"]), "OK plays")
        for (status, reason) in [("LOGIN_REQUIRED", "Sign in to confirm your age"), ("UNPLAYABLE", "Join this channel to get access to members-only content"),
                                 ("ERROR", "Video unavailable"), ("LIVE_STREAM_OFFLINE", "This live event will begin in a few moments.")] {
            let body = #"{"playabilityStatus":{"status":"\#(status)","reason":"\#(reason)"},"videoDetails":{"videoId":"abcdefghijk"}}"#
            guard case .miss(let other) = InnerTubePlayer.parse(Data(body.utf8), videoID: "abcdefghijk") else { Issue.record("Unexpected answer"); return }
            #expect(other.finalMessage == nil && other.label != "paid", Comment(rawValue: reason))
        }

        // Memberships and Premium use the same offer screen (`sponsors_only_video`): not paid, so the account decides.
        let sponsors = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"Join this channel to get access to members-only content like this video, and other exclusive perks.","errorScreen":{"playerLegacyDesktopYpcOfferRenderer":{"offerId":"sponsors_only_video","itemTitle":"Members"}}},"videoDetails":{"videoId":"abcdefghijk"}}"#
        guard case .miss(let membersMiss) = InnerTubePlayer.parse(Data(sponsors.utf8), videoID: "abcdefghijk") else { Issue.record("Unexpected answer"); return }
        #expect(membersMiss.finalMessage == nil && membersMiss.label != "paid", "\(membersMiss)")
        #expect(!PaidContent.isPaid(playability: ["status": "UNPLAYABLE", "errorScreen": ["playerLegacyDesktopYpcOfferRenderer": ["offerId": "sponsors_only_video"]]]))
        #expect(!PaidContent.isPaid(playability: ["status": "UNPLAYABLE", "reason": "This video can only be played by YouTube Premium members",
                                                       "errorScreen": ["playerLegacyDesktopYpcOfferRenderer": ["offerId": "scrubbed"]]]), "Premium-only")
        #expect(!PaidContent.isPaid(playability: ["status": "UNPLAYABLE", "errorScreen": ["playerLegacyDesktopYpcOfferRenderer":
            ["offerId": "scrubbed", "offerDescription": ["simpleText": "Get YouTube Premium to watch"]]]]), "Premium-only, by its offer's text")
        #expect(PaidContent.isPaid(playability: ["status": "UNPLAYABLE", "errorScreen": ["playerLegacyDesktopYpcOfferRenderer": ["offerId": "scrubbed", "itemTitle": "One Team vs. Another"]]]))
        // A Primetime Channels movie (on Cinemax's channel, 2026-11-16): every client said "Unavailable with a VPN or proxy",
        // no offer screen; its marks are the TV catalogue's `isUnpluggedCorpus` (and WEB's `hasYpcMetadata`). Paid, named by its author.
        let primetime = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"Unavailable with a VPN or proxy","errorScreen":{"playerInterstitialRenderer":{"content":{"interstitialViewModel":{"title":{"content":"Unavailable with a VPN or proxy"}}}}}},"videoDetails":{"videoId":"2JJ07dunaZQ","author":"Cinemax","lengthSeconds":"0","isLiveContent":true,"isTvfilmVideo":true,"isUnpluggedCorpus":true}}"#
        guard case .miss(let movieMiss) = InnerTubePlayer.parse(Data(primetime.utf8), videoID: "2JJ07dunaZQ") else { Issue.record("Unexpected answer"); return }
        #expect(movieMiss.finalMessage == "This is a paid video from Cinemax. " + FailureMessage.paidTail, "\(movieMiss)")
        #expect(PaidContent.isPaid(playerResponse: ["playabilityStatus": ["status": "UNPLAYABLE", "reason": "Unavailable with a VPN or proxy"],
                                                         "microformat": ["playerMicroformatRenderer": ["hasYpcMetadata": true]]]), "WEB's mark")
        // Not the same answer for an ordinary video, a members-only upload, or a free movie (both marks false), nor when it plays.
        let vpn = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"Unavailable with a VPN or proxy"},"videoDetails":{"videoId":"abcdefghijk","isUnpluggedCorpus":false,"isTvfilmVideo":true}}"#
        guard case .miss(let vpnMiss) = InnerTubePlayer.parse(Data(vpn.utf8), videoID: "abcdefghijk") else { Issue.record("Unexpected answer"); return }
        #expect(vpnMiss.finalMessage == nil && vpnMiss.label != "paid")
        #expect(!PaidContent.isPaid(playerResponse: ["playabilityStatus": ["status": "UNPLAYABLE", "reason": "This video is available to this channel's members on level: Plus"],
                                                          "videoDetails": ["isUnpluggedCorpus": true]]), "members-only stays the account's to decide")
        #expect(!PaidContent.isPaid(playerResponse: ["playabilityStatus": ["status": "OK"], "videoDetails": ["isUnpluggedCorpus": true]]))

        // Final only signed out, or from the account's own answer: signed in, a cookieless paid miss goes on to the helper.
        #expect(PaidContent.isFinal(signedIn: false, fromAccount: false) && PaidContent.isFinal(signedIn: true, fromAccount: true))
        #expect(!PaidContent.isFinal(signedIn: true, fromAccount: false))
        // Members-only wording wins over a purchase word in the same message.
        #expect(FailureMessage.summary("ERROR: [youtube] abcdefghijk: Join this channel to get access to members-only content; also available for purchase")
                     == FailureMessage.Kind.membersOnly.message)

        // The player's words: the helper's wording (no channel) and ours (named) are both the paid kind, not retried, opened on YouTube,
        // and kept so the lists leave the video out.
        let helper = "ERROR: [youtube] paidGame001: This video requires payment to watch"
        let said = FailureMessage.summary(helper)
        #expect(said == FailureMessage.Kind.paid.message && FailureMessage.Kind(message: said) == .paid, Comment(rawValue: said))
        #expect(FailureMessage.summary("ERROR: [youtube] abcdefghijk: This video is DRM protected") == FailureMessage.Kind.paid.message)
        let named = FailureMessage.naming(said, channel: "Peacock", live: true)
        #expect(named == miss.finalMessage && FailureMessage.summary(named) == named && FailureMessage.Kind(message: named) == .paid)
        #expect(FailureMessage.naming(named, channel: "Someone else", live: false) == named, "a named message keeps its name")
        #expect(FailureMessage.naming("Something else", channel: "Peacock", live: true) == "Something else")
        #expect(FailureMessage.naming(said, channel: "  ", live: true) == "This is a paid broadcast. " + FailureMessage.paidTail)
        #expect(FailureMessage.paidHeadline(named) == "This is a paid Peacock broadcast" && FailureMessage.paidHeadline(said) == "This video requires payment")
        let kind = FailureMessage.Kind.paid
        #expect(!kind.retryable && kind.videoSpecific)
        #expect(!FailureMessage.isConnectionMessage(named) && !FailureMessage.isConnectionMessage(helper), "never offline")
        #expect(UnavailableVideos.reason(forFailure: helper) == .paid && UnavailableVideos.reason(forFailure: named) == .paid)
        #expect(UnavailableVideos.Reason.paid.gone)
        var known = UnavailableVideos()
        #expect(known.record("paidGame001", .paid, now: Date(timeIntervalSince1970: 1_800_000_000)) == true)
        #expect(known.goneIDs(now: Date(timeIntervalSince1970: 1_800_000_000)) == ["paidGame001"])

        // Home, page two (FEwhat_to_watch's continuation): a paid game's lockup, beside an ordinary one.
        // Its only pictures are lh3 posters; its paid signal is the commerce badge ("Try now") in its own metadata row.
        let home = #"""
        {"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":[
         {"richItemRenderer":{"content":{"lockupViewModel":{
          "contentImage":{"thumbnailViewModel":{"image":{"sources":[
            {"url":"https://lh3.googleusercontent.com/scrubbedPoster","width":480,"height":360},
            {"url":"https://lh3.googleusercontent.com/scrubbedPoster=w1280-h720","width":1280,"height":720}]},
           "overlays":[{"thumbnailBottomOverlayViewModel":{"badges":[{"thumbnailBadgeViewModel":{"text":"LIVE","badgeStyle":"THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE"}}]}}]}},
          "metadata":{"lockupMetadataViewModel":{"title":{"content":"One Team vs. Another"},
           "image":{"decoratedAvatarViewModel":{"a11yLabel":"Go to channel Peacock","rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"UC0000000000000000000013"}}}}}}},
           "metadata":{"contentMetadataViewModel":{"metadataRows":[
            {"metadataParts":[{"text":{"content":"Peacock"}}]},
            {"metadataParts":[{"text":{"content":"4:00 PM – 9:30 PM"},"accessibilityLabel":"3 months ago"}]},
            {"badges":[{"badgeViewModel":{"badgeText":"Try now","badgeStyle":"BADGE_COMMERCE"}},{"badgeViewModel":{"badgeText":"YouTube featured","badgeStyle":"BADGE_PROMOTED"}}]}]}}}},
          "contentId":"paidGame001","contentType":"LOCKUP_CONTENT_TYPE_VIDEO",
          "rendererContext":{"commandContext":{"onTap":{"innertubeCommand":{"watchEndpoint":{"videoId":"paidGame001"}}}}}}}}},
         {"richItemRenderer":{"content":{"lockupViewModel":{
          "contentImage":{"thumbnailViewModel":{"image":{"sources":[{"url":"https://i.ytimg.com/vi/freeVideo01/hq720.jpg?sqp=x","width":720,"height":404}]},
           "overlays":[{"thumbnailBottomOverlayViewModel":{"badges":[{"thumbnailBadgeViewModel":{"text":"12:01"}}]}}]}},
          "metadata":{"lockupMetadataViewModel":{"title":{"content":"Featured, free"},
           "metadata":{"contentMetadataViewModel":{"metadataRows":[
            {"metadataParts":[{"text":{"content":"A channel"}}]},{"metadataParts":[{"text":{"content":"10K"}},{"text":{"content":"2 days ago"}}]},
            {"badges":[{"badgeViewModel":{"badgeText":"YouTube featured","badgeStyle":"BADGE_PROMOTED"}}]}]}}}},
          "contentId":"freeVideo01","contentType":"LOCKUP_CONTENT_TYPE_VIDEO"}}}}
        ]}}]}
        """#
        let response = try! JSONSerialization.jsonObject(with: Data(home.utf8)) as! [String: Any]
        let page = BrowseFeed.parse(response, now: Date(timeIntervalSince1970: 2_000_000_000))
        #expect(page.videos.map(\.id) == ["freeVideo01"], "the paid game is left out; a promoted free video isn't: \(page.videos.map(\.id))")
        // The same lockup without its commerce badge (a list that doesn't say): kept, live, and pictured by its own poster.
        let stripped = home.replacingOccurrences(of: #"{"badgeViewModel":{"badgeText":"Try now","badgeStyle":"BADGE_COMMERCE"}},"#, with: "")
        #expect(stripped != home)
        let unbadged = try! JSONSerialization.jsonObject(with: Data(stripped.utf8)) as! [String: Any]
        let shown = BrowseFeed.parse(unbadged, now: Date(timeIntervalSince1970: 2_000_000_000)).videos
        #expect(shown.map(\.id) == ["paidGame001", "freeVideo01"] && shown[0].live == true && shown[0].channelTitle == "Peacock")
        #expect(shown[0].thumbnailURL?.absoluteString == "https://lh3.googleusercontent.com/scrubbedPoster=w1280-h720", "\(String(describing: shown[0].thumbnailURL))")
        // A creator's "Fundraiser" is a commerce badge too, on an ordinary video: kept.
        let fundraiser = home.replacingOccurrences(of: #""badgeText":"Try now","badgeStyle":"BADGE_COMMERCE""#, with: #""badgeText":"Fundraiser","badgeStyle":"BADGE_COMMERCE""#)
        #expect(BrowseFeed.parse(try! JSONSerialization.jsonObject(with: Data(fundraiser.utf8)) as! [String: Any], now: Date(timeIntervalSince1970: 2_000_000_000)).videos.count == 2)
        // A Cinemax film's lockup (scrubbed): "Network • Feed" channel text, an "Upcoming"
        // overlay, "Try now" beside "YouTube featured" and a rating. Left out.
        let cinemax = home.replacingOccurrences(of: #"{"metadataParts":[{"text":{"content":"Peacock"}}]}"#, with: #"{"metadataParts":[{"text":{"content":"Cinemax \u2022 Cinemax East"}}]}"#)
            .replacingOccurrences(of: #"{"badgeViewModel":{"badgeText":"YouTube featured","badgeStyle":"BADGE_PROMOTED"}}]}]}}}},"#,
                                  with: #"{"badgeViewModel":{"badgeText":"YouTube featured","badgeStyle":"BADGE_PROMOTED"}},{"badgeViewModel":{"badgeText":"R","badgeStyle":"BADGE_DEFAULT"}}]}]}}}},"#)
            .replacingOccurrences(of: #""text":"LIVE","badgeStyle":"THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE""#, with: #""text":"Upcoming","badgeStyle":"THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT""#)
        #expect(cinemax.contains("Cinemax East") && cinemax.contains("Upcoming") && cinemax.contains(#""badgeText":"R""#))
        #expect(BrowseFeed.parse(try! JSONSerialization.jsonObject(with: Data(cinemax.utf8)) as! [String: Any], now: Date(timeIntervalSince1970: 2_000_000_000)).videos.map(\.id) == ["freeVideo01"])
        // A commerce badge that says "Free…" costs nothing: kept, as the older row's rule keeps "Free with ads".
        let free = home.replacingOccurrences(of: #""badgeText":"Try now","badgeStyle":"BADGE_COMMERCE""#, with: #""badgeText":"Free with ads","badgeStyle":"BADGE_COMMERCE""#)
        #expect(free != home)
        let freeShown = BrowseFeed.parse(try! JSONSerialization.jsonObject(with: Data(free.utf8)) as! [String: Any], now: Date(timeIntervalSince1970: 2_000_000_000)).videos
        #expect(freeShown.map(\.id) == ["paidGame001", "freeVideo01"], "\(freeShown.map(\.id))")

        // Search's older rows: a YPC badge leaves the row out, except "Free with ads".
        func row(_ id: String, ypc: String?) -> [String: Any] {
            var renderer: [String: Any] = ["videoId": id, "title": ["runs": [["text": "Movie \(id)"]]], "lengthText": ["simpleText": "1:52:10"],
                                           "ownerText": ["runs": [["text": "YouTube Movies"]]], "publishedTimeText": ["simpleText": "2 years ago"]]
            if let ypc { renderer["badges"] = [["metadataBadgeRenderer": ["style": "BADGE_STYLE_TYPE_YPC", "label": ypc]]] }
            return ["videoRenderer": renderer]
        }
        let search: [String: Any] = ["contents": ["twoColumnSearchResultsRenderer": ["primaryContents": ["sectionListRenderer": ["contents": [
            ["itemSectionRenderer": ["contents": [row("YNOs36xDlNE", ypc: "Buy or rent"), row("PQg_at1ICjU", ypc: "Try now"),
                                                  row("aaaaaaaaaa1", ypc: "Free with ads"), row("aaaaaaaaaa2", ypc: nil)]]]]]]]]]
        #expect(SearchResults.parse(search).videos.map(\.id) == ["aaaaaaaaaa1", "aaaaaaaaaa2"])

        // A live card with no listing as wide as a card asks for the live frame, which goes stale; a recording keeps hq720.
        let liveRow: [String: Any] = ["videoRenderer": ["videoId": "LiveLiveLiv", "title": ["simpleText": "Live"], "ownerText": ["runs": [["text": "Lofi"]]],
                                                        "badges": [["metadataBadgeRenderer": ["style": "BADGE_STYLE_TYPE_LIVE_NOW", "label": "LIVE"]]],
                                                        "thumbnail": ["thumbnails": [["url": "https://i.ytimg.com/vi/LiveLiveLiv/hqdefault_live.jpg?sqp=x", "width": 480]]]]]
        let live = SearchResults.parse(["contents": ["itemSectionRenderer": ["contents": [liveRow]]]]).videos
        #expect(live.first?.thumbnailURL?.absoluteString == "https://i.ytimg.com/vi/LiveLiveLiv/hq720_live.jpg", "\(live)")
        let liveURL = CardArtwork.primary(videoID: "LiveLiveLiv", listing: live.first?.thumbnailURL)!
        #expect(CardArtwork.isLiveFrame(liveURL) && CardArtwork.fallback(videoID: "LiveLiveLiv", primary: liveURL)?.lastPathComponent == "hqdefault_live.jpg")
        let recorded = CardArtwork.primary(videoID: "abcdefghijk", listing: nil)!
        #expect(recorded.lastPathComponent == "hq720.jpg" && !CardArtwork.isLiveFrame(recorded))
        #expect(CardArtwork.fallback(videoID: "abcdefghijk", primary: recorded)?.lastPathComponent == "hqdefault.jpg")
        #expect(!CardArtwork.isLiveFrame(URL(string: "https://example.com/vi/x/hq720_live.jpg")!) && !CardArtwork.hosts.contains("example.com"))
    }
}
