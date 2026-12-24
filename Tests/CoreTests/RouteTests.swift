import Foundation
import Testing
import TubeCore

@Suite struct RouteTests {
    @Test func routes() {
        let channel = "UC" + String(repeating: "a", count: 22)

        // A page's key names it, and so does its text.
        let named: [(String, Route)] = [
            ("latest", .latest), ("home", .home), ("watchLater", .watchLater), ("history", .history),
            ("channels", .channels), ("search", .search()), ("playlist:PLabc_-1", .playlist("PLabc_-1")),
            (channel, .channel(channel))
        ]
        for (key, route) in named {
            #expect(Route(pageKey: key) == route && route.pageKey == key, "page key \(key)")
            #expect(Route(key) == route, "a page key is a route: \(key)")
        }
        #expect(Route.named.last == .channels)

        // Details round-trip through the text form.
        let detailed: [(Route, String)] = [
            (.channel(channel), "channel:\(channel)"),
            (.channel(channel, tab: .live), "channel:\(channel)?tab=live"),
            (.channel(channel, tab: .about), "channel:\(channel)?tab=about"),
            (.search(query: "lofi beats & more"), "search?q=lofi%20beats%20%26%20more"),
            (.search(query: "news", filter: SearchFilter(uploaded: .week, length: .long)), "search?q=news&uploaded=week&length=long"),
            (.search(filter: SearchFilter(length: .short)), "search?length=short"),
            (.watch("dQw4w9WgXcQ"), "watch:dQw4w9WgXcQ"),
            (.watch("dQw4w9WgXcQ", time: 42), "watch:dQw4w9WgXcQ?t=42"),
            (.watch("dQw4w9WgXcQ", time: 42.5), "watch:dQw4w9WgXcQ?t=42.5")
        ]
        for (route, text) in detailed {
            #expect(route.description == text, "text of \(route): \(route.description)")
            #expect(Route(text) == route, "reads back: \(text)")
        }
        #expect(Route("channel:\(channel)?tab=videos") == .channel(channel), "Videos is the channel's own tab")
        for bad in ["", "inbox", "playlists", "Channels", "UCshort", "latest?x=1", "channel:\(channel)?tab=shorts", "channel:nope", "playlist:", "playlist:a/b",
                    "watch:short", "watch:dQw4w9WgXcQ/x", "search?uploaded=never"] {
            #expect(Route(bad) == nil, "rejects \(bad)")
        }

        // The page form drops details; history and the selection compare pages.
        #expect(Route.channel(channel, tab: .live).page == .channel(channel) && Route.search(query: "x").page == .search())
        #expect(Route.latest.page == .latest && Route.watch("dQw4w9WgXcQ", time: 3).page == .watch("dQw4w9WgXcQ", time: 3))
        #expect(Route.channel(channel, tab: .live).pageKey == channel && Route.search(query: "x").pageKey == "search")

        // YouTube links.
        let links: [(String, Route?)] = [
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", .watch("dQw4w9WgXcQ")),
            ("https://youtu.be/dQw4w9WgXcQ?t=1m2s", .watch("dQw4w9WgXcQ", time: 62)),
            ("https://m.youtube.com/watch?v=dQw4w9WgXcQ&t=42&list=PLx", .watch("dQw4w9WgXcQ", time: 42)),
            ("https://www.youtube.com/live/dQw4w9WgXcQ", .watch("dQw4w9WgXcQ")),
            ("https://www.youtube.com/playlist?list=PLabc", .playlist("PLabc")),
            ("https://www.youtube.com/playlist?list=PL%2Fx", nil),
            ("https://www.youtube.com/channel/\(channel)", .channel(channel)),
            ("https://www.youtube.com/channel/\(channel)/videos", .channel(channel)),
            ("https://www.youtube.com/channel/\(channel)/streams", .channel(channel, tab: .live)),
            ("https://www.youtube.com/channel/\(channel)/playlists", .channel(channel, tab: .playlists)),
            ("https://www.youtube.com/channel/\(channel)/about", .channel(channel, tab: .about)),
            ("https://www.youtube.com/channel/UCnope", nil),
            ("https://www.youtube.com/results?search_query=swift+concurrency", .search(query: "swift concurrency")),
            ("https://www.youtube.com/results?search_query=", nil),
            ("https://www.youtube.com/results?search_query=c%2B%2B+tips", .search(query: "c++ tips")),
            ("https://www.youtube.com/@apple", .search(query: "@apple")),
            ("https://www.youtube.com/shorts/dQw4w9WgXcQ", nil),
            // Embeds that aren't a video, though their names are 11 characters; the other embed and old forms.
            ("https://www.youtube.com/embed/videoseries?list=PLabc", .playlist("PLabc")),
            ("https://www.youtube.com/embed/live_stream?channel=\(channel)", nil),
            ("https://www.youtube.com/embed/dQw4w9WgXcQ?start=30", .watch("dQw4w9WgXcQ", time: 30)),
            ("https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ", .watch("dQw4w9WgXcQ")),
            ("https://www.youtube-nocookie.com/watch?v=dQw4w9WgXcQ", nil),
            ("https://www.youtube.com/v/dQw4w9WgXcQ", .watch("dQw4w9WgXcQ")),
            ("https://www.youtube.com/watch?list=PLabc", .playlist("PLabc")),
            ("https://www.youtube.com/watch?v=nope", nil),
            ("https://music.youtube.com/watch?v=dQw4w9WgXcQ", .watch("dQw4w9WgXcQ")),
            ("HTTPS://WWW.YOUTUBE.COM/watch?v=dQw4w9WgXcQ#t=1m30", .watch("dQw4w9WgXcQ", time: 90)),
            ("https://www.youtube.com/attribution_link?a=x&u=%2Fwatch%3Fv%3DdQw4w9WgXcQ%26t%3D9", .watch("dQw4w9WgXcQ", time: 9)),
            ("https://www.youtube.com/attribution_link?u=%2F%2Fevil.invalid%2Fwatch%3Fv%3DdQw4w9WgXcQ", nil),
            ("https://www.youtube.com/c/veritasium", .search(query: "veritasium")),
            ("https://www.youtube.com/user/someone/videos", .search(query: "someone")),
            ("https://www.youtube.com/@apple/videos", .search(query: "@apple")),
            ("https://example.com/watch?v=dQw4w9WgXcQ", nil),
            ("youtube.com/watch?v=dQw4w9WgXcQ", .watch("dQw4w9WgXcQ")),   // typed without its scheme, as an address bar takes it
            ("example.com/watch?v=dQw4w9WgXcQ", nil),
            ("cats", nil)
        ]
        for (link, route) in links { #expect(Route(youTubeLink: link) == route, "link \(link): \(String(describing: Route(youTubeLink: link)))") }

        // The app's own scheme, and web links handed to the app.
        let deep: [(String, Route?)] = [
            ("feathertube://?v=dQw4w9WgXcQ&t=42", .watch("dQw4w9WgXcQ", time: 42)),
            ("feathertube://open?url=https%3A%2F%2Fyoutu.be%2FdQw4w9WgXcQ%3Ft%3D5", .watch("dQw4w9WgXcQ", time: 5)),
            ("feathertube://open?url=https%3A%2F%2Fwww.youtube.com%2Fplaylist%3Flist%3DPLabc", .playlist("PLabc")),
            // Not percent-encoded: the nested link's `&t=` arrives as the outer link's.
            ("feathertube://open?url=https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42", .watch("dQw4w9WgXcQ", time: 42)),
            ("feathertube://watch?v=00000000001&t=42", .watch("00000000001", time: 42)),
            ("feathertube://open?url=https%3A%2F%2Fevil.invalid", nil), ("file:///etc/passwd", nil),
            ("feathertube://?v=short", nil),
            ("feathertube://", nil),
            ("feathertube://discover", nil),   // a page is chosen in the window, never from outside
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=7", .watch("dQw4w9WgXcQ", time: 7))
        ]
        for (link, route) in deep { #expect(Route(deepLink: URL(string: link)!) == route, "deep link \(link)") }

        // What the player opens: the same video and start time the link asked for.
        let watched = Route(youTubeLink: "https://youtu.be/dQw4w9WgXcQ?t=1h2m3s")!.watchURL!.absoluteString
        #expect(watched == "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=3723" && VideoLink.startTime(watched) == 3723
                      && VideoLink.canonicalURL(watched)?.absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        #expect(Route.watch("dQw4w9WgXcQ").watchURL?.absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ" && Route.latest.watchURL == nil)
    }
}
