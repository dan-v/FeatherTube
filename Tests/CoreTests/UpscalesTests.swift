import Foundation
import Testing
import TubeCore

@Suite struct UpscalesTests {
    struct Copy: Equatable { let size: Int, upscaled: Bool }
    func kept(_ original: [Int], _ upscaled: [Int], wanted: Int) -> [Int] {
        Upscales.dropped(from: original.map { Copy(size: $0, upscaled: false) } + upscaled.map { Copy(size: $0, upscaled: true) },
                         wanted: wanted, size: \.size, upscaled: \.upscaled).filter(\.upscaled).map(\.size)
    }
    @Test func onlySizesTheOriginalHasNotGot() {
        #expect(kept([240, 360, 480], [720, 1080], wanted: 1080) == [720, 1080])
        #expect(kept([240, 360, 480], [480, 1080], wanted: 1080) == [1080], "480 exists")
        #expect(kept([480, 1080], [1080, 2160], wanted: 1080) == [])
        #expect(kept([1440], [1080], wanted: 1080) == [], "a larger original will do")
        #expect(kept([], [1080], wanted: 1080) == [1080], "nothing else to play")
    }

    /// The recorded answer with a Super Resolution copy: AV1, so it won over an H.264 original of its own size.
    @Test func thePlayedFormatIsTheOriginal() throws {
        func choice(sizes: [Int: (Int, Int)], height: Int) throws -> String? {
            var root = try #require(JSONSerialization.jsonObject(with: Data(innerTubePlayerFixture.utf8)) as? [String: Any])
            var streaming = root["streamingData"] as! [String: Any]
            streaming["adaptiveFormats"] = (streaming["adaptiveFormats"] as! [[String: Any]]).map { format in
                var format = format
                let itag = format["itag"] as! Int
                if let size = sizes[itag] { format["width"] = size.0; format["height"] = size.1; format["qualityLabel"] = "\(size.1)p" }
                if itag == 398 { format["url"] = (format["url"] as! String) + "&xtags=sr%3D1" }
                return format
            }
            root["streamingData"] = streaming
            guard case .video(let video) = InnerTubePlayer.parse(try JSONSerialization.data(withJSONObject: root), videoID: "8jPQjjsBbIc") else { return nil }
            return InnerTubePlayer.choose(from: video.formats, height: height, av1: true, lowPower: false, audioLanguage: nil)?.video.formatID
        }
        #expect(try choice(sizes: [:], height: 1080) == "136", "both are 720p")
        #expect(try choice(sizes: [398: (1920, 1080)], height: 720) == "136")
        #expect(try choice(sizes: [398: (1920, 1080)], height: 1080) == "398-sr", "the original stops at 720p")
    }

    @Test func theLadderHasNoUpscaledRungsUnderAnOriginal() throws {
        func rungs(_ note: String) throws -> [String?] {
            let formats = [("top", 1920, 1080, ""), ("sr", 1280, 720, note), ("low", 854, 480, "")].map { id, width, height, note in
                ["url": "https://a.invalid/\(id)", "ext": "mp4", "protocol": "https", "vcodec": "av01.0.08M.08", "acodec": "none", "fps": 30,
                 "width": width, "height": height, "tbr": 900, "format_id": id, "format_note": note] as [String: Any]
            }
            let decoded = try JSONDecoder().decode([AdaptiveVideoFormat].self, from: JSONSerialization.data(withJSONObject: formats))
            return AdaptiveVideoFormat.ladder(from: decoded, width: 1920, height: 1080, codec: "av01.0.08M.08", frameRate: 30, lowPower: false).map(\.format_id)
        }
        #expect(try rungs("720p") == ["sr", "low"] && rungs("720p, AI-upscaled") == ["low"])
    }
}
