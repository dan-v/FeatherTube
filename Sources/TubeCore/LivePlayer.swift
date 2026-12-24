import Foundation

/// A live stream without the helper: its HLS manifest, which AVPlayer plays as it is, adapting between YouTube's own renditions.
///
/// How far back it can be watched depends on the client that asked. Measured 2026-12-14 on three 24-hour streams: Android VR's
/// manifest carries the whole window (239 minutes), visionOS's an hour, and every other client's 30 seconds
/// (`playlist_duration/30`, signed, so it can't be raised), which is also all the helper gives signed in since yt-dlp 2026.12. So once
/// the visionOS answer says the video is live (`InnerTubePlayer.Miss.live`), Android VR is asked, with no account and no token (its HLS
/// wants none, though its files do), and the hour is the fallback already in hand.
public enum LivePlayer {
    /// yt-dlp's `android_vr` in `INNERTUBE_CLIENTS` (2026.12.12). Update from `_base.py` when yt-dlp does.
    public enum Client {
        public static let name = "ANDROID_VR"
        public static let version = "1.65.10"
        static let nameID = "28"
        public static let userAgent = "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
        public static var context: [String: Any] { [
            "client": ["clientName": name, "clientVersion": version, "deviceMake": "Oculus", "deviceModel": "Quest 3", "androidSdkVersion": 32,
                       "userAgent": userAgent, "osName": "Android", "osVersion": "12L", "hl": "en", "timeZone": "UTC", "utcOffsetMinutes": 0] as [String: Any]
        ] }
    }

    public static func body(videoID: String) -> Data {
        let object: [String: Any] = [
            "context": Client.context, "videoId": videoID,
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
            "contentCheckOk": true, "racyCheckOk": true,
        ]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// No cookies and no account, as `InnerTubePlayer.headers`.
    public static func headers(visitorData: String?) -> [String: String] {
        var headers = ["Content-Type": "application/json", "User-Agent": Client.userAgent, "Origin": "https://www.youtube.com",
                       "X-YouTube-Client-Name": Client.nameID, "X-YouTube-Client-Version": Client.version]
        if let visitorData, InnerTubePlayer.isVisitorData(visitorData) { headers["X-Goog-Visitor-Id"] = visitorData }
        return headers
    }

    /// The manifest in a player answer that says this video is on now. Nil for an upcoming stream, one that has ended (it plays as
    /// any video once YouTube has its recording ready), anything not playable, or an address that isn't YouTube's manifest host.
    public static func manifest(in data: Data, videoID: String) -> URL? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (root["playabilityStatus"] as? [String: Any])?["status"] as? String == "OK",
              let details = root["videoDetails"] as? [String: Any], details["videoId"] as? String == videoID,
              details["isLive"] as? Bool == true, details["isUpcoming"] as? Bool != true, details["isPostLiveDvr"] as? Bool != true,
              let address = (root["streamingData"] as? [String: Any])?["hlsManifestUrl"] as? String,
              let url = URL(string: address), isManifest(url) else { return nil }
        return url
    }

    public static func isManifest(_ url: URL) -> Bool { url.scheme == "https" && url.host == "manifest.googlevideo.com" }

    /// The helper's three lines (`InnerTubePlayer.helperReply`) for a live stream: the manifest as the one address, no separate
    /// formats, no duration. `answer`: the visionOS answer that said it was live, for the title and channel. `height`: the quality
    /// ceiling, which the player holds the item to.
    public static func helperReply(answer: Data, manifest: URL, videoID: String, height: Int) -> Data? {
        guard isManifest(manifest), let root = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any],
              let details = root["videoDetails"] as? [String: Any], details["videoId"] as? String == videoID,
              let title = details["title"] as? String else { return nil }
        var stream: [String: Any] = ["title": title, "webpage_url": "https://www.youtube.com/watch?v=" + videoID, "url": manifest.absoluteString,
                                     "vcodec": "avc1", "acodec": "mp4a.40.2"]
        if height > 0 { stream["height"] = height; stream["width"] = Int((Double(height) * 16 / 9).rounded()) }
        if let author = details["author"] as? String, !author.isEmpty { stream["channel"] = author }
        if let id = details["channelId"] as? String { stream["channel_id"] = id }
        if let description = details["shortDescription"] as? String { stream["description"] = description }
        if let views = (details["viewCount"] as? String).flatMap(Int.init) { stream["view_count"] = views }
        guard let line = try? JSONSerialization.data(withJSONObject: stream, options: [.withoutEscapingSlashes, .sortedKeys]) else { return nil }
        return line + Data("\n[]\n[]\n".utf8)
    }
}
