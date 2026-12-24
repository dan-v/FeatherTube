import Foundation
import Testing
import TubeCore

private extension SponsorSegment {
    static func fixture(_ category: String, _ start: Double, _ end: Double) -> SponsorSegment {
        try! JSONDecoder().decode(SponsorSegment.self, from: JSONSerialization.data(withJSONObject: ["segment": [start, end], "category": category]))
    }
}

@Suite struct CommentTests {
    @Test func commentsAndSearchFilters() {
        let avatarURL = "https://yt3.ggpht.com/a=s88"
        let owner: [String: Any] = ["contents": ["twoColumnWatchNextResults": ["results": ["results": ["contents": [["videoPrimaryInfoRenderer": [:]], ["videoSecondaryInfoRenderer": ["owner": ["videoOwnerRenderer": ["thumbnail": ["thumbnails": [["url": "small"], ["url": avatarURL]]]]]]]]]]]]]
        #expect(RelatedVideos.ownerAvatar(inWatchNext: owner)?.absoluteString == avatarURL && RelatedVideos.ownerAvatar(inWatchNext: [:]) == nil)
        let filterNow = Date(timeIntervalSince1970: 2_000_000_000)
        func listed(daysOld: Double?, length: Double?) -> FeedVideo {
            FeedVideo(id: "dQw4w9WgXcQ", title: "t", channelID: "", channelTitle: "", duration: length, timestamp: daysOld.map { filterNow.timeIntervalSince1970 - $0 * 86_400 })
        }
        let week = SearchFilter(uploaded: .week), short = SearchFilter(length: .short), long = SearchFilter(length: .long)
        #expect(week.admits(listed(daysOld: 7, length: 60), now: filterNow) && !week.admits(listed(daysOld: 5_800, length: 60), now: filterNow))
        #expect(week.admits(listed(daysOld: nil, length: nil), now: filterNow) && SearchFilter().admits(listed(daysOld: 5_800, length: 9_000), now: filterNow))
        #expect(short.admits(listed(daysOld: 1, length: 240), now: filterNow) && !short.admits(listed(daysOld: 1, length: 300), now: filterNow))
        #expect(long.admits(listed(daysOld: 1, length: 1_200), now: filterNow) && !long.admits(listed(daysOld: 1, length: 60), now: filterNow))
        let uc = "UC" + String(repeating: "a", count: 22)
        #expect(VideoLink.searchInput(" https://youtu.be/dQw4w9WgXcQ?t=5 ") == .video && VideoLink.searchInput("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL1") == .video)
        #expect(VideoLink.searchInput("https://www.youtube.com/shorts/dQw4w9WgXcQ") == .shorts && VideoLink.searchInput(" https://m.youtube.com/shorts/dQw4w9WgXcQ?feature=share ") == .shorts)
        // Typed without https://, as an address bar takes it; the search field and ⌘K read links as a link handed to the app does.
        #expect(VideoLink.searchInput("youtu.be/dQw4w9WgXcQ") == .video && VideoLink.searchInput("www.youtube.com/watch?v=dQw4w9WgXcQ") == .video
                     && VideoLink.searchInput("youtube.com") == .search("youtube.com") && VideoLink.searchInput("youtu.be/x y") == .search("youtu.be/x y")
                     && VideoLink.searchInput("https://www.youtube.com/watch?list=PLabc") == .playlist("PLabc")
                     && VideoLink.searchInput("https://www.youtube.com/results?search_query=c%2B%2B+tips") == .search("c++ tips"), "links without a scheme; one reading of links")
        #expect(VideoLink.searchInput("https://www.youtube.com/c/veritasium") == .search("veritasium")
                     && VideoLink.searchInput("https://www.youtube.com/embed/videoseries?list=PLabc") != .video
                     && VideoLink.searchInput("https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ") == .video, "old channel URLs and embeds")
        #expect(VideoLink.searchInput("shorts") == .search("shorts") && VideoLink.searchInput("https://example.com/shorts/dQw4w9WgXcQ") == .search("https://example.com/shorts/dQw4w9WgXcQ"))
        #expect(VideoLink.searchInput("https://www.youtube.com/playlist?list=PLabc_-1") == .playlist("PLabc_-1"))
        #expect(VideoLink.searchInput("https://youtube.com/channel/\(uc)/videos") == .channel(uc))
        #expect(VideoLink.searchInput("https://m.youtube.com/@someone/videos") == .search("@someone"))
        // An 11-letter word stays a search, other sites' links are just text, and a link with nothing usable searches as typed.
        #expect(VideoLink.searchInput("photography") == .search("photography") && VideoLink.searchInput("dQw4w9WgXcQ") == .search("dQw4w9WgXcQ"))
        #expect(VideoLink.searchInput("https://example.com/playlist?list=PL1") == .search("https://example.com/playlist?list=PL1"))
        #expect(VideoLink.searchInput("https://youtube.com/playlist?list=a/b") == .search("https://youtube.com/playlist?list=a/b"))
        #expect(SearchFilter().params == "EgIQAQ==")
        #expect(SearchFilter(uploaded: .week).params == "EgQIAxAB")
        #expect(SearchFilter(length: .short).params == "EgQQARgB")
        // Against the values YouTube's own filter menu sends.
        let expected: [(SearchFilter.Uploaded, SearchFilter.Length, String)] = [
            (.today, .any, "EgQIAhAB"), (.month, .any, "EgQIBBAB"), (.year, .any, "EgQIBRAB"),
            (.any, .long, "EgQQARgC"), (.any, .medium, "EgQQARgD"), (.week, .short, "EgYIAxABGAE=")]
        for (uploaded, length, params) in expected { #expect(SearchFilter(uploaded: uploaded, length: length).params == params, Comment(rawValue: params)) }
        // Every combination stays a well-formed message limited to videos, and no two filters collide.
        var seenParams = Set<String>()
        for uploaded in SearchFilter.Uploaded.allCases {
            for length in SearchFilter.Length.allCases {
                let bytes = [UInt8](Data(base64Encoded: SearchFilter(uploaded: uploaded, length: length).params)!)
                #expect(bytes[0] == 0x12 && Int(bytes[1]) == bytes.count - 2)
                let fields = Dictionary(uniqueKeysWithValues: stride(from: 2, to: bytes.count, by: 2).map { (bytes[$0], bytes[$0 + 1]) })
                #expect(fields[0x10] == 1 && fields[0x08] == (uploaded == .any ? nil : uploaded.rawValue) && fields[0x18] == (length == .any ? nil : length.rawValue))
                #expect(seenParams.insert(SearchFilter(uploaded: uploaded, length: length).params).inserted)
            }
        }
        let response: [String: Any] = [
            "frameworkUpdates": ["entityBatchUpdate": ["mutations": [
                ["payload": ["commentEntityPayload": ["properties": ["commentId": "a", "content": ["content": "Nice"], "publishedTime": "2 days ago"], "author": ["displayName": "@x"], "toolbar": ["likeCountNotliked": "12", "replyCount": "3"]]]],
                ["payload": ["somethingElse": [:]]]
            ]]],
            "onResponseReceivedEndpoints": [["appendContinuationItemsAction": ["continuationItems": [["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "next"]]]]]]]]
        ]
        let page = Comments.page(response)
        #expect(page.comments.count == 1 && page.comments[0].text == "Nice" && page.comments[0].replies == "3" && page.next == "next")
        #expect(Comments.page([:]).comments.isEmpty && !Comments.page([:]).recognized && Comments.opening(inWatchNext: [:]) == .unavailable)
        let segments = [SponsorSegment.fixture("sponsor", 1, 2), .fixture("intro", 5, 6)]
        #expect(SponsorRanges.skipRanges(segments, duration: nil).count == 1)
        #expect(SponsorRanges.skipRanges(segments, duration: nil, categories: ["sponsor", "intro"]).count == 2)
    }

    /// Trimmed from real responses (2026-10-31) with the names and text replaced.
    @Test func realCommentShapes() {
        func watchNext(_ contents: [Any]) -> [String: Any] {
            ["contents": ["twoColumnWatchNextResults": ["results": ["results": ["contents": [
                ["videoPrimaryInfoRenderer": [:]],
                ["itemSectionRenderer": ["sectionIdentifier": "comment-item-section", "contents": contents]]
            ]]]]]]
        }
        #expect(Comments.opening(inWatchNext: watchNext([["continuationItemRenderer": ["trigger": "CONTINUATION_TRIGGER_ON_ITEM_SHOWN", "continuationEndpoint": ["continuationCommand": ["token": "open", "request": "CONTINUATION_REQUEST_TYPE_WATCH_NEXT"]]]]])) == .token("open"))
        #expect(Comments.opening(inWatchNext: watchNext([["messageRenderer": ["text": ["runs": [["text": "Comments are turned off. "], ["text": "Learn more"]]]]]])) == .turnedOff)

        let entity: (String, Int) -> [String: Any] = { id, level in
            ["payload": ["commentEntityPayload": [
                "key": id + "-key",
                "properties": ["commentId": id, "replyLevel": level, "publishedTime": "6 years ago (edited)", "content": ["content": "  First line\nSecond line \n"]],
                "author": ["displayName": "@someone", "isCreator": false, "avatarThumbnailUrl": "https://yt3.ggpht.com/a=s88-c-k-c0x00ffffff-no-rj"],
                "toolbar": ["likeCountNotliked": "428K", "likeCountLiked": "428K", "replyCount": "755", "replyCountA11y": "755 replies"]
            ]]]
        }
        let first: [String: Any] = [
            "onResponseReceivedEndpoints": [
                ["reloadContinuationItemsCommand": ["slot": "RELOAD_CONTINUATION_SLOT_HEADER", "continuationItems": [
                    ["commentsHeaderRenderer": ["countText": ["runs": [["text": "2,461,008"], ["text": " Comments"]]], "commentsCount": ["runs": [["text": "2.4M"]]],
                                                "sortMenu": ["sortFilterSubMenuRenderer": ["title": "Sort by", "subMenuItems": [
                                                    ["title": "Top", "selected": true, "subtitle": "Show featured comments", "serviceEndpoint": ["continuationCommand": ["token": "top", "request": "CONTINUATION_REQUEST_TYPE_WATCH_NEXT"]]],
                                                    ["title": "Newest", "selected": false, "serviceEndpoint": ["continuationCommand": ["token": "newest"]]]
                                                ]]]]]
                ]]],
                ["reloadContinuationItemsCommand": ["slot": "RELOAD_CONTINUATION_SLOT_BODY", "continuationItems": [
                    // A thread's own "view replies" continuation is nested, and must not be taken for the next page.
                    ["commentThreadRenderer": ["commentViewModel": ["commentViewModel": ["commentId": "one"]],
                                               "replies": ["commentRepliesRenderer": ["contents": [["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "replies"]]]]]]]]],
                    ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "page2"]]]]
                ]]]
            ],
            "frameworkUpdates": ["entityBatchUpdate": ["mutations": [
                entity("one", 0), ["payload": ["commentSurfaceEntityPayload": [:]]], entity("two", 0), entity("reply", 1), entity("one", 0)
            ]]]
        ]
        let page = Comments.page(first)
        #expect(page.recognized && page.next == "page2" && page.count == "2.4M" && page.comments.map(\.id) == ["one", "two"])
        #expect(page.sorts == [CommentSort(title: "Top", token: "top", selected: true), CommentSort(title: "Newest", token: "newest", selected: false)])
        // A menu with one usable order offers no choice; entries without a title or token are skipped.
        func menu(_ items: Any) -> [String: Any] {
            ["onResponseReceivedEndpoints": [["reloadContinuationItemsCommand": ["continuationItems": [["commentsHeaderRenderer": ["sortMenu": ["sortFilterSubMenuRenderer": ["subMenuItems": items]]]]]]]]]
        }
        let lone: [Any] = [["title": "Top", "serviceEndpoint": ["continuationCommand": ["token": "top"]]], ["title": "", "serviceEndpoint": ["continuationCommand": ["token": "x"]]],
                           ["title": "Newest"], ["title": "Old", "serviceEndpoint": ["continuationCommand": ["token": 3]]], "junk"]
        #expect(Comments.page(menu(lone)).sorts.isEmpty && Comments.page(menu("nope")).sorts.isEmpty)
        #expect(Comments.page(menu([["title": " Top ", "serviceEndpoint": ["continuationCommand": ["token": "a"]]], ["title": "Newest", "serviceEndpoint": ["continuationCommand": ["token": "b"]]]])).sorts.map(\.title) == ["Top", "Newest"])
        let comment = page.comments[0]
        #expect(comment.author == "@someone" && comment.age == "6 years ago (edited)" && comment.text == "First line\nSecond line")
        #expect(comment.likes == "428K" && comment.replies == "755" && comment.avatarURL?.host == "yt3.ggpht.com")

        #expect(!comment.pinned && !comment.hearted && !comment.byCreator)
        // The thread's replies continuation belongs to its comment, and only that one.
        #expect(comment.repliesToken == "replies" && page.comments[1].repliesToken == nil)
        #expect(comment.likesLabel == "428K likes" && comment.repliesLabel == "755 replies")
        checkReplies(entity)

        // A video with no comments yet: a header and nothing else is a real, empty page.
        let empty = Comments.page(["onResponseReceivedEndpoints": [["reloadContinuationItemsCommand": ["continuationItems": [["commentsHeaderRenderer": [:]]]]]]])
        #expect(empty.recognized && empty.comments.isEmpty && empty.next == nil)
        // Threads with no entities we can read: YouTube changed the layout, which must not look like "no comments".
        let changed = Comments.page(["onResponseReceivedEndpoints": [["appendContinuationItemsAction": ["continuationItems": [["commentThreadRenderer": [:]]]]]]])
        #expect(!changed.recognized)
    }

    /// A thread's replies page (2026-11-15): reply entities at level 1, bare `commentViewModel` items, and a "Show more replies"
    /// button whose command is the next page.
    private func checkReplies(_ entity: (String, Int) -> [String: Any]) {
        let more: [String: Any] = ["continuationItemRenderer": ["button": ["buttonRenderer": ["text": ["runs": [["text": "Show more replies"]]],
                                                                                             "command": ["continuationCommand": ["token": "more"]]]]]]
        func answer(_ mutations: [Any]) -> [String: Any] {
            ["onResponseReceivedEndpoints": [["appendContinuationItemsAction": ["continuationItems": [
                ["commentViewModel": ["commentId": "r1"]], ["commentViewModel": ["commentId": "r2"]], more]]]],
             "frameworkUpdates": ["entityBatchUpdate": ["mutations": mutations]]]
        }
        let page = Comments.page(answer([entity("r1", 1), entity("top", 0), entity("r2", 2)]), replies: true)
        #expect(page.recognized && page.comments.map(\.id) == ["r1", "r2"] && page.next == "more" && page.comments.allSatisfy { $0.repliesToken == nil })
        // Read as a section, the same answer has no top-level comments of its own but the one inlined; replies are never top level.
        #expect(Comments.page(answer([entity("r1", 1)])).comments.isEmpty)
        // Listed replies that can't be read: a changed layout, not an empty thread.
        #expect(!Comments.page(answer([]), replies: true).recognized)
        // The last page of replies has no button.
        let last = Comments.page(["onResponseReceivedEndpoints": [["appendContinuationItemsAction": ["continuationItems": [["commentViewModel": ["commentId": "r1"]]]]]],
                                  "frameworkUpdates": ["entityBatchUpdate": ["mutations": [entity("r1", 1)]]]], replies: true)
        #expect(last.comments.count == 1 && last.next == nil)
    }

    /// Pinned is on the thread ("Pinned by @creator", by comment ID); a heart is the toolbar state entity the comment names by key,
    /// or, failing that, the creator's picture in its toolbar. Shapes from real responses (2026-11-15).
    @Test func pinnedAndHearted() {
        func entity(_ id: String, state: String, toolbar: [String: Any] = [:], creator: Any = false) -> [String: Any] {
            ["payload": ["commentEntityPayload": ["properties": ["commentId": id, "replyLevel": 0, "content": ["content": "x"], "toolbarStateKey": state],
                                                  "author": ["displayName": "@a", "isCreator": creator], "toolbar": toolbar]]]
        }
        func toolbarState(_ key: String, _ heart: Any) -> [String: Any] {
            ["entityKey": key, "payload": ["engagementToolbarStateEntityPayload": ["key": key, "likeState": "TOOLBAR_LIKE_STATE_INDIFFERENT", "heartState": heart]]]
        }
        func thread(_ id: Any, pinned: Any?) -> [String: Any] {
            var view: [String: Any] = ["commentId": id, "commentKey": "k", "toolbarStateKey": "s"]
            view["pinnedText"] = pinned
            return ["commentThreadRenderer": ["commentViewModel": ["commentViewModel": view]]]
        }
        let response: [String: Any] = [
            "onResponseReceivedEndpoints": [["reloadContinuationItemsCommand": ["continuationItems": [
                thread("pin", pinned: "Pinned by @creator"), thread("heart", pinned: nil), thread("plain", pinned: ""), thread(7, pinned: "Pinned by @creator"),
                thread("picture", pinned: 3), ["commentThreadRenderer": "junk"]
            ] as [Any]]]],
            "frameworkUpdates": ["entityBatchUpdate": ["mutations": [
                entity("pin", state: "s1", creator: true), entity("heart", state: "s2"), entity("plain", state: "s3"),
                entity("picture", state: "missing", toolbar: ["creatorThumbnailUrl": "https://yt3.ggpht.com/c=s88"]),
                toolbarState("s1", "TOOLBAR_HEART_STATE_UNHEARTED"), toolbarState("s2", "TOOLBAR_HEART_STATE_HEARTED"), toolbarState("s3", 1),
                ["payload": ["engagementToolbarStateEntityPayload": ["heartState": "TOOLBAR_HEART_STATE_HEARTED"]]]
            ] as [Any]]]
        ]
        let page = Comments.page(response)
        #expect(page.recognized && page.comments.map(\.id) == ["pin", "heart", "plain", "picture"])
        #expect(page.comments.map(\.pinned) == [true, false, false, false])
        #expect(page.comments.map(\.hearted) == [false, true, false, true])
        #expect(page.comments.map(\.byCreator) == [true, false, false, false])
    }

    @Test func commentList() {
        func comment(_ id: String) -> VideoComment { VideoComment(id: id, author: "", avatarURL: nil, text: "x", age: "", likes: "", replies: "") }
        var list = CommentList()
        list.append(CommentPage(comments: [comment("a"), comment("b")], next: "t1", count: "2K"))
        list.append(CommentPage(comments: [comment("b"), comment("c")], next: "t2"))
        #expect(list.comments.map(\.id) == ["a", "b", "c"] && list.next == "t2" && list.count == "2K")
        // Nothing new ends paging, even with a token; so does a token pointing back at itself.
        var stale = list
        stale.append(CommentPage(comments: [comment("a")], next: "t3"))
        #expect(stale.next == nil && !stale.reachedLimit)
        list.append(CommentPage(comments: [comment("d")], next: "t2"))
        #expect(list.next == nil && list.comments.count == 4)
        // The end of a thread, and the bound.
        var ended = CommentList()
        ended.append(CommentPage(comments: [comment("a")], next: nil))
        #expect(ended.next == nil && !ended.reachedLimit)
        var long = CommentList()
        long.append(CommentPage(comments: (0..<(CommentList.limit - 1)).map { comment("\($0)") }, next: "more"))
        #expect(long.next == "more" && !long.reachedLimit)
        long.append(CommentPage(comments: (500..<520).map { comment("\($0)") }, next: "more2"))
        #expect(long.comments.count == CommentList.limit && long.next == nil && long.reachedLimit)
    }

    @Test func commentText() {
        func comment(_ text: String = "x", likes: String = "", replies: String = "") -> VideoComment {
            VideoComment(id: "a", author: "", avatarURL: nil, text: text, age: "", likes: likes, replies: replies)
        }
        #expect(comment(likes: "428K", replies: "755").engagement == "428K likes · 755 replies")
        #expect(comment(likes: "1", replies: "1").engagement == "1 like · 1 reply")
        #expect(comment(likes: "0", replies: "").engagement == "" && comment(likes: " ", replies: "").engagement == "" && comment(replies: "2").engagement == "2 replies")
        // Most rows skip measuring; anything that could reach the fold at the narrowest width gets measured.
        #expect(!comment("short").mayFold && !comment(String(repeating: "a", count: 120)).mayFold)
        #expect(comment(String(repeating: "a", count: 121)).mayFold)
        #expect(comment(String(repeating: "漢", count: 121)).mayFold)
        #expect(comment(Array(repeating: "line", count: 7).joined(separator: "\n")).mayFold)
        #expect(!comment(Array(repeating: "line", count: 6).joined(separator: "\n")).mayFold)
    }

    @Test func commentEdges() {
        func mutation(_ properties: [String: Any], author: Any = ["displayName": "@x"], toolbar: Any = [:] as [String: Any]) -> [String: Any] {
            ["payload": ["commentEntityPayload": ["properties": properties, "author": author, "toolbar": toolbar]]]
        }
        func response(_ mutations: Any, endpoints: Any = [] as [Any]) -> [String: Any] {
            ["frameworkUpdates": ["entityBatchUpdate": ["mutations": mutations]], "onResponseReceivedEndpoints": endpoints]
        }
        let good: [String: Any] = ["commentId": "a", "content": ["content": "Hello"]]
        // Repeats keep the first; an empty, missing or wrongly typed body or ID drops only that comment; optional fields default.
        let page = Comments.page(response([
            mutation(good), mutation(["commentId": "a", "content": ["content": "Again"]]),
            mutation(["commentId": "b", "content": ["content": ""]]), mutation(["commentId": "c"]), mutation(["content": ["content": "no id"]]),
            mutation(["commentId": 7, "content": ["content": "number id"]]), mutation(["commentId": "d", "content": ["content": 7]]),
            mutation(["commentId": "e", "content": ["content": "Bare"]], author: "not a dictionary", toolbar: ["replyCount": 3, "likeCountNotliked": NSNull()]),
            "not a dictionary", 7, NSNull()
        ] as [Any]))
        #expect(page.comments.map(\.id) == ["a", "e"] && page.comments[0].text == "Hello" && page.next == nil)
        #expect(page.comments[1].author == "" && page.comments[1].replies == "" && page.comments[1].likes == "" && page.comments[1].avatarURL == nil)
        // Containers of the wrong type are an empty page.
        #expect(Comments.page(response("nope")).comments.isEmpty && Comments.page(["frameworkUpdates": 3, "onResponseReceivedEndpoints": "x"]).next == nil)
        // The token is found through a button too, the last renderer wins within a list, and later endpoints win over earlier ones.
        func continuation(_ token: String) -> [String: Any] { ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": token]]]] }
        let viaButton: [String: Any] = ["continuationItemRenderer": ["button": ["buttonRenderer": ["command": ["continuationCommand": ["token": "button"]]]]]]
        #expect(Comments.page(response([] as [Any], endpoints: [["reloadContinuationItemsCommand": ["continuationItems": [viaButton]]]])).next == "button")
        #expect(Comments.page(response([] as [Any], endpoints: [["appendContinuationItemsAction": ["continuationItems": [continuation("first"), "x", continuation("last")] as [Any]]]])).next == "last")
        #expect(Comments.page(response([] as [Any], endpoints: [
            ["reloadContinuationItemsCommand": ["continuationItems": [continuation("header")]]],
            ["reloadContinuationItemsCommand": ["continuationItems": [["commentThreadRenderer": [:]], continuation("body")]]],
            ["somethingElse": [:]]])).next == "body")
        #expect(Comments.page(response([] as [Any], endpoints: [["appendContinuationItemsAction": ["continuationItems": [["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": 5]]]]]]]])).next == nil)
        // Only the comment section's token opens comments, not another section's.
        func watch(_ sections: [Any]) -> [String: Any] { ["contents": ["twoColumnWatchNextResults": ["results": ["results": ["contents": sections]]]]] }
        let section: [String: Any] = ["itemSectionRenderer": ["sectionIdentifier": "comment-item-section", "contents": [continuation("comments")]]]
        let other: [String: Any] = ["itemSectionRenderer": ["sectionIdentifier": "related", "contents": [continuation("wrong")]]]
        #expect(Comments.opening(inWatchNext: watch([other, "x", section])) == .token("comments"))
        #expect(Comments.opening(inWatchNext: watch([other])) == .unavailable)
        #expect(Comments.opening(inWatchNext: watch([["itemSectionRenderer": ["sectionIdentifier": "comment-item-section"]]])) == .unavailable, "Comments turned off")
    }
}
