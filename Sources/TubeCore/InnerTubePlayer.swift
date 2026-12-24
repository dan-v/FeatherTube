import Foundation

/// A cold resolve without the helper: one InnerTube `player` request from YouTube's visionOS client, whose formats arrive with
/// plain, playable URLs (no signature cipher, no n challenge, and no proof-of-origin token asked of their streams), mapped to
/// exactly the three lines the helper prints, so everything after the resolve (the cache, the persisted cache, the ladder) is
/// unchanged. Anything this can't vouch for is a `Miss`, and the caller asks the helper as before.
///
/// The client is the one yt-dlp itself defaults to without a JavaScript runtime (`visionos` in its `INNERTUBE_CLIENTS`).
/// Android VR, which the signed-out helper used then, was measured first: its adaptive URLs answer 403 a minute or so into the
/// file without a GVS token, which yt-dlp knows (it drops them and leaves the 360p muxed file). The helper now uses it only for
/// live streams (`HelperClients`).
public enum InnerTubePlayer {
    /// Everything that identifies the client, in one place. When YouTube moves on, update these from yt-dlp's `_base.py`.
    public enum Client {
        public static let name = "VISIONOS"
        public static let version = "1.02"
        static let nameID = "101"
        public static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        public static var context: [String: Any] { [
            "client": ["clientName": name, "clientVersion": version, "deviceMake": "Apple", "deviceModel": "RealityDevice17,1",
                       "userAgent": userAgent, "osName": "visionOS", "osVersion": "26.5.23O471", "hl": "en"] as [String: Any]
        ] }
    }

    public static let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!

