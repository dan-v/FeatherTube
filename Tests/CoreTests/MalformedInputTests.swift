import Foundation
import Testing
import TubeCore

/// Deterministic random numbers, so a failure here reproduces on the next run.
private struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func below(_ limit: Int) -> Int { Int(next() % UInt64(limit)) }
}

@Suite struct MalformedInputTests {
    /// YouTube's responses are undocumented and change without notice, and helpers can return anything. All of these
    /// parsers take untrusted input: whatever arrives, the result is a value or a thrown error, never a trap.
    @Test func malformedInput() {
        var random = SplitMix(state: 0x5EED)
        let id = "dQw4w9WgXcQ"
        let lockup: [String: Any] = ["lockupViewModel": [
            "contentId": id, "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
            "contentImage": ["thumbnailViewModel": ["overlays": [["thumbnailBottomOverlayViewModel": ["badges": [["thumbnailBadgeViewModel": ["text": "20:33"]]]]]],
                                                    "image": ["sources": [["url": "https://i.ytimg.com/vi/x/hq720.jpg", "width": 720]]]]],
            "metadata": ["lockupMetadataViewModel": ["title": ["content": "A video"],
                                                     "metadata": ["contentMetadataViewModel": ["metadataRows": [["metadataParts": [["text": ["content": "Channel"]], ["text": ["content": "9.7M views"]], ["text": ["content": "9 years ago"]]]]]]]]]
        ]]
        let row: [String: Any] = ["videoRenderer": ["videoId": "jNQXAC9IVRw", "title": ["runs": [["text": "Row"]]], "lengthText": ["simpleText": "1:02"],
                                                    "ownerText": ["runs": [["text": "Owner", "navigationEndpoint": ["browseEndpoint": ["browseId": "UC0000000000000000000000"]]]]],
                                                    "publishedTimeText": ["simpleText": "2 days ago"], "thumbnail": ["thumbnails": [["url": "https://i.ytimg.com/a.jpg", "width": 640]]]]]
        let token: [String: Any] = ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "next"]]]]
        let browse: [String: Any] = ["header": ["pageHeaderRenderer": ["content": ["pageHeaderViewModel": [
                                        "banner": ["imageBannerViewModel": ["image": ["sources": [["url": "https://yt3.googleusercontent.com/b", "width": 1060, "height": 175]]]]],
                                        "metadata": ["contentMetadataViewModel": ["metadataRows": [["metadataParts": [["text": ["content": "@a"]]]]]]]]]]],
                                     "contents": ["twoColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["content": ["richGridRenderer": ["contents": [lockup, row, token]]]]]]]],
                                     "metadata": ["channelMetadataRenderer": ["title": "Channel", "avatar": ["thumbnails": [["url": "https://yt3.ggpht.com/a"]]]]]]
        #expect(BrowseFeed.parse(browse).videos.map(\.id) == [id] && SearchResults.parse(browse).videos.count == 2, "The fixture itself parses")

        // Nonsense in the positions the code does arithmetic on.
        func withBadge(_ text: Any) -> [String: Any] {
            ["contents": [["lockupViewModel": ["contentId": id, "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                "contentImage": ["thumbnailViewModel": ["overlays": [["thumbnailBottomOverlayViewModel": ["badges": [["thumbnailBadgeViewModel": ["text": text]]]]]]]],
                "metadata": ["lockupMetadataViewModel": ["title": ["content": "t"]]]]]]]
        }
        for badge: Any in ["9223372036854775807:00", "9223372036854775807:59:59", "1000001:00", "-1:00", "1:-1", ":", "::", "", "LIVE", "1:2:3:4", "٣:٣", 5, NSNull()] {
            #expect(BrowseFeed.parse(withBadge(badge)).videos.isEmpty, "\(badge)")
        }
        #expect(BrowseFeed.parse(withBadge("1000000:00")).videos.first?.duration == 60_000_000)
        let huge = ["videoRenderer": ["videoId": id, "title": ["simpleText": "t"], "lengthText": ["simpleText": "1:00"], "publishedTimeText": ["simpleText": "99999999999999999999999 years ago"]]]
        _ = SearchResults.parse(["contents": [huge]])

        // Every node of the fixture in turn replaced with each wrong shape, then random combinations.
        let wrong: [Any] = [NSNull(), 7, -1.5, true, "", "x", [] as [Any], [:] as [String: Any], [NSNull()], ["a": NSNull()]]
        func paths(_ value: Any, _ prefix: [AnyHashable] = []) -> [[AnyHashable]] {
            var found = [prefix]
            if let dictionary = value as? [String: Any] { for (key, child) in dictionary { found += paths(child, prefix + [key]) } }
            else if let array = value as? [Any] { for (index, child) in array.enumerated() { found += paths(child, prefix + [index]) } }
            return found
        }
        func replacing(_ value: Any, at path: ArraySlice<AnyHashable>, with replacement: Any) -> Any {
            guard let head = path.first else { return replacement }
            if var dictionary = value as? [String: Any], let key = head as? String, let child = dictionary[key] { dictionary[key] = replacing(child, at: path.dropFirst(), with: replacement); return dictionary }
            if var array = value as? [Any], let index = head as? Int, array.indices.contains(index) { array[index] = replacing(array[index], at: path.dropFirst(), with: replacement); return array }
            return value
        }
        func exercise(_ response: [String: Any]) {
            for video in BrowseFeed.parse(response).videos + SearchResults.parse(response).videos + ChannelPage.parse(response).videos + AccountList.parse(response).videos {
                #expect(video.id.count == 11 && (video.duration ?? 1) > 0 && !video.title.isEmpty)
            }
            _ = RelatedVideos.parse(response, excluding: id)
            _ = Comments.page(response); _ = Comments.opening(inWatchNext: response)
            if let header = ChannelHeader.parse(response) { #expect(header.banners.allSatisfy { $0.width > 0 && $0.height > 0 }) }
        }
        let every = paths(browse).sorted { "\($0)" < "\($1)" }
        for path in every { for shape in wrong { exercise(replacing(browse, at: path[...], with: shape) as? [String: Any] ?? [:])  } }
        for _ in 0..<500 {
            var response: Any = browse
            for _ in 0..<(1 + random.below(4)) { response = replacing(response, at: every[random.below(every.count)][...], with: wrong[random.below(wrong.count)]) }
            exercise(response as? [String: Any] ?? [:])
        }

        // Deep nesting and cycles of dictionaries don't exist in JSON, but depth does.
        var deep: Any = lockup
        for _ in 0..<400 { deep = ["x": deep] }
        #expect(BrowseFeed.parse(["contents": deep]).videos.count == 1)

        // The fragment index: every truncation and a few thousand byte corruptions of a valid file.
        func integer(_ value: UInt64, _ count: Int) -> Data { Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
        func box(_ kind: String, _ payload: Data) -> Data { integer(UInt64(payload.count + 8), 4) + Data(kind.utf8) + payload }
        var sidx = Data()
        for (value, bytes) in [(UInt64(0), 4), (1, 4), (1000, 4), (0, 4), (0, 4), (0, 2), (3, 2)] as [(UInt64, Int)] { sidx += integer(value, bytes) }
        for size in [100, 200, 300] as [UInt64] { sidx += integer(size, 4) + integer(2000, 4) + integer(0x90000000, 4) }
        let file = box("ftyp", Data("dash".utf8) + integer(0, 4)) + box("moov", box("mvex", Data())) + box("sidx", sidx)
        let parsed = try! FragmentIndex.parse(file)
        #expect(parsed.segments.count == 3 && parsed.duration == 6)
        for length in 0..<file.count {
            do { _ = try FragmentIndex.parse(file.prefix(length)); Issue.record("A truncated index parsed at \(length)"); return }
            catch FragmentIndex.Failure.incomplete {} catch FragmentIndex.Failure.unsupported {} catch { Issue.record("\(error)"); return }
        }
        for _ in 0..<5000 {
            var bytes = [UInt8](file)
            for _ in 0..<(1 + random.below(3)) { bytes[random.below(bytes.count)] = random.below(2) == 0 ? UInt8(truncatingIfNeeded: random.next()) : 0xFF }
            if let index = try? FragmentIndex.parse(Data(bytes)) {
                #expect(index.segments.allSatisfy { $0.duration > 0 && $0.length > 0 } && index.peakBitRate.isFinite && index.duration.isFinite)
            }
        }
        for _ in 0..<2000 {
            _ = try? FragmentIndex.parse(Data((0..<random.below(256)).map { _ in UInt8(truncatingIfNeeded: random.next()) }))
        }

        // Captions: timing edge cases and garbage.
        #expect(WebVTT.parse("WEBVTT\n\n00:00:01.000 --> inf:00\nForever\n\nnan:00 --> 00:05\nNaN\n\n00:05 --> 00:01\nBackwards\n\n00:01 --> 00:01.01\nToo short\n\n00:01 --> 00:02\n\n").isEmpty)
        #expect(WebVTT.parse("00:01 --> 00:02 align:start\n&amp;lt;b&amp;gt; &lt;i&gt; a&amp;b &quot;q&quot;\n").first?.text == "&lt;b&gt; <i> a&b \"q\"", "Entities decode exactly once")
        #expect(WebVTT.parse("\u{FEFF}WEBVTT\r\n\r\n00:00:01,500 --> 00:00:02,500\r\n<c.x>Hi</c><00:00:02.000> there\r\n").first == CaptionCue(start: 1.5, end: 2.5, text: "Hi there"))
        #expect(WebVTT.active(in: [], at: 1) == nil && WebVTT.active(in: [CaptionCue(start: 0, end: 5, text: "a")], at: .nan) == nil)
        let pieces = ["-->", "00:", "1", ":", ".", "\n", "\n\n", " ", "<", ">", "&amp;", "WEBVTT", "é", "\r\n", "-", "e9", "\u{0}"]
        for _ in 0..<1000 {
            let cues = WebVTT.parse((0..<random.below(40)).map { _ in pieces[random.below(pieces.count)] }.joined())
            #expect(cues.allSatisfy { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start })
            #expect(zip(cues, cues.dropFirst()).allSatisfy { $0.start <= $1.start })
        }

        // Page configuration JSON: unterminated, unbalanced and escaped.
        #expect(PageJSON.objects(in: "ytcfg.set({\"a\":\"}\"});ytcfg.set({\"b\":{\"c\":1}});ytcfg.set({bad});ytcfg.set({\"d\":", after: "ytcfg.set(").map(\.count) == [1, 1])
        #expect(PageJSON.objects(in: "", after: "x").isEmpty && PageJSON.objects(in: "x", after: "x").isEmpty && PageJSON.objects(in: "x}{", after: "x").isEmpty)

        // Cookies: only well-formed, unexpired youtube.com rows, with nothing that could split a header.
        let jar = ["# comment", "", "#HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t0\tA\t1", ".youtube.com\tTRUE\t/\tTRUE\t99\tExpired\t1", ".youtube.com\tTRUE\t/\tTRUE\t0\tBad=Name\t1", ".youtube.com\tTRUE\t/\tTRUE\t0\tSemi\ta;b", ".youtube.com\tTRUE\t/x\tTRUE\t0\tPath\t1", ".evil.com\tTRUE\t/\tTRUE\t0\tOther\t1", "notyoutube.com\tTRUE\t/\tTRUE\t0\tOther\t1", "too\tfew", ".youtube.com\tTRUE\t/\tTRUE\tsoon\tBadExpiry\t1"].joined(separator: "\n")
        #expect(YouTubeCookie.parse(Data(jar.utf8), now: 100).map(\.name) == ["A"])
        #expect(YouTubeCookie.parse(Data([0xFF, 0xFE])).isEmpty)

        // Links, start times and the small display helpers.
        for text in ["t=inf", "t=nan", "t=-5", "t=1e400", "t=1h2", "t=hms", "t=", "t=99999999999999999999h"] {
            let start = VideoLink.startTime("https://youtu.be/\(id)?\(text)")
            #expect(start == nil || (start!.isFinite && start! > 0), Comment(rawValue: text))
        }
        for text in ["", " ", "javascript:alert(1)", "https://evil.invalid/watch?v=\(id)", "https://youtube.com.evil.invalid/watch?v=\(id)", "https://www.youtube.com/shorts/\(id)", "https://www.youtube.com/watch", "https://www.youtube.com/watch?v=short", "file:///etc/passwd"] {
            #expect(VideoLink.canonicalURL(text) == nil, Comment(rawValue: text))
        }
        for seconds in [Double.nan, .infinity, -.infinity, 1e300, -1e300] { _ = WatchTime.label(seconds) }
        let board = Storyboard(sheets: [.init(url: URL(string: "https://i.ytimg.com/a.jpg")!, duration: 10)], columns: 5, rows: 5, fps: 1e300)!
        #expect(board.tile(at: 1e300)?.column == 4 && board.tile(at: -1e300)?.column == 0 && board.tile(at: .nan) == nil)
        #expect(Heatmap([.init(start: .nan, end: 1, value: 1), .init(start: 0, end: 1, value: .infinity)], duration: nil) == nil)
        #expect(VideoChapters([(.nan, "a"), (-1, "b"), (1, " "), (5, "c")], duration: 3).isEmpty)
    }
}
