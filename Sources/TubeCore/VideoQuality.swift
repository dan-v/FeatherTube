import Foundation

public enum VideoQuality {
    static let tiers = [144, 240, 360, 480, 720, 1080, 1440, 2160, 4320]
    public static func tier(for height: Int) -> Int? { height > 0 ? tiers.first { $0 >= height } : nil }
    public static func label(_ tier: Int) -> String { tier == 2160 ? "4K" : tier == 4320 ? "8K" : "\(tier)p" }

    /// Quality tiers this Mac plays natively (H.264, or AV1 with hardware decoding), highest first. A wide
    /// video's 1920×800 counts as 1080p, as on the website. Empty when unknown.
    public static func available(in formats: [AdaptiveVideoFormat], allowAV1: Bool) -> [Int] {
        let heights = formats.compactMap { format -> Int? in
            guard format.ext == "mp4", !format.isDamaged, let codec = format.vcodec,
                  codec.hasPrefix("avc1") || codec.hasPrefix("av01") && allowAV1 else { return nil }
            guard let width = format.width, let height = format.height else { return format.height }
            return min(width, height)
        }
        return Set(heights.compactMap(tier(for:))).sorted(by: >)
    }

    /// Tiers among those where the account's Premium encoding is listed (yt-dlp's note "1080p Premium"), so the menu can say so.
    public static func premium(in formats: [AdaptiveVideoFormat], allowAV1: Bool) -> Set<Int> {
        Set(formats.compactMap { format -> Int? in
            guard format.ext == "mp4", format.acodec == "none", format.format_note?.localizedCaseInsensitiveContains("premium") == true,
                  let codec = format.vcodec, codec.hasPrefix("avc1") || codec.hasPrefix("av01") && allowAV1,
                  let width = format.width, let height = format.height else { return nil }
            return tier(for: min(width, height))
        })
    }

    /// Low Power Mode or a hot Mac stops adaptive playback climbing above 1080p; otherwise the stream's own ceiling.
    /// Plain numbers: reaching into CGSize here crashes the release compiler (6.3.3) when it inlines this into the app.
    public static func ceiling(width: Double, height: Double, constrained: Bool) -> (width: Double, height: Double) {
        let short = min(width, height)
        guard constrained, short > 1080 else { return (width, height) }
        return (width * 1080 / short, height * 1080 / short)
    }
}