    /// The request body, as yt-dlp sends it for a client that needs no player script (no signature timestamp).
    public static func body(videoID: String) -> Data {
        let object: [String: Any] = [
            "context": Client.context, "videoId": videoID,
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
            "contentCheckOk": true, "racyCheckOk": true,
        ]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// No cookies and no account: an anonymous visitor ID is all YouTube wants, and it hands one out with its bot check.
    public static func headers(visitorData: String?) -> [String: String] {
        var headers = ["Content-Type": "application/json", "User-Agent": Client.userAgent, "Origin": "https://www.youtube.com",
                       "X-YouTube-Client-Name": Client.nameID, "X-YouTube-Client-Version": Client.version]
        if let visitorData, isVisitorData(visitorData) { headers["X-Goog-Visitor-Id"] = visitorData }
        return headers
    }

    /// A visitor ID as YouTube writes it (URL-safe base64, sometimes percent-encoded padding); anything else isn't sent.
    public static func isVisitorData(_ value: String) -> Bool {
        (8...512).contains(value.count) && value.range(of: "^[A-Za-z0-9_%=-]+$", options: .regularExpression) != nil
    }

    // MARK: The answer

    public enum Miss: Equatable, Sendable {
        /// "Sign in to confirm you're not a bot": ask again with the visitor ID that came with it.
        case botCheck(visitorData: String?)
        /// Age, membership, privacy, a region, a premiere, "made for kids" on this client: the helper, with the account, decides.
        case notPlayable(status: String, reason: String?)
        /// Paid (`PaidContent`): no client and no account plays it here, so it's the answer, not a miss to pass on.
        case paid(channel: String?, live: Bool)
        case live
        /// A live stream that has ended and whose recording YouTube is still preparing: there are no files to play yet.
        case justEnded
        /// Formats this client can't hand over as plain URLs (a cipher, an n challenge, DRM, a live or OTF stream).
        case protected
        /// Formats only YouTube's server-driven protocol can stream (no `url`, no cipher; `SABR`): this client has gone SABR
        /// for this session, and the next client in the chain is asked.
        case sabr
        /// No separate video and audio the player can use at all.
        case incomplete
        case wrongVideo
        case malformed

        /// A short name for the startup log.
        public var label: String {
            switch self {
            case .botCheck: "bot_check"
            case .notPlayable(let status, _): "status_" + status.lowercased()
            case .paid: "paid"
            case .live: "live"
            case .justEnded: "just_ended"
            case .protected: "protected"
            case .sabr: "sabr"
            case .incomplete: "incomplete"
            case .wrongVideo: "wrong_video"
            case .malformed: "malformed"
            }
        }

        /// What the player says instead of asking anyone else: set only when no other client, and not the helper, could do better.
        public var finalMessage: String? {
            switch self {
            case .paid(let channel, let live): FailureMessage.paid(channel: channel, live: live)
            case .justEnded: FailureMessage.Kind.justEnded.message
            default: nil
            }
        }
    }

    public struct Range: Equatable, Sendable { public let start: Int, end: Int }

    /// One stream as yt-dlp would describe it (the fields the app reads, and the byte ranges YouTube lists).
    public struct Format: Equatable, Sendable {
        public let itag: Int
        public let url: URL
        public var formatID: String
        public let ext: String
        public let vcodec: String
        public let acodec: String
        public let width: Int?, height: Int?, fps: Double?
        public let tbr: Double?
        public let contentLength: Int?
        public let approxDurationMs: Int?
        public let initRange: Range?, indexRange: Range?
        public let dynamicRange: String?
        public let hasDRM: Bool
        public var language: String?
        public let languagePreference: Double
        public let formatNote: String
        public let channels: Int?
        /// yt-dlp's `quality`: YouTube's label ranked, half a step down for Stable Volume.
        public let quality: Double
        /// How far YouTube measured this sound above its usual level, in dB (`Loudness`); nil when it doesn't say.
        public let loudness: Double?
        /// An AI-upscaled copy (`Upscales`).
        var isUpscaled: Bool { formatID.hasSuffix("-sr") }
        /// Much shorter than the video (damaged in encoding); yt-dlp ranks these last.
        public let damaged: Bool

        public var isVideoOnly: Bool { vcodec != "none" && acodec == "none" }
        public var isAudioOnly: Bool { vcodec == "none" && acodec != "none" }
        /// yt-dlp's `res`: the smaller side.
        public var resolution: Int { [width, height].compactMap { $0 }.filter { $0 > 0 }.min() ?? 0 }
    }

    public struct Caption: Equatable, Sendable { public let key: String, name: String, url: URL }

    public struct StoryboardLevel: Equatable, Sendable {
        public let width: Int, height: Int, columns: Int, rows: Int, fps: Double
        public let sheets: [(url: URL, duration: Double)]
        public static func == (a: Self, b: Self) -> Bool {
            a.width == b.width && a.height == b.height && a.columns == b.columns && a.rows == b.rows && a.fps == b.fps
                && a.sheets.map(\.url) == b.sheets.map(\.url) && a.sheets.map(\.duration) == b.sheets.map(\.duration)
        }
    }

    public struct Video: Sendable {
        public let id: String
        public let title: String
        public let channel: String?
        public let channelID: String?
        public let duration: Double
        public let description: String?
        public let viewCount: Int?
        public let formats: [Format]
        public let storyboards: [StoryboardLevel]
        /// The creator's tracks (WebVTT), by yt-dlp's language key.
        public let subtitles: [Caption]
        /// Each spoken language's automatic track, under its "-orig" key, as `feathertube_captions.py` leaves them.
        public let automatic: [Caption]
    }

    public enum Outcome: Sendable {
        case video(Video)
        case miss(Miss)
    }

    /// Reads one player response. Deliberately strict: anything unexpected is a miss rather than a guess.
    /// `solutions` (the TV client's answer, `PlayerChallenge`): each ciphered URL signed with its solved signature and each `n`
    /// replaced by its solved value; one without a solution is a miss. Without it any cipher or `n` is a miss, as the visionOS
    /// client never sends one.
    public static func parse(_ data: Data, videoID: String, solutions: PlayerChallenge.Solutions? = nil) -> Outcome {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .miss(.malformed) }
        let playability = root["playabilityStatus"] as? [String: Any] ?? [:]
        let status = playability["status"] as? String ?? ""
        let reason = playability["reason"] as? String
        guard status == "OK" else {
            // Before the live check: a paid live game answers UNPLAYABLE, and the helper would only hear the same again.
            if PaidContent.isPaid(playerResponse: root) {
                let details = root["videoDetails"] as? [String: Any]
                let author = (details?["author"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return .miss(.paid(channel: author, live: details?["isLive"] as? Bool == true))
            }
            if status == "LOGIN_REQUIRED", reason?.lowercased().contains("not a bot") == true {
                let visitor = ((root["responseContext"] as? [String: Any])?["visitorData"] as? String)?.removingPercentEncoding
                return .miss(.botCheck(visitorData: visitor.flatMap { isVisitorData($0) ? $0 : nil }))
            }
            if playability["liveStreamability"] != nil { return .miss(.live) }
            return .miss(.notPlayable(status: status.isEmpty ? "missing" : status, reason: reason))
        }
        guard let details = root["videoDetails"] as? [String: Any] else { return .miss(.malformed) }
        guard details["videoId"] as? String == videoID else { return .miss(.wrongVideo) }
        if details["isPostLiveDvr"] as? Bool == true { return .miss(.justEnded) }
        if isLive(details: details, playability: playability) { return .miss(.live) }
        guard let title = details["title"] as? String, let length = (details["lengthSeconds"] as? String).flatMap(Double.init),
              length.isFinite, length > 0, let streaming = root["streamingData"] as? [String: Any] else { return .miss(.malformed) }
        if SABR.isSABROnly(streamingData: streaming) { return .miss(.sabr) }
        let listed = ((streaming["adaptiveFormats"] as? [Any]) ?? []).compactMap { $0 as? [String: Any] }
        guard !listed.isEmpty else { return .miss(.incomplete) }
        // Some answers say how loud the video is once, for all its sound.
        let audioConfig = (root["playerConfig"] as? [String: Any])?["audioConfig"] as? [String: Any], loudness = number(audioConfig?["loudnessDb"])
        var formats: [Format] = []
        for entry in listed {
            // Only SABR streams this one (`SABR.isSABROnly` said the others don't all lack one): skipped, as yt-dlp skips it.
            if SABR.lacksAddress(entry) { continue }
            // A cipher or an n challenge needs the player script; a live format, its manifest; OTF, its init segment's emsg.
            guard let address = entry["url"] as? String ?? solutions.flatMap({ PlayerChallenge.deciphered(entry, with: $0) }), var url = URL(string: address), url.scheme == "https",
                  let host = url.host, host.hasSuffix(".googlevideo.com") else { return .miss(.protected) }
            var query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if entry["targetDurationSec"] != nil { return .miss(.protected) }
            if let challenge = query.first(where: { $0.name == "n" })?.value {
                guard let solved = solutions?.n[challenge], let rewritten = PlayerChallenge.replacingN(in: url, with: solved) else { return .miss(.protected) }
                url = rewritten
                query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            }
            if entry["type"] as? String == "FORMAT_STREAM_TYPE_OTF" || PlayerChallenge.isVoiceBoost(entry) { continue }
            guard let format = format(entry, url: url, query: query, duration: length, loudness: loudness) else { continue }
            formats.append(format)
        }
        guard formats.contains(where: \.isVideoOnly), formats.contains(where: \.isAudioOnly) else { return .miss(.incomplete) }

        let captions = Self.captions(root)
        // yt-dlp gives audio with no track of its own the automatic captions' language. Where those are in several, it could be any.
        if let spoken = captions.spoken {
            for index in formats.indices where formats[index].acodec != "none" && formats[index].language == nil { formats[index].language = spoken }
        }
        formats = uniqueIDs(formats.sorted(by: listingOrder))
        let author = details["author"] as? String
        return .video(Video(id: videoID, title: title, channel: author?.isEmpty == false ? author : nil,
                            channelID: details["channelId"] as? String, duration: length,
                            description: details["shortDescription"] as? String,
                            viewCount: (details["viewCount"] as? String).flatMap(Int.init),
                            formats: formats, storyboards: storyboards(root, duration: length),
                            subtitles: captions.manual, automatic: captions.automatic))
    }

    /// What the player says for an answer that refuses the video for a reason no other client changes: private, members-only, blocked
    /// in this country, wanting an age, removed, or not started. Nil for the rest, which the next client may still play: "Video
    /// unavailable" (YouTube Music says it of anything that isn't music), "This video is not available" (visionOS, of one made for
    /// kids), "The page needs to be reloaded.", "try again later", a bot check.
    /// `whoeverAsks`: only the reasons an account can't change, for an answer given without the account there is.
    public static func refusal(_ data: Data, whoeverAsks: Bool = false) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let playability = root["playabilityStatus"] as? [String: Any],
              let status = playability["status"] as? String, status != "OK", !PaidContent.isPaid(playerResponse: root) else { return nil }
        // A private video's reason is only "Please sign in"; what it is stands in the messages. The web client's is beside its reason.
        let screen = (playability["errorScreen"] as? [String: Any])?["playerErrorMessageRenderer"] as? [String: Any]
        let words = [playability["reason"] as? String] + (playability["messages"] as? [Any] ?? []).map { $0 as? String } + [text(screen?["subreason"])]
        for case let words? in words {
            let message = FailureMessage.summary(words)
            switch FailureMessage.Kind(message: message) {
            case .privateVideo, .membersOnly, .ageRestricted: if !whoeverAsks { return message }
            case .regionBlocked, .upcoming: return message
            case .removed where saysRemoved(words, status: status): return message
            default: break
            }
        }
        let details = root["videoDetails"] as? [String: Any]
        return status == "LIVE_STREAM_OFFLINE" && details?["isUpcoming"] as? Bool == true ? FailureMessage.Kind.upcoming.message : nil
    }

    /// Gone, rather than one client's "unavailable": said outright, or as an error (every client's answer to an ID that names nothing).
    private static func saysRemoved(_ words: String, status: String) -> Bool {
        let lower = words.lowercased()
        return ["has been removed", "has been terminated", "no longer available"].contains { lower.contains($0) }
            || status == "ERROR" && lower.contains("this video is unavailable")
    }

    /// A live, upcoming or just-ended (DVR) stream, by its answer's `videoDetails` and `playabilityStatus`.
    static func isLive(details: [String: Any]?, playability: [String: Any]) -> Bool {
        details?["isLive"] as? Bool == true || details?["isUpcoming"] as? Bool == true || details?["isPostLiveDvr"] as? Bool == true
            || playability["liveStreamability"] != nil
    }

    /// Whether a whole player answer is a live (or upcoming, or post-live DVR) stream's, and not a paid one, which `parse` reads
    /// as paid first. Asked before the SABR rule: a live answer has no adaptive URLs (its formats are a manifest's), which reads as
    /// SABR-only, and it says nothing about the client's session.
    public static func isLiveAnswer(_ data: Data) -> Bool {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        let playability = root["playabilityStatus"] as? [String: Any] ?? [:]
        guard !PaidContent.isPaid(playerResponse: root) else { return false }
        return isLive(details: root["videoDetails"] as? [String: Any], playability: playability)
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }

    private static func range(_ value: Any?) -> Range? {
        guard let value = value as? [String: Any], let start = number(value["start"]), let end = number(value["end"]),
              start >= 0, end >= start, end < 1e15 else { return nil }
        return Range(start: Int(start), end: Int(end))
    }

    private static let qualities = ["tiny", "audio_quality_ultralow", "audio_quality_low", "audio_quality_medium", "audio_quality_high",
                                    "small", "medium", "large", "hd720", "hd1080", "hd1440", "hd2160", "hd2880", "highres"]

    private static func format(_ entry: [String: Any], url: URL, query: [URLQueryItem], duration: Double, loudness: Double?) -> Format? {
        guard let itag = number(entry["itag"]).map(Int.init), let mime = entry["mimeType"] as? String else { return nil }
        let parts = mime.split(separator: ";", maxSplits: 1)
        let type = parts.first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        let ext: String
        switch type {
        case "video/mp4": ext = "mp4"
        case "audio/mp4": ext = "m4a"
        case "video/webm", "audio/webm": ext = "webm"
        default: ext = String(type.split(separator: "/").last ?? "")
        }
        var codecs = ""
        if parts.count > 1, let open = parts[1].range(of: "codecs=\""), let close = parts[1][open.upperBound...].firstIndex(of: "\"") {
            codecs = String(parts[1][open.upperBound..<close])
        }
        let parsed = parseCodecs(codecs)
        let drc = entry["isDrc"] as? Bool == true
        let track = entry["audioTrack"] as? [String: Any] ?? [:]
        let display = track["displayName"] as? String ?? ""
        let code = (track["id"] as? String)?.split(separator: ".").first.map(String.init).flatMap { $0.isEmpty ? nil : $0 }
        let language: String?, preference: Double
        if display.lowercased().contains("descriptive") { language = code.map { $0 + "-desc" } ?? "desc"; preference = -10 }
        else if display.lowercased().contains("original") { language = code; preference = 10 }
        else if track["audioIsDefault"] as? Bool == true { language = code; preference = 5 }
        else { language = code; preference = -1 }
        var quality = (entry["quality"] as? String) ?? ""
        if quality == "tiny" || quality.isEmpty { quality = (entry["audioQuality"] as? String)?.lowercased() ?? quality }
        let rank = Double(qualities.firstIndex(of: quality) ?? -1) - (drc ? 0.5 : 0)
        let superResolution = query.first(where: { $0.name == "xtags" })?.value.map { tags in
            tags.split(separator: ":").contains { $0 == "sr=1" } || tags.contains("sr=1")
        } ?? false
        let label = (entry["qualityLabel"] as? String) ?? quality.replacingOccurrences(of: "audio_quality_", with: "")
        let projection = (entry["projectionType"] as? String)?.replacingOccurrences(of: "RECTANGULAR", with: "").lowercased()
        let spatial = (entry["spatialAudioType"] as? String)?.replacingOccurrences(of: "SPATIAL_AUDIO_TYPE_", with: "").lowercased()
        let trackLabel = [display.isEmpty ? nil : display, track["audioIsDefault"] as? Bool == true ? "(default)" : nil].compactMap { $0 }.joined(separator: " ")
        let approx = number(entry["approxDurationMs"]).map(Int.init)
        let damaged = approx.map { Double($0) / 1000 < (duration / 2).rounded(.down) } ?? false
        let note = [trackLabel, label, drc ? "DRC" : "", superResolution ? "AI-upscaled" : "", projection ?? "", spatial ?? "", damaged ? "DAMAGED" : ""]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        let fps = number(entry["fps"]).flatMap { $0 > 1 ? $0.rounded(.down) : nil }
        let bitrate = number(entry["averageBitrate"]) ?? number(entry["bitrate"])
        return Format(itag: itag, url: url, formatID: "\(itag)" + (drc ? "-drc" : superResolution ? "-sr" : ""), ext: ext,
                      vcodec: parsed.vcodec, acodec: parsed.acodec,
                      width: number(entry["width"]).map(Int.init), height: number(entry["height"]).map(Int.init), fps: fps,
                      tbr: bitrate.map { $0 / 1000 }, contentLength: number(entry["contentLength"]).map(Int.init), approxDurationMs: approx,
                      initRange: range(entry["initRange"]), indexRange: range(entry["indexRange"]),
                      dynamicRange: parsed.vcodec == "none" ? nil : parsed.dynamicRange ?? "SDR",
                      hasDRM: (entry["drmFamilies"] as? [Any])?.isEmpty == false,
                      language: language, languagePreference: preference, formatNote: note,
                      channels: number(entry["audioChannels"]).map(Int.init), quality: rank,
                      loudness: parsed.acodec == "none" ? nil : number(entry["loudnessDb"]) ?? loudness,
                      damaged: damaged)
    }

    /// yt-dlp's `parse_codecs`, for the codecs YouTube lists: the first video and first audio codec, and HDR from the codec string.
    public static func parseCodecs(_ codecs: String) -> (vcodec: String, acodec: String, dynamicRange: String?) {
        let videoFamilies: Set<String> = ["avc1", "avc2", "avc3", "avc4", "vp9", "vp8", "hev1", "hev2", "h263", "h264", "mp4v", "hvc1", "av1", "theora", "dvh1", "dvhe"]
        let audioFamilies: Set<String> = ["flac", "mp4a", "opus", "vorbis", "mp3", "aac", "ac-4", "ac-3", "ec-3", "eac3", "dtsc", "dtse", "dtsh", "dtsl"]
        var video: String?, audio: String?, range: String?
        for raw in codecs.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !raw.isEmpty {
            let head = raw.prefix { $0 != "." }.lowercased()
            let full = head + raw.dropFirst(head.count)
            // Leading zeros dropped for comparison only: av01 is "av1", vp09.02 is "vp9.2".
            let fields = full.replacingOccurrences(of: "0+(?=\\d)", with: "", options: .regularExpression).split(separator: ".").map(String.init)
            guard let family = fields.first else { continue }
            if videoFamilies.contains(family) {
                guard video == nil else { continue }
                video = full
                if family == "dvh1" || family == "dvhe" { range = "DV" }
                else if family == "av1", fields.count > 3, fields[3] == "10" { range = "HDR10" }
                else if family == "vp9", fields.count > 1, fields[1] == "2" { range = "HDR10" }
            } else if audioFamilies.contains(family) {
                audio = audio ?? full
            }
        }
        return (video ?? "none", audio ?? "none", range)
    }

    // MARK: Order and IDs

    private static func vcodecRank(_ codec: String) -> Int {
        let patterns = ["^av0?1", "^vp0?9\\.0?2", "^vp0?9", "^([hx]265|he?vc?)", "^([hx]264|avc)", "^vp0?8", "^(mp4v|h263)", "^theora"]
        return patterns.count - (patterns.firstIndex { codec.range(of: $0, options: .regularExpression) != nil } ?? patterns.count)
    }

    private static func hdrRank(_ range: String?) -> Int {
        // yt-dlp's `hdr:12`: Dolby Vision is past the limit, so it ranks under SDR; HDR10 over it.
        switch range { case "HDR10": 3; case "SDR": 1; case "DV": 0; default: 2 }
    }

    /// Worst first, as yt-dlp lists them: audio before video, then by quality.
    private static func listingOrder(_ a: Format, _ b: Format) -> Bool {
        func key(_ f: Format) -> [Double] {
            [f.vcodec == "none" ? 0 : 1, f.damaged ? 0 : 1, f.quality, Double(f.resolution), f.fps ?? 0, Double(hdrRank(f.dynamicRange)),
             Double(vcodecRank(f.vcodec)), Double(f.channels ?? 0), f.languagePreference, f.tbr ?? 0, Double(f.itag)]
        }
        return key(a).lexicographicallyPrecedes(key(b))
    }

    /// The same itag in several audio languages: yt-dlp numbers them in listing order, and so does this.
    private static func uniqueIDs(_ formats: [Format]) -> [Format] {
        var counts: [String: Int] = [:]
        for format in formats { counts[format.formatID, default: 0] += 1 }
        var seen: [String: Int] = [:]
        return formats.map { format in
            guard counts[format.formatID, default: 0] > 1 else { return format }
            var copy = format
            copy.formatID = "\(format.formatID)-\(seen[format.formatID, default: 0])"
            seen[format.formatID, default: 0] += 1
            return copy
        }
    }

    // MARK: Choosing, as the helper's selector does

    public struct Choice: Equatable, Sendable { public let video: Format, audio: Format }

    /// What `HelperFormat.selector` with `--format-sort res:<height>` picks, for the separate video-and-audio case (the only one
    /// accepted here; a muxed-only answer goes to the helper). Change both together.
    public static func choose(from formats: [Format], height: Int, av1: Bool, forceAV1: Bool = false, lowPower: Bool,
                              audioLanguage: String?, evenVolume: Bool = false) -> Choice? {
        let usable = formats.filter { !$0.hasDRM }
        let codecMatches: (String) -> Bool = { codec in
            forceAV1 ? codec.hasPrefix("av01") : av1 ? codec.range(of: "^(av01|avc1)", options: .regularExpression) != nil : codec.hasPrefix("avc1")
        }
        let encodings = usable.filter { $0.isVideoOnly && $0.ext == "mp4" && codecMatches($0.vcodec) && (!lowPower || ($0.fps ?? 0) <= 30) }
        let whole = encodings.filter { !$0.damaged }
        let videos = Upscales.dropped(from: whole.isEmpty ? encodings : whole, wanted: height, size: \.resolution, upscaled: \.isUpscaled)
        func best(_ candidates: [Format]) -> Format? {
            candidates.max { a, b in
                func key(_ f: Format) -> [Double] {
                    let res = Double(f.resolution)
                    return [f.damaged ? -10 : 0, res <= Double(height) ? res : -res, f.quality, res, f.fps ?? 0,
                            Double(hdrRank(f.dynamicRange)), Double(vcodecRank(f.vcodec)), Double(f.contentLength ?? 0), f.tbr ?? 0]
                }
                return key(a).lexicographicallyPrecedes(key(b))
            }
        }
        // Low Power Mode asks for the SDR encoding first.
        guard let video = (lowPower ? best(videos.filter { $0.dynamicRange == "SDR" }) : nil) ?? best(videos) else { return nil }

        let preference = audioLanguage ?? "original"
        let language = preference.range(of: "^[A-Za-z0-9_-]{1,30}$", options: .regularExpression) != nil ? preference : "original"
        let inLanguage: (Format) -> Bool = { language == "original" ? $0.languagePreference >= 10 : ($0.language ?? "").hasPrefix(language) }
        let m4a = usable.filter { $0.isAudioOnly && $0.ext == "m4a" }
        let standard = m4a.filter { !$0.formatID.contains("drc") }
        let even = m4a.filter { $0.formatID.contains("drc") && $0.acodec == "mp4a.40.2" }
        let order = evenVolume ? [even.filter(inLanguage), standard.filter(inLanguage), even, standard] : [standard.filter(inLanguage), standard]
        func bestAudio(_ candidates: [Format]) -> Format? {
            candidates.max { a, b in
                func key(_ f: Format) -> [Double] {
                    [f.damaged ? -10 : 0, f.quality, Double(f.channels ?? 0), f.languagePreference, Double(f.contentLength ?? 0), f.tbr ?? 0]
                }
                return key(a).lexicographicallyPrecedes(key(b))
            }
        }
        guard let audio = order.lazy.compactMap(bestAudio).first else { return nil }
        return Choice(video: video, audio: audio)
    }

    // MARK: Captions and storyboards

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? [String: Any] else { return nil }
        if let simple = value["simpleText"] as? String { return simple }
        return ((value["runs"] as? [Any])?.first as? [String: Any])?["text"] as? String
    }

