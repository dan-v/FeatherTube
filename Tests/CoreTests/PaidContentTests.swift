import Foundation
import Testing
import TubeCore

/// Paid content (Primetime Channels, rentals, purchases): left out of the lists that say so, the player's answer for the rest, and the live
/// card's picture. Samples are the probes' own shapes (2026-11-15), scrubbed: tracking, feedback tokens, offer IDs and menus taken out,
/// everything the readers look at kept.
@Suite struct PaidContentTests {
    // MARK: The player's answer

    private func miss(_ answer: String, _ id: String = "abcdefghijk") throws -> InnerTubePlayer.Miss {
        guard case .miss(let miss) = InnerTubePlayer.parse(Data(answer.utf8), videoID: id) else { throw Played() }
        return miss
    }
    private struct Played: Error {}
    private func isPaid(_ status: String = "UNPLAYABLE", _ reason: String? = nil, offer: [String: Any]? = nil) -> Bool {
        var playability: [String: Any] = ["status": status]
        playability["reason"] = reason; playability["errorScreen"] = offer
        return PaidContent.isPaid(playability: playability)
    }

    @Test func aPaidVideoSaysWhoseItIs() throws {
        // The anonymous WEB `player` answer for a live Peacock NFL game. visionOS and TVHTML5 said the same without `errorScreen`,
        // and TVHTML5's videoDetails had no author.
        let web = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"This video requires payment to watch","errorScreen":{"playerLegacyDesktopYpcOfferRenderer":{"itemTitle":"","offerId":"scrubbed","overlayDurationMsec":10000}},"playableInEmbed":false},"videoDetails":{"videoId":"paidGame001","title":"One Team vs. Another","author":"Peacock","channelId":"UC0000000000000000000013","isLive":true,"isLiveContent":true}}"#
        let tv = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"This video requires payment to watch","playableInEmbed":false},"videoDetails":{"videoId":"paidGame001","isLive":true,"isLiveContent":true}}"#
        // A "Buy or rent" movie, visionOS: the same reason, not live.
        let rental = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"This video requires payment to watch","playableInEmbed":true},"videoDetails":{"videoId":"YNOs36xDlNE","author":"YouTube Movies","isLiveContent":false}}"#
        let game = try miss(web, "paidGame001"), anonymous = try miss(tv, "paidGame001"), movie = try miss(rental, "YNOs36xDlNE")
        #expect(game == .paid(channel: "Peacock", live: true) && game.label == "paid", "\(game)")
        #expect(game.finalMessage == "This is a paid Peacock broadcast. FeatherTube can’t play paid channels, rentals or purchases.")
        #expect(anonymous == .paid(channel: nil, live: true) && anonymous.finalMessage == "This is a paid broadcast. " + FailureMessage.paidTail)
        #expect(movie.finalMessage == "This is a paid video from YouTube Movies. " + FailureMessage.paidTail, "\(movie)")
    }

    /// They stay misses the helper decides, and say nothing final.
    @Test func otherRefusalsAreNotPaid() throws {
        #expect(isPaid(offer: ["ypcTrailerRenderer": [:] as [String: Any]]), "only the offer screen says so")
        #expect(!isPaid("OK", "This video requires payment to watch"), "OK plays")
        for (status, reason) in [("LOGIN_REQUIRED", "Sign in to confirm your age"), ("UNPLAYABLE", "Join this channel to get access to members-only content"),
                                 ("ERROR", "Video unavailable"), ("LIVE_STREAM_OFFLINE", "This live event will begin in a few moments.")] {
            let other = try miss(#"{"playabilityStatus":{"status":"\#(status)","reason":"\#(reason)"},"videoDetails":{"videoId":"abcdefghijk"}}"#)
            #expect(other.finalMessage == nil && other.label != "paid", "\(reason)")
        }
    }

    /// They use the same offer screen (`sponsors_only_video`): not paid, so the account decides.
    @Test func membershipsAndPremiumAreTheAccountsToDecide() throws {
        let sponsors = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"Join this channel to get access to members-only content like this video, and other exclusive perks.","errorScreen":{"playerLegacyDesktopYpcOfferRenderer":{"offerId":"sponsors_only_video","itemTitle":"Members"}}},"videoDetails":{"videoId":"abcdefghijk"}}"#
        let members = try miss(sponsors)
        #expect(members.finalMessage == nil && members.label != "paid", "\(members)")
        func offer(_ offer: [String: Any]) -> [String: Any] { ["playerLegacyDesktopYpcOfferRenderer": offer] }
        #expect(!isPaid(offer: offer(["offerId": "sponsors_only_video"])))
        #expect(!isPaid("UNPLAYABLE", "This video can only be played by YouTube Premium members", offer: offer(["offerId": "scrubbed"])), "Premium-only")
        #expect(!isPaid(offer: offer(["offerId": "scrubbed", "offerDescription": ["simpleText": "Get YouTube Premium to watch"]])), "Premium-only, by its offer's text")
        #expect(isPaid(offer: offer(["offerId": "scrubbed", "itemTitle": "One Team vs. Another"])))
        // Members-only wording wins over a purchase word in the same message.
        #expect(FailureMessage.summary("ERROR: [youtube] abcdefghijk: Join this channel to get access to members-only content; also available for purchase")
                == FailureMessage.Kind.membersOnly.message)
    }

    /// A Primetime Channels movie (on Cinemax's channel, 2026-11-16): every client said "Unavailable with a VPN or proxy", no offer screen;
    /// its marks are the TV catalogue's `isUnpluggedCorpus` (and WEB's `hasYpcMetadata`). Paid, named by its author.
    @Test func aPrimetimeMovieIsKnownByItsMarks() throws {
        let primetime = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"Unavailable with a VPN or proxy","errorScreen":{"playerInterstitialRenderer":{"content":{"interstitialViewModel":{"title":{"content":"Unavailable with a VPN or proxy"}}}}}},"videoDetails":{"videoId":"2JJ07dunaZQ","author":"Cinemax","lengthSeconds":"0","isLiveContent":true,"isTvfilmVideo":true,"isUnpluggedCorpus":true}}"#
        #expect(try miss(primetime, "2JJ07dunaZQ").finalMessage == "This is a paid video from Cinemax. " + FailureMessage.paidTail)
        #expect(PaidContent.isPaid(playerResponse: ["playabilityStatus": ["status": "UNPLAYABLE", "reason": "Unavailable with a VPN or proxy"],
                                                    "microformat": ["playerMicroformatRenderer": ["hasYpcMetadata": true]]]), "WEB's mark")
        // Not the same answer for an ordinary video, a members-only upload, or a free movie (both marks false), nor when it plays.
        let vpn = #"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"Unavailable with a VPN or proxy"},"videoDetails":{"videoId":"abcdefghijk","isUnpluggedCorpus":false,"isTvfilmVideo":true}}"#
        let ordinary = try miss(vpn)
        #expect(ordinary.finalMessage == nil && ordinary.label != "paid")
        #expect(!PaidContent.isPaid(playerResponse: ["playabilityStatus": ["status": "UNPLAYABLE", "reason": "This video is available to this channel's members on level: Plus"],
                                                     "videoDetails": ["isUnpluggedCorpus": true]]), "members-only stays the account's to decide")
        #expect(!PaidContent.isPaid(playerResponse: ["playabilityStatus": ["status": "OK"], "videoDetails": ["isUnpluggedCorpus": true]]))
    }

    /// Signed in, a cookieless paid miss goes on to the helper.
    @Test func itIsFinalSignedOutOrFromTheAccountsOwnAnswer() {
        #expect(PaidContent.isFinal(signedIn: false, fromAccount: false) && PaidContent.isFinal(signedIn: true, fromAccount: true))
        #expect(!PaidContent.isFinal(signedIn: true, fromAccount: false))
    }

    // MARK: The player's words

    /// The helper's wording (no channel) and ours (named) are both the paid kind, not retried, opened on YouTube, and kept so the lists leave
    /// the video out.
    @Test func theHelpersWordsAndOursAreTheSameKind() throws {
        let helper = "ERROR: [youtube] paidGame001: This video requires payment to watch", said = FailureMessage.summary(helper)
        #expect(said == FailureMessage.Kind.paid.message && FailureMessage.Kind(message: said) == .paid, "\(said)")
        #expect(FailureMessage.summary("ERROR: [youtube] abcdefghijk: This video is DRM protected") == FailureMessage.Kind.paid.message)
        let named = FailureMessage.naming(said, channel: "Peacock", live: true)
        #expect(named == InnerTubePlayer.Miss.paid(channel: "Peacock", live: true).finalMessage)
        #expect(FailureMessage.summary(named) == named && FailureMessage.Kind(message: named) == .paid)
        #expect(FailureMessage.naming(named, channel: "Someone else", live: false) == named, "a named message keeps its name")
        #expect(FailureMessage.naming("Something else", channel: "Peacock", live: true) == "Something else")
        #expect(FailureMessage.naming(said, channel: "  ", live: true) == "This is a paid broadcast. " + FailureMessage.paidTail)
        #expect(FailureMessage.paidHeadline(named) == "This is a paid Peacock broadcast" && FailureMessage.paidHeadline(said) == "This video requires payment")
        #expect(!FailureMessage.Kind.paid.retryable && FailureMessage.Kind.paid.videoSpecific)
        #expect(!FailureMessage.isConnectionMessage(named) && !FailureMessage.isConnectionMessage(helper), "never offline")
        #expect(UnavailableVideos.reason(forFailure: helper) == .paid && UnavailableVideos.reason(forFailure: named) == .paid)
        var known = UnavailableVideos()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(known.record("paidGame001", .paid, now: now) == true && UnavailableVideos.Reason.paid.gone && known.goneIDs(now: now) == ["paidGame001"])
    }

    // MARK: The lists

    /// Home, page two (FEwhat_to_watch's continuation): a paid game's lockup, beside an ordinary one. Its only pictures are lh3 posters; its
    /// paid signal is the commerce badge ("Try now") in its own metadata row.
    private static let home = #"""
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
    private func videos(_ home: String) throws -> [FeedVideo] {
        let response = try #require(JSONSerialization.jsonObject(with: Data(home.utf8)) as? [String: Any])
        return BrowseFeed.parse(response, now: Date(timeIntervalSince1970: 2_000_000_000)).videos
    }

    @Test func homeLeavesAPaidGameOutAndKeepsWhatDoesntSay() throws {
        #expect(try videos(Self.home).map(\.id) == ["freeVideo01"], "a promoted free video isn't paid")
        // The same lockup without its commerce badge (a list that doesn't say): kept, live, and pictured by its own poster.
        let stripped = Self.home.replacingOccurrences(of: #"{"badgeViewModel":{"badgeText":"Try now","badgeStyle":"BADGE_COMMERCE"}},"#, with: "")
        #expect(stripped != Self.home)
        let shown = try videos(stripped)
        #expect(shown.map(\.id) == ["paidGame001", "freeVideo01"])
        let game = try #require(shown.first)
        #expect(game.live == true && game.channelTitle == "Peacock")
        #expect(game.thumbnailURL?.absoluteString == "https://lh3.googleusercontent.com/scrubbedPoster=w1280-h720", "\(String(describing: game.thumbnailURL))")
    }

    /// A creator's "Fundraiser" is a commerce badge too, on an ordinary video, and "Free…" costs nothing, as the older row's rule has it.
    @Test(arguments: ["Fundraiser", "Free with ads"]) func aBadgeThatAsksForNoMoneyIsKept(badge: String) throws {
        let free = Self.home.replacingOccurrences(of: #""badgeText":"Try now","badgeStyle":"BADGE_COMMERCE""#, with: #""badgeText":"\#(badge)","badgeStyle":"BADGE_COMMERCE""#)
        #expect(free != Self.home)
        #expect(try videos(free).map(\.id) == ["paidGame001", "freeVideo01"])
    }

    /// A Cinemax film's lockup (scrubbed): "Network • Feed" channel text, an "Upcoming" overlay, "Try now" beside "YouTube featured" and a rating.
    @Test func aFilmStillToComeIsLeftOut() throws {
        let film = Self.home.replacingOccurrences(of: #"{"metadataParts":[{"text":{"content":"Peacock"}}]}"#, with: #"{"metadataParts":[{"text":{"content":"Cinemax \u2022 Cinemax East"}}]}"#)
            .replacingOccurrences(of: #"{"badgeViewModel":{"badgeText":"YouTube featured","badgeStyle":"BADGE_PROMOTED"}}]}]}}}},"#,
                                  with: #"{"badgeViewModel":{"badgeText":"YouTube featured","badgeStyle":"BADGE_PROMOTED"}},{"badgeViewModel":{"badgeText":"R","badgeStyle":"BADGE_DEFAULT"}}]}]}}}},"#)
            .replacingOccurrences(of: #""text":"LIVE","badgeStyle":"THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE""#, with: #""text":"Upcoming","badgeStyle":"THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT""#)
        #expect(film.contains("Cinemax East") && film.contains("Upcoming") && film.contains(#""badgeText":"R""#))
        #expect(try videos(film).map(\.id) == ["freeVideo01"])
    }

    /// Search's older rows: a YPC badge leaves the row out, except "Free with ads".
    @Test func searchLeavesPaidRowsOut() {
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
    }

    /// With no listing as wide as a card it asks for the live frame, which goes stale; a recording keeps hq720.
    @Test func aLiveCardsPictureIsTheLiveFrame() throws {
        let liveRow: [String: Any] = ["videoRenderer": ["videoId": "LiveLiveLiv", "title": ["simpleText": "Live"], "ownerText": ["runs": [["text": "Lofi"]]],
                                                        "badges": [["metadataBadgeRenderer": ["style": "BADGE_STYLE_TYPE_LIVE_NOW", "label": "LIVE"]]],
                                                        "thumbnail": ["thumbnails": [["url": "https://i.ytimg.com/vi/LiveLiveLiv/hqdefault_live.jpg?sqp=x", "width": 480]]]]]
        let live = SearchResults.parse(["contents": ["itemSectionRenderer": ["contents": [liveRow]]]]).videos
        #expect(live.first?.thumbnailURL?.absoluteString == "https://i.ytimg.com/vi/LiveLiveLiv/hq720_live.jpg", "\(live)")
        let liveURL = try #require(CardArtwork.primary(videoID: "LiveLiveLiv", listing: live.first?.thumbnailURL))
        #expect(CardArtwork.isLiveFrame(liveURL) && CardArtwork.fallback(videoID: "LiveLiveLiv", primary: liveURL)?.lastPathComponent == "hqdefault_live.jpg")
        let recorded = try #require(CardArtwork.primary(videoID: "abcdefghijk", listing: nil))
        #expect(recorded.lastPathComponent == "hq720.jpg" && !CardArtwork.isLiveFrame(recorded))
        #expect(CardArtwork.fallback(videoID: "abcdefghijk", primary: recorded)?.lastPathComponent == "hqdefault.jpg")
        #expect(!CardArtwork.isLiveFrame(URL(string: "https://example.com/vi/x/hq720_live.jpg")!) && !CardArtwork.hosts.contains("example.com"))
    }
}
