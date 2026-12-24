import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The account's lists read page by page, the two it changes, and what a video's watch page is kept for.
extension SharedStateTests {
    // MARK: Answers as YouTube shapes them

    /// A page of `rows`, and where the next one starts.
    static func page(_ rows: [JSON], next: String? = nil) -> JSON {
        ["onResponseReceivedActions": [["appendContinuationItemsAction": ["continuationItems": rows + more(next)]]]]
    }
    private static func more(_ token: String?) -> [JSON] {
        token.map { [["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": $0]]]]] } ?? []
    }
    static func row(_ n: Int) -> JSON {
        ["playlistVideoRenderer": ["videoId": FeedVideo.sample(n).id, "setVideoId": "entry-\(n)", "title": ["simpleText": "Video \(n)"], "lengthText": ["simpleText": "10:00"]]]
    }
    static func card(_ n: Int, age: String = "1 hour ago") -> JSON {
        ["lockupViewModel": ["contentId": FeedVideo.sample(n).id, "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
            "contentImage": ["thumbnailViewModel": ["overlays": [["thumbnailBottomOverlayViewModel": ["badges": [["thumbnailBadgeViewModel": ["text": "10:00"]]]]]]]],
            "metadata": ["lockupMetadataViewModel": ["title": ["content": "Video \(n)"],
                "metadata": ["contentMetadataViewModel": ["metadataRows": [["metadataParts": [["text": ["content": "Channel"]], ["text": ["content": age]]]]]]]]]]]
    }
    static func subscription(_ n: Int) -> JSON { ["channelRenderer": ["channelId": Channel.sample(n).id, "title": ["simpleText": "Channel \(n)"]]] }
    /// A watch page suggesting video `n`, whose comments open from `comments`.
    static func watchPage(suggesting n: Int, comments: String? = "comments") -> JSON {
        let section: JSON = ["itemSectionRenderer": ["sectionIdentifier": "comment-item-section",
                                                     "contents": comments.map { more($0) } ?? [["messageRenderer": JSON()]]]]
        let owner: JSON = ["videoSecondaryInfoRenderer": ["owner": ["videoOwnerRenderer": ["thumbnail": ["thumbnails": [["url": "https://yt3.ggpht.com/\(n)"]]]]]]]
        return ["contents": ["twoColumnWatchNextResults": ["results": ["results": ["contents": [owner, section]]],
                                                           "secondaryResults": ["secondaryResults": ["results": [card(n)]]]]]]
    }
    static let noComments: JSON = ["onResponseReceivedEndpoints": [["reloadContinuationItemsCommand": ["continuationItems": [JSON]()]]]]

    // MARK: Pages

    @Test func aListIsReadToItsLimit() async throws {
        let youTube = youTube { _, body in
            let page = (body["continuation"] as? String).flatMap { Int($0) } ?? 0
            return Self.page((1...4).map { Self.card(page * 3 + $0) }, next: "\(page + 1)")
        }
        var shown: [Int] = []
        let found = try await YouTubeAccount.browseFeed("FEsubscriptions", limit: 12, progress: { shown.append($0.count) })
        #expect(found.videos.map(\.id) == (1...10).map { FeedVideo.sample($0).id }, "in order, each once")
        #expect(found.continuation == "3" && shown == [4, 7], "three quarters is near enough; shown as they come")
        #expect(youTube.calls.map { $0.json["browseId"] as? String ?? $0.json["continuation"] as? String } == ["FEsubscriptions", "1", "2"])
        #expect(try await YouTubeAccount.browseFeed("FEsubscriptions", limit: 100, pages: 2).videos.count == 7, "or to its number of pages")
        #expect(try await YouTubeAccount.browseFeed("FEsubscriptions", limit: 2).videos.count == 2)
        leaveYouTube()
    }

    /// After a long time away Latest reads on until it reaches the last refresh.
    @Test func latestReachesBackToTheLastRefresh() async throws {
        let youTube = youTube { _, body in
            let page = (body["continuation"] as? String).flatMap { Int($0) } ?? 0
            return Self.page([Self.card(page * 2 + 1, age: "\(page * 5 + 1) hours ago"), Self.card(page * 2 + 2, age: "\(page * 5 + 2) hours ago")], next: "\(page + 1)")
        }
        let found = try await YouTubeAccount.browseFeed("FEsubscriptions", limit: 2, pages: 10, reachingBack: ago(10 * 3600).timeIntervalSince1970)
        #expect(found.videos.count == 6 && youTube.calls.count == 3)
        leaveYouTube()
    }

    @Test func aRepeatedPageEndsTheList() async throws {
        let youTube = youTube { _, body in Self.page([Self.card(body["continuation"] == nil ? 1 : 2)], next: "again") }
        let found = try await YouTubeAccount.browseFeed("FEsubscriptions", limit: 100)
        #expect(found.videos.count == 2 && found.continuation == nil && youTube.calls.count == 2)
        leaveYouTube()
    }

    /// The first page is enough to open History with. It waited for four, and one that failed took the rest with it.
    @Test func historyOpensWithItsFirstPageOfVideos() async throws {
        let youTube = youTube { _, body in
            switch body["continuation"] as? String {
            case nil: Self.page([], next: "first")
            case "first": Self.page([Self.row(1)], next: "second")
            default: throw Self.http(500)
            }
        }
        let list = Page()
        list.replace(with: try await Resolver().accountHistory(), read: Date())
        #expect(list.videos.map(\.id) == [FeedVideo.sample(1).id] && youTube.calls.count == 2)
        list.loadMore()
        await until({ !list.loadingMore })
        #expect(list.videos.count == 1 && list.moreError != nil && helper.runs == 0)
        leaveYouTube()
    }

    /// Scrolling asks for one page of videos, past any that hold none.
    @Test func scrollingLooksPastEmptyPages() async throws {
        let youTube = youTube { _, body in
            body["continuation"] as? String == "empty" ? Self.page([], next: "full") : Self.page([Self.row(1)], next: "later")
        }
        let next = try await YouTubeAccount.nextPage(path: "browse", continuation: "empty", search: false, account: true)
        #expect(next.videos == [try #require(next.videos.first)] && next.continuation == "later" && youTube.calls.count == 2)
        leaveYouTube()
    }

    /// Home and Search show pages as they come. Latest doesn't, and would take a part for everything new.
    @Test func whatIsAlreadyShownStaysWhenALaterPageFails() async throws {
        var failure: any Error = Refused()
        let answer: (String, JSON) throws -> JSON = { _, body in
            if body["continuation"] != nil { throw failure }
            return Self.page([Self.card(1), Self.card(2)], next: "next")
        }
        let youTube = youTube(answer)
        var shown: [FeedVideo] = []
        let page = try await YouTubeAccount.browseFeed("FEwhat_to_watch", limit: 300, pages: 2, progress: { shown = $0 })
        #expect(shown.count == 2 && page.videos == shown && page.continuation == "next", "scrolling asks for it again")
        youTube.answer = { _, body in body["continuation"] == nil ? Self.page([Self.card(1), Self.card(2)], next: "next") : ["error": ["code": 400]] }
        #expect(try await YouTubeAccount.browseFeed("FEwhat_to_watch", limit: 300, pages: 2, progress: { _ in }).videos.count == 2, "nor does it matter how it says so")
        youTube.answer = answer
        await #expect(throws: Refused.self) { try await YouTubeAccount.browseFeed("FEsubscriptions", limit: 300, pages: 2) }
        failure = SessionRejected()
        await #expect(throws: SessionRejected.self) { try await YouTubeAccount.browseFeed("FEwhat_to_watch", limit: 300, pages: 2, progress: { _ in }) }
        failure = CancellationError()
        await #expect(throws: CancellationError.self) { try await YouTubeAccount.browseFeed("FEwhat_to_watch", limit: 300, pages: 2, progress: { _ in }) }
        leaveYouTube()
    }

    @Test func subscriptionsAreReadWhole() async throws {
        let youTube = youTube { _, body in
            body["continuation"] == nil ? Self.page([Self.subscription(1), Self.subscription(2)], next: "next") : Self.page([Self.subscription(2), Self.subscription(3)])
        }
        #expect(try await YouTubeAccount.subscriptions().map(\.id) == (1...3).map { Channel.sample($0).id })
        youTube.answer = { _, body in body["continuation"] == nil ? Self.page([Self.subscription(1)], next: "next") : ["unfamiliar": 1] }
        await #expect(throws: AppFailure.self, "a part would unsubscribe the rest") { try await YouTubeAccount.subscriptions() }
        youTube.answer = { _, _ in Self.page([Self.subscription(1)], next: "next") }
        await #expect(throws: AppFailure.self, "back at a page it has read") { try await YouTubeAccount.subscriptions() }
        var page = 0
        youTube.answer = { _, _ in page += 1; return Self.page([Self.subscription(page)], next: "\(page)") }
        await #expect(throws: AppFailure.self, "more to come, however long it reads") { try await YouTubeAccount.subscriptions() }
        leaveYouTube()
    }

    /// The helper stops where it's told to, and doesn't say whether that was the end.
    @Test func asManyChannelsAsTheHelperWasAskedForIsAPart() async throws {
        _ = youTube { _, _ in ["unfamiliar": 1] }
        func entries(_ count: Int) -> Data {
            let rows = (1...count).map { #"{"id":"\#(Channel.sample($0).id)","title":"Channel \#($0)"}"# }
            return Data(#"{"entries":[\#(rows.joined(separator: ","))]}"#.utf8)
        }
        helper.answer = entries(3)
        #expect(try await Resolver().accountSubscriptions().count == 3)
        let limit = try #require(helper.lastAsked.firstMatch(of: /--playlist-end (\d+)/).flatMap { Int($0.1) })
        helper.answer = entries(limit)
        await #expect(throws: AppFailure.self) { try await Resolver().accountSubscriptions() }
        leaveYouTube()
    }

    /// It's told how many: after days away the newest hundred don't reach back to the last ones read.
    @Test(arguments: [(0.5, 100), (4, 300)]) func theHelperReadsMoreOfLatestAfterDaysAway(_ days: Double, _ count: Int) async throws {
        _ = youTube { _, _ in ["unfamiliar": 1] }
        helper.answer = Data(#"{"entries":[{"id":"\#(FeedVideo.sample(1).id)","title":"Video 1"}]}"#.utf8)
        #expect(try await Resolver().subscriptionVideos(since: Date(timeIntervalSinceNow: -days * 86_400)).count == 1)
        #expect(helper.runs == 1 && helper.lastAsked.contains("--playlist-end \(count) "))
        leaveYouTube()
    }

    /// Rows in a form nobody can read aren't an empty list, which would replace the one that's kept, nor the end of one.
    @Test func whatNobodyCanReadIsNotTheEndOfAList() async throws {
        let unreadable = Self.page([["playlistVideoRenderer": ["videoId": FeedVideo.sample(3).id]]])
        let youTube = youTube { _, _ in unreadable }
        helper.answer = Data(#"{"entries":[{"id":"\#(FeedVideo.sample(2).id)","title":"Video 2"}]}"#.utf8)
        #expect(try await Resolver().watchLaterPage().videos.map(\.id) == [FeedVideo.sample(2).id] && helper.runs == 1)
        #expect(try await Resolver().accountHistory().videos.map(\.id) == [FeedVideo.sample(2).id] && helper.runs == 2)
        youTube.answer = { _, body in body["continuation"] == nil ? Self.page([Self.row(1)], next: "next") : unreadable }
        let list = Page()
        list.replace(with: try await Resolver().watchLaterPage(), read: Date())
        list.loadMore()
        await until({ !list.loadingMore })
        #expect(list.videos.count == 1 && list.moreError != nil && list.more != nil && helper.runs == 2)
        leaveYouTube()
    }

    /// A playlist that's gone is a page with a message and nothing else.
    @Test func aPlaylistNobodyCanSeeSaysSo() async throws {
        let youTube = youTube { _, _ in ["alerts": [["alertRenderer": ["type": "ERROR", "text": ["runs": [["text": "The playlist does not exist."]]]]]]] }
        func said() async -> String? { do { _ = try await Resolver().playlistPage(id: "PL0123456789"); return nil } catch { return error.localizedDescription } }
        #expect(await said() == "YouTube doesn’t show this playlist. It may be private or deleted.")
        let titled: JSON = ["header": ["pageHeaderRenderer": ["pageTitle": "Title"]], "contents": ["twoColumnBrowseResultsRenderer": JSON()]]
        youTube.answer = { _, _ in titled }
        #expect(try await Resolver().playlistPage(id: "PL0123456789").details?.title == "Title")
        youTube.answer = { _, _ in titled.merging(["contents": ["listViewModel": JSON()]]) { $1 } }
        #expect(await said() == "YouTube changed how it sends this list. Try refreshing.")
        #expect(helper.runs == 0)
        leaveYouTube()
    }

    /// Asked for a tab it doesn't have, YouTube sends a channel's Home, whose videos were never streams.
    @Test func aTabTheChannelLacksIsEmpty() async throws {
        let network = PublicChannel.transport, youTube = FakeTransport(), channel = Channel.sample(1)
        PublicChannel.transport = youTube
        defer { PublicChannel.transport = network }
        func tab(_ params: String, _ row: JSON) -> JSON {
            ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": [
                "selected": true, "endpoint": ["browseEndpoint": ["params": params]], "content": ["richGridRenderer": ["contents": [["richItemRenderer": ["content": row]]]]]]]]]]]
        }
        youTube.answer = { _, body in tab(try #require(body["params"] as? String), Self.card(1)) }
        #expect(try await PublicChannel.streams(for: channel).map(\.id) == [FeedVideo.sample(1).id])
        youTube.answer = { _, _ in tab("EghmZWF0dXJlZPIGBAoCMgA%3D", Self.card(1)) }
        #expect(try await PublicChannel.streams(for: channel).isEmpty)
        #expect(try await PublicChannel.playlists(for: channel).isEmpty)
        youTube.answer = { _, body in tab(try #require(body["params"] as? String), ["lockupViewModel": ["contentId": FeedVideo.sample(1).id]]) }
        await #expect(throws: AppFailure.self) { try await PublicChannel.streams(for: channel) }
        await #expect(throws: AppFailure.self) { try await PublicChannel.playlists(for: channel) }
    }

    /// The next page would be asked for as the account signed in meanwhile, and its channels added to this one's.
    @Test func aListEndsWithItsSession() async throws {
        let youTube = youTube { _, body in body["continuation"] == nil ? Self.page([Self.subscription(1)], next: "next") : Self.page([Self.subscription(2)]) }
        youTube.beforeAnswer = { [unowned youTube] request in
            guard youTube.calls.count == 1, !request.isHomePage else { return }
            // Its turn comes once the page is here and being read.
            Task { try? self.session.save(Self.cookies("another-made-up-cookie")) }
        }
        await #expect(throws: CancellationError.self) { _ = try await YouTubeAccount.subscriptions() }
        #expect(youTube.calls.count == 1)
        await until({ PremiumSession.read() != self.cookies })
        leaveYouTube()
    }

    /// Asked by the app itself, a request a page and without the account; the helper isn't started.
    @Test func aSearchWithinAChannelIsAskedDirectly() async throws {
        func result(_ n: Int, url: String = "/watch") -> JSON {
            ["itemSectionRenderer": ["contents": [["videoRenderer": ["videoId": FeedVideo.sample(n).id, "title": ["runs": [["text": "Video \(n)"]]],
                "lengthText": ["simpleText": "10:00"], "navigationEndpoint": ["commandMetadata": ["webCommandMetadata": ["url": url]]]]]]]]
        }
        let network = PublicChannel.transport, youTube = FakeTransport(), channel = Channel.sample(1)
        PublicChannel.transport = youTube
        defer { PublicChannel.transport = network }
        youTube.answer = { _, body in
            if body["continuation"] != nil { return Self.page([result(3)]) }
            let found = [result(1), result(2, url: "/shorts/" + FeedVideo.sample(2).id)] + Self.more("next")
            return ["contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["title": "Home"]],
                ["expandableTabRenderer": ["content": ["sectionListRenderer": ["contents": found]]]]]]]]
        }
        let list = Page()
        list.replace(with: try await Resolver().channelSearchPage(channel: channel, query: "two words"), read: Date())
        #expect(list.videos.map(\.id) == [FeedVideo.sample(1).id], "no Shorts")
        #expect(list.videos.first?.channelID == channel.id && list.videos.first?.channelTitle == channel.title)
        let answer = youTube.answer
        youTube.answer = { _, _ in throw Self.http(500) }
        list.loadMore()
        await until({ !list.loadingMore })
        #expect(list.moreError != nil && list.videos.count == 1)
        youTube.answer = answer
        list.loadMore(retry: true)
        await until({ !list.loadingMore })
        #expect(list.videos.map(\.id) == [1, 3].map { FeedVideo.sample($0).id } && list.more == nil && list.moreError == nil)
        #expect(youTube.paths == ["browse", "browse", "browse"] && helper.runs == 0)
        let asked = youTube.sent[0]
        #expect(asked.json["browseId"] as? String == channel.id && asked.json["query"] as? String == "two words" && asked.json["params"] as? String == "EgZzZWFyY2jyBgQKAloA")
        #expect(youTube.sent[2].json["continuation"] as? String == "next")
        #expect(youTube.sent.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil && $0.value(forHTTPHeaderField: "Authorization") == nil })
        youTube.answer = { _, _ in ["unfamiliar": 1] }
        await #expect(throws: AppFailure.self) { try await Resolver().channelSearchPage(channel: channel, query: "two words") }
        #expect(helper.runs == 0)
    }

    // MARK: Watch Later

    @Test func watchLaterIsChangedByVideo() async throws {
        let youTube = youTube { _, _ in ["status": "STATUS_SUCCEEDED"] }
        let id = FeedVideo.sample(1).id
        try await YouTubeAccount.setWatchLater(videoID: id, saved: true)
        try await YouTubeAccount.setWatchLater(videoID: id, saved: false)
        #expect(youTube.calls.map(\.apiPath) == ["browse/edit_playlist", "browse/edit_playlist"])
        #expect(youTube.calls.compactMap { ($0.json["actions"] as? [JSON])?.first as NSDictionary? }
                == [["action": "ACTION_ADD_VIDEO", "addedVideoId": id], ["action": "ACTION_REMOVE_VIDEO_BY_VIDEO_ID", "removedVideoId": id]])
        youTube.answer = { _, _ in ["status": "STATUS_FAILED"] }
        await #expect(throws: AppFailure.self) { try await YouTubeAccount.setWatchLater(videoID: id, saved: true) }
        #expect(youTube.calls.count == 3)
        leaveYouTube()
    }

    /// Refused by video, the list is paged for the entry's own ID.
    @Test(arguments: ["a status", "an error", "HTTP 400"]) func aRefusedRemovalFindsTheEntry(_ refusal: String) async throws {
        let youTube = youTube { path, body in
            guard path == "browse" else {
                guard (body["actions"] as? [JSON])?.first?["removedVideoId"] != nil else { return [:] }
                switch refusal {
                case "a status": return ["status": "STATUS_FAILED"]
                case "an error": return ["error": ["code": 400]]
                default: throw Self.http(400)
                }
            }
            return body["continuation"] == nil ? Self.page([Self.row(1)], next: "next") : Self.page([Self.row(2)], next: "last")
        }
        try await YouTubeAccount.setWatchLater(videoID: FeedVideo.sample(2).id, saved: false)
        #expect(youTube.calls.map(\.apiPath) == ["browse/edit_playlist", "browse", "browse", "browse/edit_playlist"])
        #expect(youTube.calls[1].json["browseId"] as? String == "VLWL" && youTube.calls[2].json["continuation"] as? String == "next")
        #expect((youTube.calls[3].json["actions"] as? [NSDictionary]) == [["action": "ACTION_REMOVE_VIDEO", "setVideoId": "entry-2"]])
        leaveYouTube()
    }

    @Test func aRemovalStopsWhereTheListDoes() async throws {
        var last: Int? = 3
        let youTube = youTube { path, body in
            guard path == "browse" else { return ["status": "STATUS_FAILED"] }
            let page = (body["continuation"] as? String).flatMap { Int($0) } ?? 1
            return Self.page([Self.row(100 + page)], next: page == last ? nil : "\(page + 1)")
        }
        try await YouTubeAccount.setWatchLater(videoID: FeedVideo.sample(1).id, saved: false)
        #expect(youTube.calls.count == 4, "it isn't in the list: that's what was wanted")
        last = nil
        await #expect(throws: AppFailure.self) { try await YouTubeAccount.setWatchLater(videoID: FeedVideo.sample(1).id, saved: false) }
        #expect(youTube.calls.count == 4 + 1 + 30, "no more than thirty pages")
        leaveYouTube()
    }

    /// Not finding the entry's ID isn't the same as finding it gone.
    @Test(arguments: ["without its ID", "in a form nobody can read"]) func aRefusedRemovalOfWhatIsStillThereSaysSo(_ listed: String) async throws {
        let rows: [JSON] = listed == "without its ID" ? [Self.row(2), Self.card(1)] : [["playlistVideoRenderer": ["id": FeedVideo.sample(1).id]]]
        let youTube = youTube { path, _ in path == "browse" ? Self.page(rows) : ["status": "STATUS_FAILED"] }
        await #expect(throws: AppFailure.self) { try await YouTubeAccount.setWatchLater(videoID: FeedVideo.sample(1).id, saved: false) }
        #expect(youTube.calls.map(\.apiPath) == ["browse/edit_playlist", "browse"])
        leaveYouTube()
    }

    /// Nor is a second refusal, with YouTube's 200 on it, or a list that leads back to where it's been.
    @Test(arguments: ["refused again", "round in a circle"]) func aRemovalThatDidntHappenSaysSo(_ way: String) async throws {
        let youTube = youTube { path, _ in
            path == "browse" ? Self.page([Self.row(way == "refused again" ? 1 : 2)], next: "next") : ["status": "STATUS_FAILED"]
        }
        await #expect(throws: AppFailure.self) { try await YouTubeAccount.setWatchLater(videoID: FeedVideo.sample(1).id, saved: false) }
        #expect(youTube.calls.map(\.apiPath) == ["browse/edit_playlist", "browse", way == "refused again" ? "browse/edit_playlist" : "browse"])
        leaveYouTube()
    }

    /// No network, or another account by now: paging the list wouldn't do better, or would do it to theirs.
    @Test func onlyARefusalPagesTheList() async throws {
        let youTube = youTube { _, _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: URLError.self) { try await YouTubeAccount.setWatchLater(videoID: FeedVideo.sample(1).id, saved: false) }
        youTube.answer = { path, _ in path == "browse" ? Self.page([], next: "next") : ["status": "STATUS_FAILED"] }
        youTube.beforeAnswer = { [unowned youTube] request in
            if request.apiPath == "browse", youTube.calls.count == 4 { try self.session.save(Self.cookies("another-made-up-cookie")) }
        }
        await #expect(throws: CancellationError.self) { try await YouTubeAccount.setWatchLater(videoID: FeedVideo.sample(1).id, saved: false) }
        #expect(youTube.calls.map(\.apiPath) == ["browse/edit_playlist", "browse/edit_playlist", "browse", "browse"])
        leaveYouTube()
    }

    // MARK: The watch page

    @Test func oneReadOfAWatchPageAnswersEveryone() async throws {
        let youTube = youTube { _, body in body["continuation"] == nil ? Self.watchPage(suggesting: 2) : Self.noComments }
        let id = FeedVideo.sample(1).id
        #expect(YouTubeAccount.cachedWatchMarks(videoID: id) == nil && YouTubeAccount.ownerAvatar(videoID: id) == nil)
        async let related = YouTubeAccount.related(videoID: id), marks = YouTubeAccount.watchMarks(videoID: id)
        #expect(try await related.map(\.video.id) == [FeedVideo.sample(2).id])
        #expect(await marks != nil && YouTubeAccount.cachedWatchMarks(videoID: id) != nil)
        #expect(YouTubeAccount.ownerAvatar(videoID: id)?.lastPathComponent == "2" && YouTubeAccount.knownClosedComments(videoID: id) == nil)
        _ = try await YouTubeAccount.related(videoID: id)
        #expect(youTube.calls.map { $0.json["videoId"] as? String } == [id])
        _ = try await YouTubeAccount.comments(videoID: id, token: nil)
        #expect(youTube.calls.dropFirst().map { $0.json["continuation"] as? String } == ["comments"], "where they start was on the page")
        _ = try await YouTubeAccount.comments(videoID: id, token: nil)
        #expect(youTube.calls.dropFirst(2).map { $0.json["videoId"] as? String } == [id, nil], "a second try asks afresh")
        leaveYouTube()
    }

    @Test func closedCommentsAreKnownFromTheWatchPage() async throws {
        let youTube = youTube { _, _ in Self.watchPage(suggesting: 2, comments: nil) }
        let id = FeedVideo.sample(1).id
        _ = try await YouTubeAccount.related(videoID: id)
        #expect(YouTubeAccount.knownClosedComments(videoID: id) == .turnedOff)
        #expect(try await YouTubeAccount.comments(videoID: id, token: nil).availability == .turnedOff && youTube.calls.count == 1)
        leaveYouTube()
    }

    /// Eight videos' pages, everything of one going together.
    @Test func theOldestWatchPageGoesWhole() async throws {
        let youTube = youTube { _, _ in Self.watchPage(suggesting: 20) }
        for n in 1...9 { _ = try await YouTubeAccount.related(videoID: FeedVideo.sample(n).id) }
        let first = FeedVideo.sample(1).id
        #expect(YouTubeAccount.cachedWatchMarks(videoID: first) == nil && YouTubeAccount.ownerAvatar(videoID: first) == nil)
        #expect((2...9).allSatisfy { YouTubeAccount.cachedWatchMarks(videoID: FeedVideo.sample($0).id) != nil })
        _ = try await YouTubeAccount.related(videoID: FeedVideo.sample(2).id)
        #expect(youTube.calls.count == 9)
        try session.save(cookies)
        #expect(YouTubeAccount.cachedWatchMarks(videoID: FeedVideo.sample(9).id) == nil, "nor do they outlive the session")
        leaveYouTube()
    }

    /// The same video opened again under the next account, as the last one's read of it ends.
    @Test func aReadThatEndsWithItsSessionLeavesTheNextOnesAlone() async throws {
        let youTube = youTube { _, _ in Self.watchPage(suggesting: 2) }, gate = Answer<Void>(), id = FeedVideo.sample(1).id
        youTube.beforeAnswer = { if !$0.isHomePage { try await gate() } }
        let last = Task { try await YouTubeAccount.related(videoID: id) }
        await until({ gate.asked == 1 })
        try session.save(Self.cookies("another-made-up-cookie"))
        let next = Task { try await YouTubeAccount.related(videoID: id) }
        await until({ gate.asked == 2 })
        gate.fail(URLError(.cancelled))
        await #expect(throws: CancellationError.self) { try await last.value }
        let marks = Task { await YouTubeAccount.watchMarks(videoID: id) }
        for _ in 0..<50 { await Task.yield() }
        while gate.isWaiting { gate.give(()) }
        #expect(try await next.value.count == 1)
        #expect(await marks.value != nil && youTube.calls.count == 2, "still one request for the two that ask")
        leaveYouTube()
    }

    /// Fresh for you's seeds are the video's, not the viewer's.
    @Test func publicSuggestionsCarryNoAccount() async throws {
        let youTube = youTube { _, _ in Self.watchPage(suggesting: 2) }
        #expect(try await YouTubeAccount.publicRelated(videoID: FeedVideo.sample(1).id).count == 1)
        #expect(youTube.paths == ["next"] && youTube.sent[0].value(forHTTPHeaderField: "Cookie") == nil)
        #expect(YouTubeAccount.cachedWatchMarks(videoID: FeedVideo.sample(1).id) == nil)
        leaveYouTube()
    }

    /// Sharper previews and the account's resume position, from one read.
    @Test func theAccountsPlayerIsReadOnce() async throws {
        let id = FeedVideo.sample(1).id
        let youTube = youTube { _, _ in throw URLError(.timedOut) }
        _ = await YouTubeAccount.sharperStoryboard(videoID: id)
        youTube.answer = { _, _ in ["videoDetails": ["videoId": id], "playerConfig": ["playbackStartConfig": ["startSeconds": 42]]] }
        async let first = YouTubeAccount.sharperStoryboard(videoID: id), second = YouTubeAccount.sharperStoryboard(videoID: id)
        _ = await (first, second)
        #expect(youTube.calls.map(\.apiPath) == ["player", "player"] && AccountPlayback.startSeconds(for: id) == 42)
        youTube.beforeAnswer = { _ in try self.session.save(Self.cookies("another-made-up-cookie")) }
        _ = await YouTubeAccount.sharperStoryboard(videoID: FeedVideo.sample(2).id)
        #expect(AccountPlayback.count == 0, "another account's answer isn't this one's")
        leaveYouTube()
    }
}
