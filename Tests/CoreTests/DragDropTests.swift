import Foundation
import Testing
import TubeCore

@Suite struct DragDropTests {
    /// What a drop from outside names.
    @Test func dragAndDrop() {
        // Links with no space before them: Markdown's [title](link), a CSV row's Title,link.
        #expect(DroppedLinks.videoIDs(urls: [], text: "- [A talk](https://youtu.be/dQw4w9WgXcQ)\nTitle,https://www.youtube.com/watch?v=8jPQjjsBbIc,notes")
                     == ["dQw4w9WgXcQ", "8jPQjjsBbIc"], "links inside Markdown and CSV")
        let id = "dQw4w9WgXcQ", other = "jNQXAC9IVRw"
        let channel = "UC" + String(repeating: "a", count: 22)
        func numbered(_ n: Int) -> String { String(format: "v%010d", n) }

        // Links: URLs first, then links in text with a sentence's punctuation around them, once each; nothing that isn't YouTube.
        let urls = [URL(string: "https://www.youtube.com/watch?v=\(id)&t=42")!, URL(fileURLWithPath: "/tmp/x.csv"), URL(string: "https://example.com/watch?v=\(other)")!]
        let text = "Watch this (https://youtu.be/\(other)). And <https://www.youtube.com/watch?v=\(id)&t=42>, then https://www.youtube.com/channel/\(channel)/videos, “https://www.youtube.com/playlist?list=PLabc_-1”; not https://www.youtube.com/shorts/\(other) or youtube.com/watch?v=\(other)."
        let routes = DroppedLinks.routes(urls: urls, text: text)
        #expect(routes == [.watch(id, time: 42), .watch(other), .channel(channel), .playlist("PLabc_-1")], "dropped routes \(routes)")
        #expect(DroppedLinks.videoIDs(urls: urls, text: text) == [id, other])
        #expect(DroppedLinks.routes(urls: [URL(string: "feathertube://watch?v=\(other)&t=90")!]) == [.watch(other, time: 90)], "the app's own scheme")
        // Services: the first YouTube link in a selection, a URL or one inside a sentence; nothing for text without one.
        #expect(DroppedLinks.firstLink(urls: [], text: "Watch this (https://youtu.be/\(other)) later.")?.absoluteString == "https://youtu.be/\(other)")
        #expect(DroppedLinks.firstLink(urls: [URL(string: "https://example.com")!, URL(string: "https://www.youtube.com/watch?v=\(other)")!], text: nil)?.host == "www.youtube.com")
        #expect(DroppedLinks.firstLink(urls: [], text: "no links here, just words") == nil)
        #expect(DroppedLinks.routes(urls: [], text: "no links at all, just words").isEmpty)
        #expect(DroppedLinks.routes(urls: [], text: (0..<40).map { _ in "https://youtu.be/\(id)" }.joined(separator: " ")).count == 1, "repeats count once")
        let many = (0..<30).map { "https://youtu.be/\(numbered($0))" }.joined(separator: "\n")
        #expect(DroppedLinks.routes(urls: [], text: many).count == 20 && DroppedLinks.routes(urls: [], text: many, limit: 5).count == 5, "at most the limit")
    }
}
