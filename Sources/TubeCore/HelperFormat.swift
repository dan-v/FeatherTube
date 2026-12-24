import Foundation

/// The helper's `--format` selector for one playback resolution.
public enum HelperFormat {
    /// Compare native-playable video quality before choosing muxed vs separate
    /// tracks. A working low-resolution HLS variant must not outrank HD MP4.
    /// With AV1 allowed, the helper's default ordering (resolution, then frame rate, then codec)
    /// keeps quality first and takes AV1 only at the same resolution and frame rate: measured
    /// about 54% fewer bytes than H.264 at equal app+decoder CPU on this Mac.
    /// `forceAV1` (--benchmark-av1, development) forces AV1 for comparisons.
    /// `evenVolume` asks for YouTube's Stable Volume AAC. The language still comes first: dubs have no DRC, so a chosen dub stays a dub
    /// rather than becoming the original at an even volume. Off, DRC is never chosen, even if it's the only m4a.
    public static func selector(av1: Bool, forceAV1: Bool = false, lowPower: Bool, audioLanguage: String?, evenVolume: Bool = false) -> String {
        let codecs = forceAV1 ? "[vcodec^=av01]" : av1 ? "[vcodec~='^(av01|avc1)']" : "[vcodec^=avc1]"
        // Low Power Mode asks for battery over smoothness: 60 fps sources play at 30 fps (half the decode and display work).
        let fps = lowPower ? "[fps<=30]" : ""
        let preference = audioLanguage ?? "original"
        let language = preference.range(of: "^[A-Za-z0-9_-]{1,30}$", options: .regularExpression) != nil ? preference : "original"
        let audioFilter = language == "original" ? "[language_preference>=10]" : "[language^=\(language)]"
        let standard = "bestaudio[ext=m4a][format_id!*=drc]", even = "bestaudio[ext=m4a][format_id*=drc][acodec=mp4a.40.2]"
        let audio = evenVolume ? "(\(even)\(audioFilter)/\(standard)\(audioFilter)/\(even)/\(standard))" : "(\(standard)\(audioFilter)/\(standard))"
        // HDR drives the backlight hard; in Low Power Mode prefer the SDR encoding when one exists.
        let plain = "bestvideo[ext=mp4]\(codecs)\(fps)+\(audio)/best[ext=mp4][vcodec^=avc1][acodec!=none]"
        return lowPower ? "bestvideo[ext=mp4]\(codecs)\(fps)[dynamic_range=SDR]+\(audio)/" + plain : plain
    }
}

/// The helper's `--extractor-args` for a playback read, which name its player clients. yt-dlp picks its own clients unless a read
/// here has a measured reason to name them: `tv_samsung,visionos,web` signed out with a JS runtime (2026.10.26; `android_vr` left
/// the defaults on 2026.08.19, after 403s), and its account clients signed in. Revisit with yt-dlp's release notes, and measure
/// with `scripts/yt bench resolve --extractor ARGS`.
public enum HelperClients {
    /// Signed in, the lean read: no watch page (about 0.7 s), no HLS. Forced, measured: the web client is the one whose storyboards
    /// are 320 px (the others stop at 160), and tv_samsung alone, rather than the whole default set, gave the identical format list
    /// on every video compared (4K, 60 fps, music, a fresh upload) with one sequential player request fewer, about 0.1 s a resolve.
    public static let signedInLean = "youtube:player_skip=configs,webpage,initial_data;skip=hls;player_client=web,tv_samsung"
    /// Signed in, the full read: yt-dlp's own clients for an account (its Premium ones included). Nothing measured says otherwise.
    public static let full = "youtube:player_skip=configs"
    /// Signed out, the full read: yt-dlp's own clients less `tv_samsung`, so `visionos,web` today, and whatever upstream adds.
    /// Measured 2026-11-15, signed out, with a 2 KB read of the end of each chosen file (`ResolveBench`, 7 public videos): the whole
    /// default set picks tv_samsung's files (listed first) and 4 of 7 answered 403, from the first byte (stock yt-dlp too, without
    /// our plugins); without it, 0 of 7, all visionOS files at 1080p, median 0.83 s. The `android_vr` forced until now lists only
    /// the 360p muxed file signed out (its adaptive ones want a GVS token, yt-dlp says), and 7 of 7 answered 403 past their first
    /// bytes. `web`'s files want a GVS token too; yt-dlp leaves them out.
    static let signedOutFull = "youtube:player_skip=configs;player_client=default,-tv_samsung"
    /// Signed out, a live stream: Android VR, forced. Measured on two live streams (2026-11-15): yt-dlp's defaults list only
    /// separate HLS video and audio, which the format selector can't pair ("Requested format is not available") and the player
    /// has no path for; Android VR lists the muxed HLS (1080p), whose manifest and variant both answered 200.
    public static let signedOutLive = "youtube:player_skip=configs;player_client=android_vr"

    /// The full read's arguments. `live`: the native request said this video is live (it's asked before the helper is).
    public static func full(signedOut: Bool, live: Bool) -> String {
        signedOut ? (live ? signedOutLive : signedOutFull) : full
    }

    /// The helper found none of the selector's formats: what yt-dlp's defaults say signed out for a live stream, when the native
    /// request didn't say it was one. Asked once more with `signedOutLive`.
    public static func missedFormat(_ message: String) -> Bool {
        message.contains("Requested format is not available")
    }
}
