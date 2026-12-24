import Foundation

/// The two addresses YouTube gives a player for reporting a watch. They are linked to the account: never log or print them.
public struct WatchTracking: Equatable, Sendable {
    public let playback: URL, watchtime: URL

    public init?(playback: URL, watchtime: URL) {
        guard Self.permitted(playback), Self.permitted(watchtime) else { return nil }
        self.playback = playback; self.watchtime = watchtime
    }

    /// From a player response for this video. Web data decides where the session's cookies go, so only YouTube's stats paths pass.
    public init?(playerResponse data: Data, videoID: String) {
        guard let response = try? JSONDecoder().decode(PlayerResponse.self, from: data), response.videoDetails?.videoId == videoID,
              let tracking = response.playbackTracking,
              let playback = tracking.videostatsPlaybackUrl?.baseUrl.flatMap(URL.init(string:)),
              let watchtime = tracking.videostatsWatchtimeUrl?.baseUrl.flatMap(URL.init(string:)) else { return nil }
        self.init(playback: playback, watchtime: watchtime)
    }

    public static func permitted(_ url: URL) -> Bool {
        url.scheme == "https" && ["s.youtube.com", "www.youtube.com"].contains(url.host ?? "") && url.path.hasPrefix("/api/stats/")
    }

    struct PlayerResponse: Decodable {
        struct Details: Decodable { let videoId: String? }
        struct Address: Decodable { let baseUrl: String? }
        struct Tracking: Decodable { let videostatsPlaybackUrl: Address?, videostatsWatchtimeUrl: Address? }
        struct Config: Decodable {
            struct Start: Decodable { let startSeconds: Double? }
            let playbackStartConfig: Start?
        }
        let videoDetails: Details?, playbackTracking: Tracking?, playerConfig: Config?
    }
}

/// What a signed-in player answer (the TV client's that `PlayerSource` starts from, or the web client's) says about the account's
/// own watch of this video: where to report it, and where YouTube would resume it (`playerConfig.playbackStartConfig.startSeconds`,
/// which an anonymous answer never has). Both belong to the account: never log or print them.
public struct AccountPlayerExtras: Equatable, Sendable {
    public let tracking: WatchTracking?
    public let startSeconds: Double?

    public init(tracking: WatchTracking?, startSeconds: Double?) { self.tracking = tracking; self.startSeconds = startSeconds }

    /// Nil when the answer is another video's, or says nothing of either.
    public init?(playerResponse data: Data, videoID: String) {
        guard let response = try? JSONDecoder().decode(WatchTracking.PlayerResponse.self, from: data), response.videoDetails?.videoId == videoID else { return nil }
        let tracking = response.playbackTracking.flatMap { tracking -> WatchTracking? in
            guard let playback = tracking.videostatsPlaybackUrl?.baseUrl.flatMap(URL.init(string:)),
                  let watchtime = tracking.videostatsWatchtimeUrl?.baseUrl.flatMap(URL.init(string:)) else { return nil }
            return WatchTracking(playback: playback, watchtime: watchtime)
        }
        let start = response.playerConfig?.playbackStartConfig?.startSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        guard tracking != nil || start != nil else { return nil }
        self.init(tracking: tracking, startSeconds: start)
    }
}

extension AccountPlayerExtras {
    /// Only from an answer YouTube read as this account's (`PlayerChallenge.loggedIn` says so): one that doesn't say, or says
    /// signed out, has no watch of the account's to report or resume.
    public init?(accountAnswer data: Data, videoID: String) {
        guard PlayerChallenge.loggedIn(data) == true else { return nil }
        self.init(playerResponse: data, videoID: videoID)
    }
}

/// Where a video starts when the account has a position for it. The app's own record always wins: a position saved here, or a
/// finish here. Only a video with no local position (never played here, removed from this Mac's history, or opened for under five
/// seconds) takes the account's, and then as a local one would: a few seconds early, never near the end.
public enum AccountResume {
    public static func position(account: Double?, local: WatchRecord?, duration: Double?) -> Double? {
        guard let account, account.isFinite, account >= 5 else { return nil }
        if let local, local.completed || local.seconds >= 5 { return nil }
        if let duration, duration.isFinite, duration > 0 {
            guard account < duration, !PlaybackState.isNearEnd(account, of: duration) else { return nil }
        }
        return max(0, account - 3)
    }

