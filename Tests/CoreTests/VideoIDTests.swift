import Foundation
import Testing
@testable import TubeCore

/// The byte scan against the regular expression it replaced.
@Suite struct VideoIDTests {
    func byExpression(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil }

    @Test func everyByteInEveryKindOfPlace() {
        for scalar in (0..<0x250).compactMap(Unicode.Scalar.init) {
            for id in ["\(scalar)bcdefghijk", "abcde\(scalar)ghijk", "abcdefghij\(scalar)"] {
                #expect(VideoLink.validID(id) == byExpression(id), "U+\(String(scalar.value, radix: 16))")
            }
        }
    }

    @Test(arguments: ["", "abcdefghij", "abcdefghijk", "abcdefghijkl", "-_-_-_-_-_-", " abcdefghijk", "abcdefghijk ", "\nabcdefghijk", "abcdefghijk\n", "abcdefghij\n", "éabcdefghi",
                      "a\u{301}bcdefghijk", "abcdefghij\u{301}", "ａｂｃｄｅｆｇｈｉｊｋ", "👨‍👩‍👧", "abcde\r\nfghi", "dQw4w9WgXcQ"])
    func lengthsAndOddText(_ id: String) { #expect(VideoLink.validID(id) == byExpression(id)) }

    @Test func madeUpOnes() {
        var random = SystemRandomNumberGenerator()
        let characters = Array("abcXYZ019_-_- .é/")
        for _ in 0..<3_000 {
            let id = String((0..<Int.random(in: 9...13, using: &random)).map { _ in characters.randomElement(using: &random)! })
            #expect(VideoLink.validID(id) == byExpression(id), "\(id)")
        }
    }

    @Test(arguments: [(nil, nil, true), (600, 1_700_000_000, true), (.nan, nil, false), (nil, .infinity, false), (1e300, nil, false), (nil, -1e11, false), (3e7, 0, true)]
          as [(Double?, Double?, Bool)])
    func lengthAndDate(_ duration: Double?, _ timestamp: Double?, _ plausible: Bool) {
        #expect(FeedVideo.sample(1, duration: duration, timestamp: timestamp).isPlausible == plausible)
    }
}
