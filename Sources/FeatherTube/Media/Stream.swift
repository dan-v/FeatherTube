import Foundation
import TubeCore

struct Stream: Decodable {
    let channel: String?
    let channel_id: String?
    let uploader: String?
    var fps: Double?
    var url: URL?
    let title: String
    let webpage_url: String?
    var width: Int?
    var height: Int?
    let duration: Double?
    var vcodec: String?
    var acodec: String?
    var requested_formats: [MediaFormat]?
    let description: String?
    let view_count: Int?
    let timestamp: Double?
    let chapters: [StreamChapter]?
    let subtitles: [String: [CaptionFormat]]?
    let automatic_captions: [String: [CaptionFormat]]?
    let heatmap: [HeatSegment]?
    var storyboardFormats: [StoryboardFormat]? = nil
    var formatSummaries: [AdaptiveVideoFormat]? = nil
    /// Resolved without the watch page, so chapters, the heatmap and the channel's name come from `WatchMarks`.
    var lean = false
    /// Signed in, but answered without the account (the account's sources missed): it lacks Premium's formats, so it's reused only for
    /// a while and never kept on disk.
    var withoutAccount = false
    /// Answered in this process (`PlayerSource`'s or `CookielessSource`'s), not by the helper: its
    /// storyboards stop at 160 px, so the player asks for the account's 320 px sheets. Set where the answer is taken, and kept with
    /// it on disk, rather than read from its URLs' client.
    var answeredInProcess = false
    /// The player client that gave it (`PlayerSource`), so a 403 partway through blames the right one.
    var source: String?
    /// When its addresses were given, for the network of that moment.
    var answeredAt = Date()
    private enum CodingKeys: String, CodingKey {
        case channel, channel_id, uploader, fps, url, title, webpage_url, width, height, duration, vcodec, acodec, requested_formats, description, view_count, timestamp, chapters, subtitles, automatic_captions, heatmap
    }

    /// The addresses it plays from have run out: a video left paused for hours.
    var hasExpired: Bool { StreamExpiry.expired([url].compactMap { $0 } + (requested_formats ?? []).map(\.url), now: Date()) }
    /// Its title, or the one it was opened by: an answer can come without (`PlayerClient.untitled`).
    func title(orOpenedAs opened: String?) -> String { title.isEmpty ? opened ?? "YouTube video" : title }

    /// On now, played from YouTube's own HLS manifest (`TubeCore.LivePlayer`): AVPlayer picks among its renditions.
    var isLiveManifest: Bool { requested_formats == nil && duration == nil && url.map(LivePlayer.isManifest) == true }

    /// Its media URLs name the TV client (tv_samsung, tv_downgraded): the account's answer, from `PlayerSource` or the helper's lean read.
    /// These are the URLs a proof-of-origin token policy on that client would refuse partway through.
    var servedByTVClient: Bool {
        (requested_formats ?? []).contains { format in
            URLComponents(url: format.url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "c" && $0.value == PlayerClient.tvSamsung.name } == true
        }
    }

    /// One of Premium's formats is there to play, whichever it plays.
    var listsPremium: Bool {
        (formatSummaries ?? []).contains { format in
            format.has_drm != true && ChosenTracks.Track(format).map { $0.isPremium || $0.isPremiumAudio } == true
        }
    }

    /// The video and audio this stream plays, described from its rendition lines.
    var chosenTracks: ChosenTracks {
        ChosenTracks(video: listed(requested_formats?.first { $0.vcodec != nil && $0.vcodec != "none" }).flatMap(ChosenTracks.Track.init),
                     audio: listed(playingAudio).flatMap(ChosenTracks.Track.init))
    }
    private var playingAudio: MediaFormat? { requested_formats?.first { $0.vcodec == nil || $0.vcodec == "none" } }
    /// The rendition line of one it plays.
    private func listed(_ format: MediaFormat?) -> AdaptiveVideoFormat? {
        guard let format, let summaries = formatSummaries else { return nil }
        return summaries.first { $0.url == format.url } ?? format.format_id.flatMap { id in summaries.first { $0.format_id == id } }
    }

