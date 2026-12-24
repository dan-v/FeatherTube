import Foundation
import Testing
import TubeCore

@Suite struct ChannelHeaderTests {
    @Test func channelHeader() {
        // The chips' tokens on 3Blue1Brown's Videos tab, with the reload target the page gave them (padding sent percent-encoded).
        let target = UUID(uuidString: "6cc4b73f-0000-2618-a4db-582429bbc290")!
        let shared = "4qmFsgJkEhhVQ1lPX2phYl9lc3VGUlY0YjE3QUp0QXcaSDhnWXVHaXg2S2tJb0NpUTJZMk0wWWpjelppMHdNREF3TFRJMk1UZ3RZVFJrWWkwMU9ESTBNamxpWW1NeU9UQVlC"
        let web: [ChannelSort: String] = [.latest: shared + "QSUzRCUzRA==", .popular: "4qmFsgJkEhhVQ1lPX2phYl9lc3VGUlY0YjE3QUp0QXcaSDhnWXVHaXg2S2tJb0NpUTJZMk0wWWpjelppMHdNREF3TFRJMk1UZ3RZVFJrWWkwMU9ESTBNamxpWW1NeU9UQVlBZyUzRCUzRA==",
                                          .oldest: shared + "USUzRCUzRA=="]
        for sort in ChannelSort.allCases {
            #expect(ChannelSort.continuation(channelID: "UCYO_jab_esuFRV4b17AJtAw", sort: sort, target: target) == web[sort],
                         "The \(sort.title) chip's continuation matches the one the web page sends")
        }
        #expect(ChannelSort.allCases.map(\.title) == ["Latest", "Popular", "Oldest"])

        // A page header as the Videos tab sends it, trimmed to what's read.
        func source(_ url: String, _ width: Int, _ height: Int) -> [String: Any] { ["url": url, "width": width, "height": height] }
        func header(banner: [[String: Any]]?, rows: [[String]]) -> [String: Any] {
            var model: [String: Any] = [
                "image": ["decoratedAvatarViewModel": ["avatar": ["avatarViewModel": ["image": ["sources": [
                    source("https://yt3.googleusercontent.com/a=s160-c-k", 160, 160), source("https://yt3.googleusercontent.com/a=s72-c-k", 72, 72)]]]]]],
                "metadata": ["contentMetadataViewModel": ["metadataRows": rows.map { ["metadataParts": $0.map { ["text": ["content": $0]] }] }]],
            ]
            if let banner { model["banner"] = ["imageBannerViewModel": ["image": ["sources": banner]]] }
            return ["header": ["pageHeaderRenderer": ["content": ["pageHeaderViewModel": model]]]]
        }
        let banners = [source("https://yt3.googleusercontent.com/b=w2560", 2560, 424), source("https://yt3.googleusercontent.com/b=w1060", 1060, 175),
                       source("https://yt3.googleusercontent.com/b=w1707", 1707, 283), source("https://evil.example/b=w4000", 4000, 662)]
        guard let full = ChannelHeader.parse(header(banner: banners,
                                                    rows: [["@3blue1brown"], ["8.76M subscribers", "247 videos"]])) else { Issue.record("The header reads"); return }
        #expect(full.banners.map(\.width) == [1060, 1707, 2560], "Banners from YouTube's image host only, narrowest first")
        #expect(full.banner(forPixels: 1200)?.width == 1707 && full.banner(forPixels: 900)?.width == 1060 && full.banner(forPixels: 5000)?.width == 2560,
                     "The narrowest banner wide enough, else the widest")
        #expect(abs((full.bannerAspect ?? 0) - 2560.0 / 424) < 0.001)
        #expect(full.avatar?.absoluteString == "https://yt3.googleusercontent.com/a=s160-c-k", "The largest avatar")
        #expect(full.handle == "@3blue1brown" && full.subscribers == "8.76M subscribers" && full.videos == "247 videos")
        #expect(full.facts == ["@3blue1brown", "8.76M subscribers", "247 videos"])

        // No banner, counts in another row order: nothing invented.
        guard let plain = ChannelHeader.parse(header(banner: nil, rows: [["1 video", "1 subscriber"], ["@ladybird"]])) else {
            Issue.record("A header without a banner reads")
            return
        }
        #expect(plain.banners.isEmpty && plain.banner(forPixels: 1000) == nil && plain.bannerAspect == nil)
        #expect(plain.facts == ["@ladybird", "1 subscriber", "1 video"])
        #expect(ChannelHeader.parse(["contents": [:]]) == nil)

        // Saved with a channel page and read back.
        let saved = try! JSONDecoder().decode(ChannelHeader.self, from: JSONEncoder().encode(full))
        #expect(saved == full)
    }
}
