import Foundation
import Testing
import TubeCore

@Suite struct LoudnessTests {
    @Test func loudVideosAreTurnedDownAndQuietOnesLeft() {
        #expect(abs(Loudness.gain(6.02) - 0.5) < 0.001 && abs(Loudness.gain(20) - 0.1) < 0.001)
        #expect(Loudness.gain(-9) == 1 && Loudness.gain(0) == 1, "never up")
        #expect(Loudness.gain(nil) == 1 && Loudness.gain(.nan) == 1 && Loudness.gain(90) == 1, "unknown, or can't be")
    }

    /// From YouTube's answer, by track or for the whole video, to the stream's list of renditions.
    @Test func theLevelComesWithEachTrack() throws {
        func levels(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Double] {
            var root = try #require(JSONSerialization.jsonObject(with: Data(innerTubePlayerFixture.utf8)) as? [String: Any])
            change(&root)
            guard case .video(let video) = InnerTubePlayer.parse(try JSONSerialization.data(withJSONObject: root), videoID: "8jPQjjsBbIc"),
                  let choice = InnerTubePlayer.choose(from: video.formats, height: 1080, av1: false, lowPower: false, audioLanguage: nil),
                  let reply = InnerTubePlayer.helperReply(video, choice: choice) else { return [:] }
            let formats = try JSONDecoder().decode([AdaptiveVideoFormat].self, from: Data(reply.split(separator: UInt8(ascii: "\n"))[2]))
            return Dictionary(formats.compactMap { format in format.loudness_db.map { (format.format_id!, $0) } }, uniquingKeysWith: { $1 })
        }
        let each = try levels()
        #expect(abs(each["140"]! + 1.09) < 0.001 && abs(each["139"]! + 1.1) < 0.02 && each["136"] == nil, "sound only")
        let whole = try levels { root in
            root["playerConfig"] = ["audioConfig": ["loudnessDb": 4.5]]
            var streaming = root["streamingData"] as! [String: Any]
            streaming["adaptiveFormats"] = (streaming["adaptiveFormats"] as! [[String: Any]]).map { $0.filter { $0.key != "loudnessDb" } }
            root["streamingData"] = streaming
        }
        #expect(whole["140"] == 4.5 && whole["136"] == nil)
    }
}
