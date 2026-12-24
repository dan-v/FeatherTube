import Foundation

/// Where a video card's picture comes from, and which pictures go stale.
public enum CardArtwork {
    /// YouTube's image host, and the poster host some lockups list instead: a Primetime game's card listed only
    /// `lh3.googleusercontent.com` posters (2026-11-15), which the card ignored for `hq720.jpg`.
    public static let hosts: Set<String> = ["i.ytimg.com", "lh3.googleusercontent.com"]

    /// A live stream's current frame, the form YouTube's own live cards use.
    static func liveFrame(_ videoID: String) -> URL? { URL(string: "https://i.ytimg.com/vi/\(videoID)/hq720_live.jpg") }

    /// The card's picture: the listing's, else the full hq720 frame.
    public static func primary(videoID: String, listing: URL?) -> URL? {
        listing ?? URL(string: "https://i.ytimg.com/vi/\(videoID)/hq720.jpg")
    }

    /// When the primary fails: the 480×360 frame every video has, the live form for a live frame.
    public static func fallback(videoID: String, primary: URL?) -> URL? {
        URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault\(primary.map(isLiveFrame) == true ? "_live" : "").jpg")
    }

    /// Whether an answer without a picture means there is none, rather than not just now. A 200 is one that couldn't be read.
    public static func isGone(status: Int) -> Bool { (200..<500).contains(status) && ![408, 425, 429].contains(status) }

    /// What a picture view does when its load starts.
    public enum LoadStart: Equatable, Sendable {
        /// Its state already holds this picture.
        case showing
        /// The decoded cache has it (filled by the look-ahead or another view since the body last ran): publish it as state,
        /// since the cache isn't observed and nothing else would redraw the view.
        case adopt
        /// Neither: download and decode.
        case load
    }

    public static func loadStart(published: Bool, cached: Bool) -> LoadStart {
        published ? .showing : cached ? .adopt : .load
    }

    /// A frame that changes while a stream runs (`…_live.jpg`). The picture store asks again once its `max-age` (five minutes)
    /// is up instead of keeping the first answer for good: a Peacock game's hq720 was cached as a black 1280×720 frame from
    /// before the broadcast had pictures, and the card stayed black after it went live.
    public static func isLiveFrame(_ url: URL) -> Bool {
        url.host == "i.ytimg.com" && url.lastPathComponent.hasSuffix("_live.jpg")
    }
}