    /// Where a start lands from saved progress: this Mac's (`PlaybackState.resumePosition`) a few seconds early, else the account's
    /// by the rule above; and whether it was the account's, for the notice.
    public static func start(localResume: Double?, account: Double?, record: WatchRecord?, duration: Double?) -> (seconds: Double, fromAccount: Bool)? {
        if let localResume, localResume.isFinite { return (max(0, localResume - 3), false) }
        return position(account: account, local: record, duration: duration).map { ($0, true) }
    }
}

/// Whether the account's YouTube watch history is paused, from its History page (`FEhistory`): the feed's own action reads "Pause
/// watch history" (a pause glyph) while it records, and offers to turn it on (a play glyph) while it's paused. Nil when the page
/// says neither, so the caller can't tell.
public enum WatchHistoryState {
    public static func paused(inHistoryPage response: [String: Any]) -> Bool? {
        // The dialogs a button opens repeat its words ("Pause watch history?") whatever the state.
        func children(_ object: NSDictionary) -> [Any] {
            object.filter { !["navigationEndpoint", "serviceEndpoint", "onTap"].contains($0.key as? String) }.map(\.value)
        }
        var answer: Bool?
        JSONTree.walk(response) { object in
            guard let actions = object["browseFeedActionsRenderer"] else { return .into(children(object)) }
            JSONTree.walk(actions) { object in
                answer = ["buttonRenderer", "buttonViewModel"].lazy.compactMap { (object[$0] as? [String: Any]).flatMap(verdict) }.first
                return answer == nil ? .into(children(object)) : .stop
            }
            return answer == nil ? .into(children(object)) : .stop
        }
        return answer
    }

    /// The button's own glyph and label.
    private static func verdict(_ button: [String: Any]) -> Bool? {
        let icon = (Lockups.path(button, "icon", "iconType") as? String) ?? (button["iconName"] as? String) ?? ""
        let runs = (Lockups.path(button, "text", "runs") as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["text"] as? String }
        let label = ([button["title"] as? String, Lockups.path(button, "text", "simpleText") as? String].compactMap { $0 } + runs).joined().lowercased()
        guard label.contains("watch history") else { return nil }
        if label.contains("turn on") || label.contains("resume") { return true }
        if label.contains("pause") { return false }
        if icon.hasPrefix("PLAY_ARROW") { return true }
        if icon.hasPrefix("PAUSE") { return false }
        return nil
    }
}

/// The setting **Add videos I watch to my YouTube history**: on unless turned off. Whoever set the old, off-by-default
/// **Report watching to YouTube** keeps that choice.
public enum WatchHistorySetting {
    public static let key = "addsToYouTubeHistory"
    public static let previousKey = "reportsWatching"
    public static func initialValue(previous: Bool?) -> Bool { previous ?? true }
}

/// A stretch of the video that really played, in media time, so speed doesn't change it.
public struct WatchRange: Equatable, Sendable {
    public let start: Double
    public var end: Double
    public init(start: Double, end: Double) { self.start = start; self.end = end }
}

/// One watch's real positions, and when they are worth a request. Seeks, stalls and a quality switch only close a range.
public struct WatchLedger: Sendable {
    /// A video opened by accident and left isn't a watch.
    static let firstReportSeconds = 5.0
    /// Pausing and resuming over and over shouldn't mean a request each time.
    static let pauseBatchSeconds = 30.0
    static let leavingMinimumSeconds = 1.0
    /// Requests of this kind per watch, however it goes. The last is kept for leaving, so a watch's end isn't lost to many pauses.
    public static let reportLimit = 12
    static let rangeLimit = 16

    private var playingFrom: Double?
    private var ranges: [WatchRange] = []
    private var reports = 0

