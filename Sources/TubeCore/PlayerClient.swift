import CryptoKit
import Foundation

/// A YouTube client whose player answers need the player script solved (`PlayerChallenge`), as yt-dlp describes it in
/// `INNERTUBE_CLIENTS` (`_base.py`, read 2026-12-23). When YouTube moves on, update these from there.
public struct PlayerClient: Sendable, Equatable {
    /// yt-dlp's name for it.
    public let id: String
    /// What YouTube calls it; its media URLs carry it as `c`.
    public let name: String, version: String, nameID: String, userAgent: String
    public let host: String
    let device: [String: String]
    /// The player file its answers are for, and so whose timestamp it's asked with.
    public let file: PlayerChallenge.PlayerFile
    /// Its answer has no title or channel name.
    public let untitled: Bool

    /// The one whose answers have Premium's 721 and 141 signed in, and need no token.
    public static let tvSamsung = PlayerClient(
        id: "tv_samsung", name: "TVHTML5", version: "5.20260707", nameID: "7",
        userAgent: "Mozilla/5.0 (SMART-TV; Linux; Tizen 2.4.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/2.4.0 TV Safari/538.1",
        host: "www.youtube.com", device: ["deviceMake": "Samsung", "deviceModel": "UKS9800", "osName": "Tizen", "osVersion": "2.4.0"],
        file: .main, untitled: true)
    /// yt-dlp's own first choice for an account. Signed out its files answer to the end (measured 2026-12-23), but for videos made for kids.
    public static let tvDowngraded = PlayerClient(
        id: "tv_downgraded", name: "TVHTML5", version: "5.20260707", nameID: "7",
        userAgent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version",
        host: "www.youtube.com", device: [:], file: .tcl, untitled: true)
    /// YouTube Music's site: it plays only what YouTube counts as music. yt-dlp says its files want a proof-of-origin token except
    /// from a Premium account.
    public static let webMusic = PlayerClient(
        id: "web_music", name: "WEB_REMIX", version: "1.20260707.12.00", nameID: "67", userAgent: browser,
        host: "music.youtube.com", device: [:], file: .main, untitled: false)
    /// Takes no account, and its files usually want a token.
    public static let tvSimply = PlayerClient(
        id: "tv_simply", name: "TVHTML5_SIMPLY", version: "1.0", nameID: "75", userAgent: browser,
        host: "www.youtube.com", device: [:], file: .tcl, untitled: false)

    private static let browser = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"

    func body(videoID: String, signatureTimestamp: Int) -> Data {
        var client: [String: Any] = device
        client.merge(["clientName": name, "clientVersion": version, "userAgent": userAgent, "hl": "en", "timeZone": "UTC", "utcOffsetMinutes": 0]) { _, new in new }
        let object: [String: Any] = [
            "context": ["client": client], "videoId": videoID,
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS", "signatureTimestamp": signatureTimestamp]],
            "contentCheckOk": true, "racyCheckOk": true,
        ]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// The player request: a read, which reports nothing and changes nothing on an account.
    /// `cookies`: the account's, sent with yt-dlp's three-part SAPISIDHASH authorization for this client's own site; nil asks
    /// without an account, with the anonymous visitor ID if there is one. Nil when the cookies can't sign a request.
    public func request(videoID: String, signatureTimestamp: Int, cookies: [YouTubeCookie]?, visitorData: String? = nil, now: Date = Date()) -> URLRequest? {
        let origin = "https://" + host
        guard VideoLink.canonicalURL(videoID) != nil, let url = URL(string: origin + "/youtubei/v1/player?prettyPrint=false") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 6
        request.httpBody = body(videoID: videoID, signatureTimestamp: signatureTimestamp)
        var headers = ["Content-Type": "application/json", "User-Agent": userAgent, "Origin": origin,
                       "X-Youtube-Client-Name": nameID, "X-Youtube-Client-Version": version]
        if let cookies {
            // A browser sends music.youtube.com only what's set for the whole of youtube.com.
            let sent = cookies.filter { host == "www.youtube.com" || $0.wholeSite }
            guard let authorization = Self.authorization(sent, origin: origin, now: now) else { return nil }
            headers["Cookie"] = sent.header
            headers["Authorization"] = authorization
            headers["X-Origin"] = origin
        } else if let visitorData, InnerTubePlayer.isVisitorData(visitorData) {
            headers["X-Goog-Visitor-Id"] = visitorData
        }
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        return request
    }

    static func authorization(_ cookies: [YouTubeCookie], origin: String, now: Date) -> String? {
        guard let secret = cookies["SAPISID"] ?? cookies["__Secure-3PAPISID"] else { return nil }
        func proof(_ secret: String) -> String { YouTubeCookie.proof(of: secret, origin: origin, at: now) }
        var parts = ["SAPISIDHASH " + proof(secret)]
        if let first = cookies["__Secure-1PAPISID"] { parts.append("SAPISID1PHASH " + proof(first)) }
        if let third = cookies["__Secure-3PAPISID"] { parts.append("SAPISID3PHASH " + proof(third)) }
        return parts.joined(separator: " ")
    }
}