    /// A track's WebVTT address: `fmt=vtt`, without `xosf` (it adds unwanted positions), on www.youtube.com.
    private static func vtt(_ base: String) -> URL? {
        guard let absolute = URL(string: base, relativeTo: URL(string: "https://www.youtube.com"))?.absoluteURL,
              var components = URLComponents(url: absolute, resolvingAgainstBaseURL: false),
              components.scheme == "https", components.host == "www.youtube.com" else { return nil }
        var items = (components.percentEncodedQueryItems ?? []).filter { $0.name != "fmt" && $0.name != "xosf" }
        items.append(URLQueryItem(name: "fmt", value: "vtt"))
        components.percentEncodedQueryItems = items
        return components.url
    }

    /// The creator's tracks, the automatic ones, and the language of those if they're all in one.
    private static func captions(_ root: [String: Any]) -> (manual: [Caption], automatic: [Caption], spoken: String?) {
        guard let renderer = (root["captions"] as? [String: Any])?["playerCaptionsTracklistRenderer"] as? [String: Any] else { return ([], [], nil) }
        var translations: [String: String] = [:]
        for case let language as [String: Any] in renderer["translationLanguages"] as? [Any] ?? [] {
            if let code = language["languageCode"] as? String, !code.isEmpty, let name = text(language["languageName"]) { translations[code] = name }
        }
        var manual: [Caption] = [], automatic: [Caption] = [], spoken = Set<String>()
        var keys = Set<String>()
        for case let track as [String: Any] in renderer["captionTracks"] as? [Any] ?? [] {
            guard let base = track["baseUrl"] as? String else { continue }
            let query = URLComponents(string: base)?.queryItems ?? []
            // A track YouTube wants a proof-of-origin token for is skipped, as yt-dlp skips it without one.
            if query.contains(where: { $0.name == "exp" && ($0.value == "xpe" || $0.value == "xpv") }) { continue }
            let vss = (track["vssId"] as? String).map { ($0.hasPrefix(".") ? String($0.dropFirst()) : $0).replacingOccurrences(of: ".", with: "-") }
            guard let key = vss.flatMap({ $0.isEmpty ? nil : $0 }) ?? track["languageCode"] as? String, !key.isEmpty, let url = vtt(base) else { continue }
            let name = text(track["name"]) ?? key
            if track["kind"] as? String != "asr" {
                if keys.insert(key).inserted { manual.append(Caption(key: key, name: name, url: url)) }
                continue
            }
            let code = key.hasPrefix("a-") ? String(key.dropFirst(2)) : key
            let plain = name.hasSuffix(" (auto-generated)") ? String(name.dropLast(" (auto-generated)".count)) : name
            guard let language = translations[code] ?? (track["isTranslatable"] as? Bool == true ? plain : nil) else { continue }
            if spoken.insert(code).inserted { automatic.append(Caption(key: code + "-orig", name: language + " (Original)", url: url)) }
        }
        return (manual, automatic, spoken.count == 1 ? spoken.first : nil)
    }