    public init() {}

    public mutating func playing(_ on: Bool, at position: Double) {
        guard position.isFinite, position >= 0 else { if !on { playingFrom = nil }; return }
        if on { if playingFrom == nil { playingFrom = position }; return }
        guard let start = playingFrom else { return }
        playingFrom = nil
        guard position > start else { return }   // a position read from an item that has already gone
        if let last = ranges.last, abs(start - last.end) <= 1, position >= last.start {
            ranges[ranges.count - 1].end = max(last.end, position)
        } else {
            ranges.append(WatchRange(start: start, end: position))
            if ranges.count > Self.rangeLimit { ranges.removeFirst() }
        }
    }

    /// What to send now, if anything. `leaving` is the end of the watch or of the video; otherwise this is a pause.
    public mutating func report(leaving: Bool) -> WatchReport? {
        guard reports < (leaving ? Self.reportLimit : Self.reportLimit - 1) else { return nil }
        let seconds = ranges.reduce(0) { $0 + $1.end - $1.start }
        let needed = reports == 0 ? Self.firstReportSeconds : leaving ? Self.leavingMinimumSeconds : Self.pauseBatchSeconds
        guard seconds >= needed, let first = ranges.first else { return nil }
        let report = WatchReport(playbackStart: reports == 0 ? first.start : nil, ranges: ranges)
        reports += 1; ranges = []
        return report
    }
}

/// The requests for one report, following yt-dlp's `_mark_watched` (`ver`, `cpn`, `cmt`, `el`, `st`, `et`), with
/// positions that really happened where it claims a full watch.
public struct WatchReport: Equatable, Sendable {
    /// Set on the first report of a watch only: that's what opens it on YouTube's side.
    public let playbackStart: Double?
    public let ranges: [WatchRange]

    /// What the requests say beyond the positions, as the web player's do: the video's length (`len`, only where the address
    /// lacks one), seconds since the watch began (`rt`), and on the watch's last request, `final`.
    public struct Moment: Equatable, Sendable {
        public let length: Double?, elapsed: Double, leaving: Bool
        public init(length: Double? = nil, elapsed: Double = 0, leaving: Bool = false) {
            self.length = length; self.elapsed = elapsed; self.leaving = leaving
        }
    }

    public func urls(tracking: WatchTracking, cpn: String, at moment: Moment = Moment()) -> [URL] {
        var urls: [URL] = []
        var common = [("ver", "2"), ("cpn", cpn), ("el", "detailpage"), ("rt", Self.seconds(moment.elapsed.isFinite ? max(0, moment.elapsed) : 0))]
        if let length = moment.length, length.isFinite, length > 0 { common.append(("len", Self.seconds(length))) }
        if let playbackStart, let url = Self.url(tracking.playback, common + [("cmt", Self.seconds(playbackStart))]) { urls.append(url) }
        guard let last = ranges.last else { return urls }
        var fields = common + [("cmt", Self.seconds(last.end)), ("state", "paused"),
                               ("st", ranges.map { Self.seconds($0.start) }.joined(separator: ",")), ("et", ranges.map { Self.seconds($0.end) }.joined(separator: ","))]
        if moment.leaving { fields.append(("final", "1")) }
        if let url = Self.url(tracking.watchtime, fields) { urls.append(url) }
        return urls
    }

    private static func seconds(_ value: Double) -> String { String(format: "%.3f", value) }

    private static func url(_ base: URL, _ fields: [(String, String)]) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        // The address's own `len` is YouTube's; ours only fills a gap.
        let given = Set((components.percentEncodedQueryItems ?? []).map(\.name)).intersection(["len"])
        let fields = fields.filter { !given.contains($0.0) }
        let names = Set(fields.map(\.0))
        components.percentEncodedQueryItems = (components.percentEncodedQueryItems ?? []).filter { !names.contains($0.name) }
            + fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url
    }

    /// Names one watch to YouTube, the way its player does: 16 random characters.
    public static func newCPN() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        return String((0..<16).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }
}