    var isShort: Bool {
        if webpage_url.map(VideoLink.isShortsDestination) == true { return true }
        guard let duration, duration.isFinite, duration > 0, duration <= 180 else { return false }
        if let width, let height, width > 0, height > 0 {
            return VideoLink.isShortsShaped(width: width, height: height, duration: duration)
        }
        let pictures = (formatSummaries ?? []).filter { format in
            guard let codec = format.vcodec, codec != "none",
                  let width = format.width, let height = format.height else { return false }
            return width > 0 && height > 0
        }
        return !pictures.isEmpty && pictures.allSatisfy {
            ($0.height ?? 0) >= ($0.width ?? 1)
        }
    }

    struct AudioChoice: Identifiable {
        /// Its language, "-desc" and all: another answer can number the same dubs in another order.
        let id: String
        let label: String
        let format: AdaptiveVideoFormat
    }
    @MainActor var audioChoices: [AudioChoice] {
        var languages: [String: [AdaptiveVideoFormat]] = [:]
        for format in formatSummaries ?? [] {
            guard format.ext == "m4a", format.vcodec == "none", format.acodec != nil, format.url.map(IndexedMedia.permitted) == true,
                  format.has_drm != true, let language = format.language, format.format_id != nil else { continue }
            languages[language, default: []].append(format)
        }
        let evenVolume = UserDefaults.standard.bool(forKey: PreferenceKey.evenVolume)
        return languages.compactMap { language, versions in
            guard let format = AdaptiveVideoFormat.bestAudio(in: versions, evenVolume: evenVolume) else { return nil }
            let original = (format.language_preference ?? 0) >= 10 || language.hasSuffix("-orig")
            let code = language.replacingOccurrences(of: "-orig", with: "")
            let label = Locale.current.localizedString(forLanguageCode: code) ?? code
            return AudioChoice(id: language, label: label + (original ? " (Original)" : ""), format: format)
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    /// How far above YouTube's usual level it sounds, in dB (`Loudness`), by the track it plays. Nil when YouTube didn't say.
    func loudness(listening: Bool) -> Double? {
        let audio = listening ? listeningAudio : requested_formats?.first { $0.acodec != nil && $0.acodec != "none" }
        return audio.flatMap { audio in formatSummaries?.first { $0.url == audio.url }?.loudness_db }
    }

    /// The m4a for listening with no picture: the one this stream already plays, else the best listed.
    var listeningAudio: MediaFormat? {
        if let selected = requested_formats?.first(where: { $0.acodec != nil && $0.acodec != "none" && $0.vcodec == "none" }) { return selected }
        return AdaptiveVideoFormat.bestListeningAudio(in: formatSummaries ?? [], evenVolume: UserDefaults.standard.bool(forKey: PreferenceKey.evenVolume)).flatMap { format in
            format.url.map { MediaFormat(url: $0, vcodec: "none", acodec: format.acodec, format_id: format.format_id) }
        }
    }

    @MainActor func selecting(height ceiling: Int, av1: Bool, audioID: String?) -> Stream? {
        guard let sound = audioChoices.first(where: { $0.id == audioID }).flatMap({ choice in
            choice.format.url.map { MediaFormat(url: $0, vcodec: "none", acodec: choice.format.acodec, format_id: choice.format.format_id) }
        }) ?? requested_formats?.first(where: { $0.acodec != nil && $0.acodec != "none" && $0.vcodec == "none" }) else { return nil }
        let candidates = (formatSummaries ?? []).filter { format in
            guard let width = format.width, let height = format.height, width > 0, height > 0,
                  min(width, height) <= ceiling, format.url.map(IndexedMedia.permitted) == true, format.ext == "mp4", format.acodec == "none", format.has_drm != true,
                  let codec = format.vcodec, codec.hasPrefix("avc1") || av1 && Resolver.hardwareAV1 && codec.hasPrefix("av01") else { return false }
            return !ProcessInfo.processInfo.isLowPowerModeEnabled || (format.fps ?? 0) <= 30
        }
        let chosen = AdaptiveVideoFormat.originals(in: candidates, wanted: ceiling).max { a, b in
            let ar = min(a.width ?? 0, a.height ?? 0), br = min(b.width ?? 0, b.height ?? 0)
            if ar != br { return ar < br }
            if a.fps != b.fps { return (a.fps ?? 0) < (b.fps ?? 0) }
            let av = a.vcodec?.hasPrefix("av01") == true ? 1 : 0, bv = b.vcodec?.hasPrefix("av01") == true ? 1 : 0
            if av != bv { return av < bv }
            // Then, signed in, Premium's encoding (721, "1080p Premium", beside 399), as the helper's selector picks it.
            func premium(_ f: AdaptiveVideoFormat) -> Int { f.format_note?.localizedCaseInsensitiveContains("premium") == true ? 1 : 0 }
            return premium(a) < premium(b)
        }
        guard let chosen, let url = chosen.url else { return nil }
        var copy = self
        copy.width = chosen.width; copy.height = chosen.height; copy.fps = chosen.fps
        copy.vcodec = chosen.vcodec; copy.acodec = sound.acodec; copy.url = nil
        copy.requested_formats = [MediaFormat(url: url, vcodec: chosen.vcodec, acodec: "none"), sound]
        return copy
    }

    var heat: Heatmap? {
        heatmap.flatMap { Heatmap($0.map { .init(start: $0.start_time, end: $0.end_time, value: $0.value) }, duration: duration) }
    }

    /// The sharpest storyboard up to 320 px wide: crisp at the preview's 160 pt on Retina, one sheet per ~90 s.
    var storyboard: Storyboard? {
        let boards = (storyboardFormats ?? []).filter { $0.format_note == "storyboard" && ($0.width ?? 0) <= 320 }
        guard let best = boards.max(by: { ($0.width ?? 0) < ($1.width ?? 0) }), let fragments = best.fragments else { return nil }
        return Storyboard(sheets: fragments.map { .init(url: $0.url, duration: $0.duration ?? 0) },
                          columns: best.columns ?? 0, rows: best.rows ?? 0, fps: best.fps ?? 0)
    }

    /// The language spoken in the audio it plays, when YouTube says; with picture and sound in one file, the original's.
    var spokenLanguage: String? { (listed(playingAudio) ?? formatSummaries?.first { $0.vcodec == "none" && ($0.language_preference ?? 0) >= 10 })?.language }

    /// The creator's tracks, preferred languages first, then the auto captions of what's spoken.
    var captionTracks: [CaptionTrack] {
        let languages = Locale.preferredLanguages.map { String($0.prefix(2)) }
        let manual = (subtitles ?? [:]).compactMap { language, formats -> CaptionTrack? in
            guard language != "live_chat", let vtt = formats.first(where: { $0.ext == "vtt" && $0.url != nil }), let url = vtt.url else { return nil }
            return CaptionTrack(id: language, label: vtt.name ?? language, url: url)
        }.sorted { a, b in
            let ap = languages.contains { a.id.hasPrefix($0) }, bp = languages.contains { b.id.hasPrefix($0) }
            return ap != bp ? ap : a.label.localizedStandardCompare(b.label) == .orderedAscending
        }
        let originalKey = CaptionPreference.automaticOriginal(keys: Array((automatic_captions ?? [:]).keys), spokenLanguage: spokenLanguage, languages: Locale.preferredLanguages)
        let automatic = originalKey.flatMap { language -> CaptionTrack? in
            guard let vtt = automatic_captions?[language]?.first(where: { $0.ext == "vtt" && $0.url != nil }), let url = vtt.url else { return nil }
            let name = (vtt.name ?? language).replacingOccurrences(of: " (Original)", with: "")
            return CaptionTrack(id: "auto:" + language, label: name + " (auto-generated)", url: url)
        }
        return manual + (automatic.map { [$0] } ?? [])
    }
}
/// Optional extras like these never fail an open: a caption with a bad URL is just not offered.
struct CaptionFormat: Decodable {
    let ext: String?
    let url: URL?
    let name: String?
    private enum CodingKeys: String, CodingKey { case ext, url, name }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ext = try? container.decodeIfPresent(String.self, forKey: .ext)
        url = try? container.decodeIfPresent(URL.self, forKey: .url)
        name = try? container.decodeIfPresent(String.self, forKey: .name)
    }
}
struct HeatSegment: Decodable {
    let start_time: Double
    let end_time: Double
    let value: Double
}
struct StoryboardFormat: Decodable {
    struct Fragment: Decodable { let url: URL; let duration: Double? }
    let format_note: String?
    let width: Int?
    let columns: Int?
    let rows: Int?
    let fps: Double?
    let fragments: [Fragment]?
}
struct StreamChapter: Decodable {
    let start_time: Double
    let title: String?   // `VideoChapters` drops one without
}
struct MediaFormat: Decodable {
    let url: URL
    let vcodec: String?
    let acodec: String?
    var format_id: String? = nil
}
