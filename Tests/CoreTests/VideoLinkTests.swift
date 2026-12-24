import Foundation
import Testing
import TubeCore

@Suite struct VideoLinkTests {
    @Test func identifiers() {
        #expect(VideoLink.videoID(in: URL(string: "https://www.youtube.com/watch?t=9&v=dQw4w9WgXcQ")!) == "dQw4w9WgXcQ")
        #expect(VideoLink.videoID(in: URL(string: "https://www.youtube.com/feed/history")!) == nil)
        #expect(Channel.isValidID("UC_x5XG1OV2P6uZZ5FSM9Ttw"))
        for bad in ["", "@handle", "UC_x5XG1OV2P6uZZ5FSM9Tt", "XX_x5XG1OV2P6uZZ5FSM9Ttw"] {
            #expect(!Channel.isValidID(bad), Comment(rawValue: bad))
        }
    }

    @Test func supportedLinksNormalizeAndDiscardTracking() {
        for input in ["dQw4w9WgXcQ", " https://youtu.be/dQw4w9WgXcQ?t=30 \n",
                      "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=foo",
                      "https://m.youtube.com/embed/dQw4w9WgXcQ",
                      "https://youtube.com/live/dQw4w9WgXcQ"] {
            #expect(VideoLink.canonicalURL(input)?.absoluteString ==
                           "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        }
    }
    @Test func startTimes() {
        let cases: [(String, Double?)] = [("https://youtu.be/dQw4w9WgXcQ?t=42", 42), ("https://youtu.be/dQw4w9WgXcQ?t=42s", 42),
                                          ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=1m30s", 90), ("https://youtu.be/dQw4w9WgXcQ?t=1h2m3s", 3723),
                                          ("https://www.youtube.com/watch?v=dQw4w9WgXcQ#t=75", 75), ("https://youtube.com/embed/dQw4w9WgXcQ?start=10", 10),
                                          ("https://youtu.be/dQw4w9WgXcQ", nil), ("https://youtu.be/dQw4w9WgXcQ?t=0", nil),
                                          ("https://youtu.be/dQw4w9WgXcQ?t=abc", nil), ("https://youtu.be/dQw4w9WgXcQ?t=1x2", nil), ("dQw4w9WgXcQ", nil)]
        for (input, expected) in cases { #expect(VideoLink.startTime(input) == expected, Comment(rawValue: input)) }
    }
    @Test func rejectsOtherHostsAndMalformedInputs() {
        for input in ["https://youtube.com.evil.com/watch?v=dQw4w9WgXcQ",
                      "file:///tmp/video.mp4", "--exec=oops", "https://youtube.com/watch?v=short",
                      "https://youtube.com/shorts/dQw4w9WgXcQ",
                      "https://example.com/dQw4w9WgXcQ", "https://youtube.com/playlist?list=foo"] {
            #expect(VideoLink.canonicalURL(input) == nil, Comment(rawValue: input))
        }
    }
}
