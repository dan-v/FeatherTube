import Foundation
import Testing
import TubeCore

@Suite struct ChannelTabTests {
    @Test func channelTabs() {
        // The token YouTube's own channel header sent for this channel and panel ID.
        let token = ChannelAbout.continuation(channelID: "UCYO_jab_esuFRV4b17AJtAw", panel: UUID(uuidString: "6c7020d1-0000-2b84-ab8e-d4f547f7dcb8")!)
        #expect(token == "4qmFsgJgEhhVQ1lPX2phYl9lc3VGUlY0YjE3QUp0QXcaRDhnWXJHaW1hQVNZS0pEWmpOekF5TUdReExUQXdNREF0TW1JNE5DMWhZamhsTFdRMFpqVTBOMlkzWkdOaU9BJTNEJTNE",
                     "The About panel's continuation matches the one the web page sends")

        func link(_ title: String, _ shown: String, redirect: String?) -> [String: Any] {
            var runs: [[String: Any]] = []
            if let redirect { runs = [["onTap": ["innertubeCommand": ["urlEndpoint": ["url": redirect]]]]] }
            return ["channelExternalLinkViewModel": ["title": ["content": title], "link": ["content": shown, "commandRuns": runs]]]
        }
        let model: [String: Any] = [
            "description": "Math, visually.\n", "subscriberCountText": "8.76M subscribers", "videoCountText": "247 videos",
            "viewCountText": "794,112,484 views", "joinedDateText": ["content": "Joined Mar 3, 2015"], "country": "United States",
            "links": [link("Site", "3blue1brown.com", redirect: "https://www.youtube.com/redirect?event=channel_description&q=https%3A%2F%2Fwww.3blue1brown.com"),
                      link("Patreon", "patreon.com/3blue1brown", redirect: nil),
                      link("Odd", "javascript:alert(1)", redirect: "https://www.youtube.com/redirect?q=javascript%3Aalert(1)")]
        ]
        let panel: [String: Any] = ["onResponseReceivedEndpoints": [["appendContinuationItemsAction": ["continuationItems": [["aboutChannelRenderer": ["metadata": ["aboutChannelViewModel": model]]]]]]]]
        guard let about = ChannelAbout.parse(panel) else { Issue.record("The About panel reads"); return }
        #expect(about.description == "Math, visually." && about.joined == "Joined Mar 3, 2015")
        #expect(about.facts == ["8.76M subscribers", "247 videos", "794,112,484 views", "Joined Mar 3, 2015", "United States"])
        #expect(about.links.map(\.url.absoluteString) == ["https://www.3blue1brown.com", "https://patreon.com/3blue1brown"],
                     "Links go to the redirect's target, or the shown address; only web addresses")
        #expect(ChannelAbout.parse(["contents": [:]]) == nil)

        // A channel's own Playlists tab rows say only "Playlist": no owner.
        let own = PlaylistList.parse(["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["lockupViewModel": [
            "contentId": "PLown", "contentType": "LOCKUP_CONTENT_TYPE_PLAYLIST",
            "metadata": ["lockupMetadataViewModel": ["title": ["content": "Essence of calculus"], "metadata": ["contentMetadataViewModel": ["metadataRows": [
                ["metadataParts": [["text": ["content": "Playlist"]]]]]]]]]]]]]]])
        #expect(own.playlists.map(\.id) == ["PLown"] && own.playlists[0].owner == nil)
    }
}
