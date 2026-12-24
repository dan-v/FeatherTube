import Foundation

/// The small subset of a helper format needed to build an authenticated, native quality ladder.
/// Optional fields let non-video entries (storyboards, audio, unavailable formats) be ignored.
public struct AdaptiveVideoFormat: Decodable, Sendable {
    public let url: URL?
    public let width: Int?
    public let height: Int?
    public let fps: Double?
    public let vcodec: String?
    public let acodec: String?
    public let ext: String?
    public let `protocol`: String?
    public let has_drm: Bool?
    public let tbr: Double?
    public let format_id: String?
    public let language: String?
    public let language_preference: Double?
    public let format_note: String?
    /// dB above YouTube's usual level (`Loudness`). Only this app's own answers carry it, not the helper's.
    public let loudness_db: Double?

    private enum CodingKeys: String, CodingKey { case url, width, height, fps, vcodec, acodec, ext, `protocol`, tbr, format_id, language, language_preference, format_note, loudness_db, has_drm }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.url = try? c.decode(URL.self, forKey: .url)
        self.width = try? c.decode(Int.self, forKey: .width)
        self.height = try? c.decode(Int.self, forKey: .height)
        self.fps = try? c.decode(Double.self, forKey: .fps)
        self.vcodec = try? c.decode(String.self, forKey: .vcodec)
        self.acodec = try? c.decode(String.self, forKey: .acodec)
        self.ext = try? c.decode(String.self, forKey: .ext)
        self.protocol = try? c.decode(String.self, forKey: .protocol)
        self.tbr = try? c.decode(Double.self, forKey: .tbr)
        self.format_id = try? c.decode(String.self, forKey: .format_id)
        self.language = try? c.decode(String.self, forKey: .language)
        self.language_preference = try? c.decode(Double.self, forKey: .language_preference)
        self.format_note = try? c.decode(String.self, forKey: .format_note)
        self.loudness_db = try? c.decode(Double.self, forKey: .loudness_db)
        if let flag = try? c.decode(Bool.self, forKey: .has_drm) { has_drm = flag }
        else if let flag = try? c.decode(String.self, forKey: .has_drm) { has_drm = !["none", "false", "no"].contains(flag.lowercased()) }
        else { has_drm = nil }
    }

    /// YouTube's Stable Volume audio; `140-drc` beside `140`.
    var isStableVolume: Bool { format_id?.contains("drc") == true }

    /// An AI-upscaled copy (`Upscales`): this app's label, and the helper's, whose format IDs don't say.
    var isUpscaled: Bool { format_id?.hasSuffix("-sr") == true || format_note?.contains("AI-upscaled") == true }
    /// It ends long before the video does. The helper's label, and this app's.
    var isDamaged: Bool { format_note?.contains("DAMAGED") == true }
    /// The smaller side: 1080 for a portrait 1080p too.
    var size: Int { min(width ?? 0, height ?? 0) }

    /// Without the upscales an original makes pointless, and without the damaged ones unless they all are.
    public static func originals(in formats: [Self], wanted: Int) -> [Self] {
        let whole = formats.filter { !$0.isDamaged }
        return Upscales.dropped(from: whole.isEmpty ? formats : whole, wanted: wanted, size: \.size, upscaled: \.isUpscaled)
    }

    /// The one track to play among versions of the same audio. Their bitrates differ by chance (`140-drc` is sometimes the larger by 0.004),
    /// so the bitrate alone must not decide between normal and Stable Volume: this is the same rule the helper's selector follows.
    public static func bestAudio(in versions: [Self], evenVolume: Bool) -> Self? {
        let standard = versions.filter { !$0.isStableVolume }, even = versions.filter { $0.isStableVolume && $0.acodec == "mp4a.40.2" }
        return (evenVolume && !even.isEmpty ? even : standard).max { ($0.tbr ?? 0, $0.format_id ?? "") < ($1.tbr ?? 0, $1.format_id ?? "") }
    }

    /// The audio track to listen to with no picture: the best m4a, in the original language where that's marked.
    public static func bestListeningAudio(in formats: [Self], evenVolume: Bool = false) -> Self? {
        let audio = formats.filter { $0.ext == "m4a" && $0.vcodec == "none" && $0.acodec != nil && $0.has_drm != true && $0.url?.scheme == "https" }
        let original = audio.filter { ($0.language_preference ?? 0) >= 10 }
        return bestAudio(in: original.isEmpty ? audio : original, evenVolume: evenVolume)
    }

    /// One encoding per lower resolution, staying in the selected stream's codec and dynamic range.
    /// Timeline/segment compatibility is checked separately after reading each bounded sidx prefix.
    public static func ladder(from formats: [Self], width: Int, height: Int, codec: String,
                              frameRate: Double?, lowPower: Bool, allowLoopback: Bool = false) -> [Self] {
        guard width > 0, height > 0, let family = codec.split(separator: ".").first,
              family == "avc1" || family == "av01" else { return [] }
        let range = IndexedPlaylists.videoRange(codec: codec)
        var selected: [Int: Self] = [:]
        let playable = formats.filter { $0.ext == "mp4" && $0.has_drm != true && $0.vcodec?.split(separator: ".").first == family }
        for format in originals(in: playable, wanted: min(width, height)) {
            guard let url = format.url, (url.scheme == "https" || allowLoopback && url.scheme == "http" && url.host == "127.0.0.1"), url.host != nil,
                  format.ext == "mp4", (format.protocol == "https" || allowLoopback && format.protocol == "http"), format.has_drm != true,
                  format.acodec == "none", let candidateCodec = format.vcodec,
                  candidateCodec.split(separator: ".").first == family,
                  IndexedPlaylists.videoRange(codec: candidateCodec) == range,
                  let w = format.width, let h = format.height, w > 0, h > 0, h < height, w <= width,
                  abs((Double(w) / Double(h)) / (Double(width) / Double(height)) - 1) <= 0.02,
                  let fps = format.fps, fps.isFinite, fps > 0, fps <= 120,
                  !lowPower || fps <= 30 else { continue }
            if let frameRate {
                // A 60 fps source may have 30 fps lower rungs; unrelated cadence is not switchable.
                let ratio = frameRate / fps
                guard abs(ratio - 1) < 0.01 || abs(ratio - 2) < 0.02 else { continue }
            }
            if let previous = selected[h] {
                if (previous.fps ?? 0) > fps { continue }
                if previous.fps == fps, (previous.tbr ?? 0) >= (format.tbr ?? 0) { continue }
            }
            selected[h] = format
        }
        return selected.values.sorted { $0.height! > $1.height! }
    }
}
