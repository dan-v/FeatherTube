import Foundation
import Testing
import TubeCore

@Suite struct DescriptionTests {
    @Test func descriptionText() {
        func kinds(_ text: String, _ duration: Double? = nil) -> [String] {
            LinkedText.tokens(text, duration: duration).map { token in
                let part = (text as NSString).substring(with: NSRange(location: token.range.lowerBound, length: token.range.count))
                switch token.kind {
                case .link: return "link " + part
                case .timestamp(let seconds): return "time \(Int(seconds))"
                case .hashtag: return "tag " + part
                }
            }
        }
        #expect(kinds("00:00 Intro\n01:23 Setup\n1:02:03 Outro") == ["time 0", "time 83", "time 3723"])
        #expect(kinds("01:02:03") == ["time 3723"], "two-digit hours")
        #expect(kinds("Gear: https://example.com/kit?t=1:23 #music #1 #über") == ["link https://example.com/kit?t=1:23", "tag #music", "tag #über"],
                     "a time inside a link is the link's; a tag needs a letter")
        #expect(kinds("https://example.com/page#section and a&#39;b") == ["link https://example.com/page#section"], "fragments and entities aren't tags")
        #expect(kinds("word#tag") == [], "a tag starts a word")
        #expect(kinds("10:00 and 2:00", 300) == ["time 120"], "past the end isn't a timestamp")
        #expect(kinds("75:30 the Q&A, 120:05 the end", 8000) == ["time 4530", "time 7205"], "minutes past an hour, written as minutes")
        #expect(kinds("٣:٤٥ and 3:45") == ["time 225"], "only ASCII digits: others read as 0")
        #expect(kinds("score 1234:56") == [], "four digits of minutes is neither form")
        #expect(kinds("").isEmpty)

        let styled = LinkedText.attributed("#tag at 0:05", duration: nil, hashtag: AttributeContainer().link(URL(string: "https://x")!))
        #expect(styled.runs.compactMap { $0.link?.absoluteString } == ["https://x", "feathertube-seek:5"], "hashtag attributes land on the tag only")
        #expect(LinkedText.attributed("#tag", duration: nil).runs.allSatisfy { $0.link == nil }, "tags aren't links by default")

        func goes(_ text: String) -> LinkedText.Destination { LinkedText.destination(of: URL(string: text)!) }
        #expect(goes("feathertube-seek:83") == .seek(83))
        #expect(goes("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42") == .video("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42"))
        #expect(goes("https://youtu.be/dQw4w9WgXcQ") == .video("https://youtu.be/dQw4w9WgXcQ"))
        #expect(goes("https://www.youtube.com/playlist?list=PL1234abcd") == .playlist("PL1234abcd"))
        #expect(goes("https://www.youtube.com/channel/UCabcdefghijklmnopqrstuv") == .channel("UCabcdefghijklmnopqrstuv"))
        #expect(goes("https://www.youtube.com/@handle") == .browser, "a handle needs a lookup: YouTube shows it")
        #expect(goes("https://www.youtube.com/shorts/dQw4w9WgXcQ") == .browser)
        #expect(goes("https://example.com/") == .browser)
    }
}
