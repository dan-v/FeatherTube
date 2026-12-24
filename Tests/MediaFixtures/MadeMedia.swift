import Foundation

/// Two minutes of video in two sizes and a tone. Made once per test run, the first time something plays it: a few seconds.
public enum MadeMedia {
    public static let duration = 120.0, frameRate = 10
    public static let files = Task.detached {
        async let high = FragmentedMedia.video(width: 1280, height: 720, seconds: Int(duration), bitRate: 2_400_000, frameRate: frameRate, segment: 2)
        async let low = FragmentedMedia.video(width: 320, height: 180, seconds: Int(duration), bitRate: 180_000, frameRate: frameRate, segment: 2)
        // It ends a little before the picture, as real tracks do.
        async let tone = FragmentedMedia.audio(seconds: duration - 0.3, bitRate: 64_000, segment: 2)
        return try await ["high.mp4": high.data, "low.mp4": low.data, "audio.m4a": tone.data]
    }
}

extension DistantServer {
    public struct Change {
        public var title = "Made here", video = "high.mp4", lower = true, middle = false, spanish = false, mark = ""
        public init(title: String = "Made here", video: String = "high.mp4", lower: Bool = true, middle: Bool = false, spanish: Bool = false, mark: String = "") {
            self.title = title; self.video = video; self.lower = lower; self.middle = middle; self.spanish = spanish; self.mark = mark
        }
    }

    /// The helper's answer for the made video: the stream, no storyboards, and every rendition.
    public func reply(_ change: Change = Change()) -> Data {
        let mark = change.mark.isEmpty ? "" : "?" + change.mark
        func video(_ id: String, _ file: String, _ width: Int, _ height: Int, _ rate: Int) -> [String: Any] {
            ["format_id": id, "url": url(file).absoluteString + mark, "width": width, "height": height, "fps": MadeMedia.frameRate, "vcodec": "avc1.64001f", "acodec": "none",
             "ext": "mp4", "protocol": "http", "tbr": rate, "format_note": "\(height)p"]
        }
        func audio(_ id: String, _ language: String, _ preference: Int) -> [String: Any] {
            ["format_id": id, "url": url("audio.m4a").absoluteString + (mark.isEmpty ? "?" : mark + "&") + "language=" + language, "vcodec": "none", "acodec": "mp4a.40.2",
             "ext": "m4a", "protocol": "http", "tbr": 64, "language": language, "language_preference": preference]
        }
        let high = video("136", change.video, 1280, 720, 2400), low = video("133", "low.mp4", 320, 180, 180), english = audio("140", "en", 10)
        var formats = [high, english]
        if change.lower { formats.append(low) }
        if change.middle { formats.append(video("135", "middle.mp4", 960, 540, 2_200)) }
        if change.spanish { formats.append(audio("140-es", "es", -1)) }
        var stream: [String: Any] = ["title": change.title, "width": 1280, "height": 720, "fps": MadeMedia.frameRate, "duration": MadeMedia.duration, "vcodec": "avc1.64001f",
                                     "acodec": "mp4a.40.2", "requested_formats": [high, english]]
        if has("captions.vtt") { stream["subtitles"] = ["en": [["url": url("captions.vtt").absoluteString, "ext": "vtt", "name": "English"]]] }
        func line(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) + Data([0x0A]) }
        return line(stream) + Data("[]\n".utf8) + line(formats)
    }
}
