import Foundation
import Testing
@testable import TubeCore

/// What YouTube renames has to be noticed: an answer that only seems empty would take the place of the list that's kept.
@Suite struct UnfamiliarAnswerTests {
    typealias JSON = [String: Any]

    /// Every field and every constant of the recorded lists, one at a time.
    @Test(arguments: ["channel-videos", "channel-videos-continuation", "channel-live", "channel-playlists", "channel-search", "channel-search-continuation",
                      "search", "search-continuation", "playlist"])
    func aRenamedFieldDoesNotEmptyAList(_ recording: String) throws {
        func read(_ text: String) throws -> (count: Int, recognized: Bool, next: String?) {
            let answer = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? JSON)
            if recording == "channel-playlists" { let page = PlaylistList.parse(answer); return (page.playlists.count, page.recognized, page.continuation) }
            let page = switch recording.prefix(9) {
            case "channel-s": SearchResults.parseChannel(answer)
            case "channel-v", "channel-l": BrowseFeed.parse(answer)
            default: AccountList.parse(answer)
            }
            return (page.videos.count, page.recognized, page.continuation)
        }
        let text = String(decoding: try Fixtures.load(recording + ".json"), as: UTF8.self)
        let whole = try read(text)
        #expect(whole.count > 0 && whole.recognized)
        let names = Set(text.matches(of: /"([A-Za-z_]+)":|"([A-Z][A-Z_]{5,})"/).compactMap { ($0.1 ?? $0.2).map(String.init) })
        // Playlists by another name would pass for the courses among them, which aren't listed.
        for name in names where name != "LOCKUP_CONTENT_TYPE_PLAYLIST" {
            let page = try read(text.replacingOccurrences(of: "\"\(name)\"", with: "\"\(name)Renamed\""))
            #expect(page.count > 0 || !page.recognized, "\(name)")
            // Nor does it end one, whatever the next page's token is wrapped in.
            #expect(page.next == whole.next || !page.recognized || name == "token" || name.hasPrefix("continuation"), "\(name)")
        }
    }

    /// A page of nothing but what's left out on purpose is truly empty.
    @Test func whatIsLeftOutLeavesAnEmptyPage() {
        let rows: [(String, JSON)] = [
            ("a Short", lockup(opens: "/shorts/abcdefghijk")), ("an upcoming stream", lockup(badge: "Upcoming")),
            ("something paid", lockup(rows: [["badges": [["badgeViewModel": ["badgeText": "Try now", "badgeStyle": "BADGE_COMMERCE"]]]]])),
            ("a course", lockup(id: "PLcourse00000000", kind: "LOCKUP_CONTENT_TYPE_COURSE", badge: "12 lessons")),
            ("a Short in search", ["videoRenderer": ["navigationEndpoint": ["commandMetadata": ["webCommandMetadata": ["url": "/shorts/abcdefghijk"]]]]]),
            ("a premiere in search", ["videoRenderer": ["videoId": "abcdefghijk", "upcomingEventData": ["startTime": "1900000000"]]]),
            ("a video that's gone", ["playlistVideoRenderer": ["videoId": "abcdefghijk", "isPlayable": false]]),
            ("a shelf of Shorts", ["reelShelfRenderer": ["items": [["watchEndpoint": ["videoId": "abcdefghijk"]]]]]),
            ("an ad", ["adSlotRenderer": ["watchEndpoint": ["videoId": "abcdefghijk"]]]), ("a message", ["messageRenderer": ["text": "No videos yet"]])
        ]
        for (what, row) in rows {
            let alone = AccountList.parse(page([row]))
            #expect(alone.recognized && alone.videos.isEmpty, "\(what)")
            #expect(!AccountList.parse(page([row, lockup(title: nil)])).recognized, "\(what), beside a row nobody can read")
        }
    }

    @Test func rowsNobodyCanReadLeaveNoEmptyPage() {
        let rows: [(String, JSON)] = [
            ("no title", lockup(title: nil)), ("no length", lockup(badge: nil)), ("no kind", lockup(kind: nil)), ("no ID", lockup(id: nil)),
            ("live, without a title", lockup(title: nil, badge: "LIVE", style: "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE")),
            ("another kind, with a video's ID", lockup(kind: "LOCKUP_CONTENT_TYPE_WATCH")),
            ("no length in search", ["videoRenderer": ["videoId": "abcdefghijk", "title": ["simpleText": "Title"]]]),
            ("a new form of row", ["videoRowViewModel": ["onTap": ["watchEndpoint": ["videoId": "abcdefghijk"]]]])
        ]
        for (what, row) in rows {
            #expect(!AccountList.parse(page([row])).recognized, "\(what)")
            let both = AccountList.parse(page([row, lockup()]))
            #expect(both.recognized && both.videos.count == 1, "\(what), beside one that can be read")
        }
    }

    /// The signed-in Home came with this among its actions, without a video of its own.
    @Test func aMiniplayerIsNoVideo() {
        let command: JSON = ["showMiniplayerCommand": ["miniplayerCommand": ["watchEndpoint": ["videoId": "abcdefghijk"]]]]
        var empty = page([]); empty["onResponseReceivedActions"] = [command]
        #expect(AccountList.parse(empty).recognized)
        let channels: JSON = ["channelRenderer": ["channelId": "UC0000000000000000000001", "title": ["simpleText": "Channel"]]]
        var subscribed = page([channels]); subscribed["onResponseReceivedActions"] = [command]
        #expect(SubscriptionList.parse(subscribed).channels.count == 1)
    }

    /// Most channels never stream. Asked for their Live tab, YouTube sends their Home.
    @Test func aChannelsHomeIsNotTheTabAskedFor() throws {
        func recorded(_ name: String) throws -> JSON { try #require(JSONSerialization.jsonObject(with: Fixtures.load(name)) as? JSON) }
        let live = "EgdzdHJlYW1z8gYECgJ6AA==", playlists = "EglwbGF5bGlzdHPyBgQKAkIA"
        let home: JSON = ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [
            ["tabRenderer": ["selected": true, "endpoint": ["browseEndpoint": ["params": "EghmZWF0dXJlZPIGBAoCMgA%3D"]]]], ["tabRenderer": JSON()]]]]]
        #expect(ChannelPage.lacks(live, home) && ChannelPage.lacks(playlists, home))
        #expect(try !ChannelPage.lacks(live, recorded("channel-live.json")) && !ChannelPage.lacks(playlists, recorded("channel-playlists.json")))
        #expect(try ChannelPage.lacks(live, recorded("channel-videos.json")))
        #expect(!ChannelPage.lacks(live, [:]), "not if the page doesn't say")
    }

    @Test func channelsNobodyCanReadAreNotUnsubscribed() {
        #expect(!SubscriptionList.parse(page([["channelRenderer": ["id": "UC0000000000000000000001"]]])).recognized)
        #expect(SubscriptionList.parse(page([])).recognized)
    }

    // MARK: Pages

    func page(_ rows: [JSON]) -> JSON {
        ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["content": ["sectionListRenderer": ["contents": [["itemSectionRenderer": ["contents": rows]]]]]]]]]]]
    }
    func lockup(id: String? = "abcdefghijk", kind: String? = "LOCKUP_CONTENT_TYPE_VIDEO", title: String? = "Title", badge: String? = "10:00",
                style: String = "THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT", rows: [JSON] = [], opens: String = "/watch?v=abcdefghijk") -> JSON {
        var lockup: JSON = ["rendererContext": ["commandContext": ["onTap": ["innertubeCommand": ["commandMetadata": ["webCommandMetadata": ["url": opens]],
                                                                                                  "watchEndpoint": ["videoId": "abcdefghijk"]]]]]]
        lockup["contentId"] = id; lockup["contentType"] = kind
        lockup["contentImage"] = badge.map { ["thumbnailViewModel": ["overlays": [["thumbnailBottomOverlayViewModel": ["badges": [["thumbnailBadgeViewModel": ["text": $0, "badgeStyle": style]]]]]]]] }
        var metadata: JSON = ["metadata": ["contentMetadataViewModel": ["metadataRows": rows]]]
        metadata["title"] = title.map { ["content": $0] }
        lockup["metadata"] = ["lockupMetadataViewModel": metadata]
        return ["lockupViewModel": lockup]
    }
}