    /// The sharpest scrub previews up to `maxWidth` in any client's player response (the web client's go to 320 px, this
    /// client's stop at 160), for a native resolve to swap in once playback has started.
    public static func storyboard(inPlayerResponse data: Data, videoID: String, maxWidth: Int = 320) -> Storyboard? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let details = root["videoDetails"] as? [String: Any], details["videoId"] as? String == videoID,
              let duration = (details["lengthSeconds"] as? String).flatMap(Double.init), duration.isFinite, duration > 0,
              let best = storyboards(root, duration: duration).filter({ $0.width <= maxWidth }).max(by: { $0.width < $1.width }) else { return nil }
        return Storyboard(sheets: best.sheets.map { .init(url: $0.url, duration: $0.duration) }, columns: best.columns, rows: best.rows, fps: best.fps)
    }

    /// yt-dlp's `_extract_storyboard`: the spec is the URL template, then one `#`-separated level per size, smallest first.
    private static func storyboards(_ root: [String: Any], duration: Double) -> [StoryboardLevel] {
        guard let spec = ((root["storyboards"] as? [String: Any])?["playerStoryboardSpecRenderer"] as? [String: Any])?["spec"] as? String else { return [] }
        let parts = spec.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard let template = parts.first, template.hasPrefix("https://i.ytimg.com/"), parts.count > 1 else { return [] }
        var levels: [StoryboardLevel] = []
        for (level, description) in parts.dropFirst().enumerated() {
            let fields = description.split(separator: "#", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 8, let width = Int(fields[0]), let height = Int(fields[1]), let frames = Int(fields[2]),
                  let columns = Int(fields[3]), let rows = Int(fields[4]), width > 0, height > 0, frames > 0, columns > 0, rows > 0,
                  columns * rows <= 10_000 else { continue }
            let base = template.replacingOccurrences(of: "$L", with: String(level)).replacingOccurrences(of: "$N", with: fields[6]) + "&sigh=" + fields[7]
            let count = Double(frames) / Double(columns * rows), each = duration / count
            guard count <= 10_000 else { continue }
            let sheets = (0..<Int(count.rounded(.up))).compactMap { index -> (url: URL, duration: Double)? in
                URL(string: base.replacingOccurrences(of: "$M", with: String(index))).map { ($0, min(each, duration - Double(index) * each)) }
            }
            levels.append(StoryboardLevel(width: width, height: height, columns: columns, rows: rows, fps: Double(frames) / duration, sheets: sheets))
        }
        return levels
    }

    // MARK: The helper's lines

    /// The reply exactly as the helper prints it for a resolve: the stream, the storyboards, every rendition.
    public static func helperReply(_ video: Video, choice: Choice) -> Data? {
        func rendition(_ f: Format) -> [String: Any] {
            var entry: [String: Any] = ["url": f.url.absoluteString, "format_id": f.formatID, "ext": f.ext, "vcodec": f.vcodec, "acodec": f.acodec,
                                        "protocol": "https", "has_drm": f.hasDRM, "language_preference": f.languagePreference, "format_note": f.formatNote]
            if let width = f.width { entry["width"] = width }
            if let height = f.height { entry["height"] = height }
            if let fps = f.fps { entry["fps"] = fps }
            if let tbr = f.tbr { entry["tbr"] = tbr }
            if let language = f.language { entry["language"] = language }
            if let size = f.contentLength { entry["filesize"] = size }
            if let loudness = f.loudness { entry["loudness_db"] = loudness }
            return entry
        }
        let link = "https://www.youtube.com/watch?v=" + video.id
        var stream: [String: Any] = [
            "title": video.title, "webpage_url": link, "duration": video.duration,
            "vcodec": choice.video.vcodec, "acodec": choice.audio.acodec,
            "requested_formats": [rendition(choice.video), rendition(choice.audio)],
        ]
        if let channel = video.channel { stream["channel"] = channel }
        if let id = video.channelID { stream["channel_id"] = id }
        if let width = choice.video.width { stream["width"] = width }
        if let height = choice.video.height { stream["height"] = height }
        if let fps = choice.video.fps { stream["fps"] = fps }
        if let description = video.description { stream["description"] = description }
        if let views = video.viewCount { stream["view_count"] = views }
        let caption: (Caption) -> [[String: Any]] = { [["ext": "vtt", "url": $0.url.absoluteString, "name": $0.name]] }
        for (name, tracks) in [("subtitles", video.subtitles), ("automatic_captions", video.automatic)] where !tracks.isEmpty {
            stream[name] = Dictionary(tracks.map { ($0.key, caption($0)) }, uniquingKeysWith: { first, _ in first })
        }
        let boards: [[String: Any]] = video.storyboards.sorted { $0.width < $1.width }.map { level in
            ["format_note": "storyboard", "width": level.width, "columns": level.columns, "rows": level.rows, "fps": level.fps,
             "fragments": level.sheets.map { ["url": $0.url.absoluteString, "duration": $0.duration] }]
        }
        let options: JSONSerialization.WritingOptions = [.withoutEscapingSlashes, .sortedKeys]
        guard let first = try? JSONSerialization.data(withJSONObject: stream, options: options),
              let second = try? JSONSerialization.data(withJSONObject: boards, options: options),
              let third = try? JSONSerialization.data(withJSONObject: video.formats.map(rendition), options: options) else { return nil }
        return first + Data([0x0A]) + second + Data([0x0A]) + third + Data([0x0A])
    }
}
