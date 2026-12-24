import Foundation
import Testing
import TubeCore

@Suite struct InnerTubePlayerTests {
    /// The native player request: the recorded response parses to what the helper printed for the same video, and every answer it
    /// can't vouch for is a miss (the resolve then goes to the helper).
    @Test func innerTubePlayer() {
        let id = "8jPQjjsBbIc"
        func root() -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(innerTubePlayerFixture.utf8)) as! [String: Any] }
        func data(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
        func video(_ object: [String: Any]) -> InnerTubePlayer.Video? {
            if case .video(let video) = InnerTubePlayer.parse(data(object), videoID: id) { return video }
            return nil
        }
        func miss(_ object: [String: Any], videoID: String = "8jPQjjsBbIc") -> InnerTubePlayer.Miss? {
            if case .miss(let miss) = InnerTubePlayer.parse(data(object), videoID: videoID) { return miss }
            return nil
        }
        func editingFormats(_ change: (inout [[String: Any]]) -> Void) -> [String: Any] {
            var object = root(), streaming = object["streamingData"] as! [String: Any]
            var formats = streaming["adaptiveFormats"] as! [[String: Any]]
            change(&formats)
            streaming["adaptiveFormats"] = formats; object["streamingData"] = streaming
            return object
        }
        func editing(_ key: String, _ change: (inout [String: Any]) -> Void) -> [String: Any] {
            var object = root(), part = object[key] as? [String: Any] ?? [:]
            change(&part)
            object[key] = part
            return object
        }

        // What the helper printed for this video (visionos, lean, --format-sort res:1080): the same IDs, notes, languages and picks.
        guard let parsed = video(root()) else { Issue.record("The recorded response parses"); return }
        #expect(parsed.title.hasPrefix("How to stay calm") && parsed.channel == "TED" && parsed.channelID == "UCAuUUnT6oDeKwE6v1NGQxug"
                     && parsed.duration == 740 && parsed.viewCount ?? 0 > 0)
        #expect(Set(parsed.formats.map(\.formatID)) == ["136", "247", "398", "134", "160", "139", "140", "140-drc", "251", "251-drc"])
        let drc = parsed.formats.first { $0.formatID == "140-drc" }!
        #expect(drc.formatNote == "medium, DRC" && drc.language == "en" && drc.languagePreference == -1 && drc.ext == "m4a" && drc.vcodec == "none",
                     "Audio takes the original caption's language, as yt-dlp sets it")
        let hd = parsed.formats.first { $0.formatID == "136" }!
        #expect(hd.formatNote == "720p" && hd.vcodec == "avc1.4D401F" && hd.acodec == "none" && hd.dynamicRange == "SDR" && hd.fps == 25
                     && hd.indexRange != nil && hd.initRange?.start == 0 && hd.contentLength ?? 0 > 0 && hd.language == nil)
        #expect(parsed.formats.first(where: \.isVideoOnly).map { !$0.isAudioOnly } == true && parsed.formats.first?.vcodec == "none", "Audio listed first, as yt-dlp lists worst first")

        func pick(_ height: Int, av1: Bool, lowPower: Bool = false, language: String? = nil, even: Bool = false, in formats: [InnerTubePlayer.Format]? = nil) -> String? {
            InnerTubePlayer.choose(from: formats ?? parsed.formats, height: height, av1: av1, lowPower: lowPower, audioLanguage: language, evenVolume: even)
                .map { "\($0.video.formatID)+\($0.audio.formatID)" }
        }
        #expect(pick(1080, av1: true) == "398+140", "AV1 at the same size and rate wins, as the helper chose")
        #expect(pick(1080, av1: false) == "136+140" && pick(480, av1: false) == "134+140" && pick(100, av1: false) == "160+140",
                     "The largest under the ceiling; above it only when nothing fits")
        #expect(pick(1080, av1: false, even: true) == "136+140-drc" && pick(1080, av1: false, lowPower: true) == "136+140")
        #expect(pick(1080, av1: false, language: "fr") == "136+140", "No French track: the standard m4a")

        // The reply is the helper's three lines.
        let choice = InnerTubePlayer.choose(from: parsed.formats, height: 1080, av1: false, lowPower: false, audioLanguage: nil)!
        let reply = InnerTubePlayer.helperReply(parsed, choice: choice)!
        let lines = reply.split(separator: UInt8(ascii: "\n"))
        #expect(lines.count == 3)
        let stream = try! JSONSerialization.jsonObject(with: Data(lines[0])) as! [String: Any]
        #expect(stream["title"] as? String == parsed.title && stream["webpage_url"] as? String == "https://www.youtube.com/watch?v=\(id)"
                     && stream["height"] as? Int == 720 && stream["vcodec"] as? String == "avc1.4D401F" && stream["acodec"] as? String == "mp4a.40.2"
                     && stream["url"] == nil && stream["duration"] as? Double == 740)
        let requested = stream["requested_formats"] as! [[String: Any]]
        #expect(requested.map { $0["format_id"] as! String } == ["136", "140"] && requested.allSatisfy { ($0["url"] as? String)?.hasPrefix("https://") == true })
        let subtitles = stream["subtitles"] as! [String: [[String: Any]]], automatic = stream["automatic_captions"] as! [String: [[String: Any]]]
        #expect(Set(subtitles.keys) == ["ar", "zh-TW"] && subtitles["ar"]?.first?["name"] as? String == "Arabic", "The creator's tracks, by vssId")
        #expect(Array(automatic.keys) == ["en-orig"] && automatic["en-orig"]?.first?["name"] as? String == "English (Original)",
                     "Only the spoken language's automatic track, as feathertube_captions.py leaves it")
        let caption = URLComponents(string: automatic["en-orig"]!.first!["url"] as! String)!
        #expect(caption.host == "www.youtube.com" && caption.queryItems!.contains(URLQueryItem(name: "fmt", value: "vtt"))
                     && !caption.queryItems!.contains { $0.name == "xosf" } && caption.queryItems!.contains(URLQueryItem(name: "kind", value: "asr")))
        let boards = try! JSONSerialization.jsonObject(with: Data(lines[1])) as! [[String: Any]]
        #expect(boards.map { $0["width"] as! Int } == [48, 79, 159] && boards.allSatisfy { $0["format_note"] as? String == "storyboard" })
        let sheets = boards[2]["fragments"] as! [[String: Any]]
        #expect(sheets.count == 6 && (sheets[0]["url"] as! String).contains("storyboard3_L2/M0.jpg") && (sheets[0]["url"] as! String).hasSuffix("&sigh=rs$TEST"),
                     "150 frames at 5×5 a sheet, level 2's URL")
        let total = sheets.compactMap { $0["duration"] as? Double }.reduce(0, +)
        #expect(abs(total - 740) < 0.001)
        let swapped = InnerTubePlayer.storyboard(inPlayerResponse: Data(innerTubePlayerFixture.utf8), videoID: id)
        #expect(swapped?.sheets.count == 6 && swapped?.columns == 5 && InnerTubePlayer.storyboard(inPlayerResponse: Data(innerTubePlayerFixture.utf8), videoID: id, maxWidth: 100)?.columns == 10
                     && InnerTubePlayer.storyboard(inPlayerResponse: Data(innerTubePlayerFixture.utf8), videoID: "dQw4w9WgXcQ") == nil, "The widest under the limit, for this video only")
        // The renditions line feeds the same ladder the helper's did.
        let renditions = try! JSONDecoder().decode([AdaptiveVideoFormat].self, from: Data(lines[2]))
        #expect(renditions.count == parsed.formats.count)
        let ladder = AdaptiveVideoFormat.ladder(from: renditions, width: 1280, height: 720, codec: "avc1.4D401F", frameRate: 25, lowPower: false)
        #expect(ladder.compactMap(\.height) == [360, 144])
        #expect(AdaptiveVideoFormat.bestListeningAudio(in: renditions)?.format_id == "140")

        // Misses: each goes to the helper.
        #expect(miss(editing("playabilityStatus") { $0 = ["status": "LOGIN_REQUIRED", "reason": "Sign in to confirm you’re not a bot"] })
                     == .botCheck(visitorData: nil))
        var bot = editing("playabilityStatus") { $0 = ["status": "LOGIN_REQUIRED", "reason": "Sign in to confirm you’re not a bot"] }
        bot["responseContext"] = ["visitorData": "CgtGakdfclF0NUswUSiHoeXXBg%3D%3D"]
        #expect(miss(bot) == .botCheck(visitorData: "CgtGakdfclF0NUswUSiHoeXXBg=="), "The check hands out the visitor ID to ask again with")
        #expect(miss(editing("playabilityStatus") { $0 = ["status": "LOGIN_REQUIRED", "reason": "Sign in to confirm your age"] })
                     == .notPlayable(status: "LOGIN_REQUIRED", reason: "Sign in to confirm your age"), "Age-restricted: the helper, with the account")
        #expect(miss(editing("playabilityStatus") { $0 = ["status": "UNPLAYABLE", "reason": "Join this channel to get access to members-only content"] })?.label == "status_unplayable")
        #expect(miss(editing("playabilityStatus") { $0 = ["status": "ERROR", "reason": "Video unavailable"] })?.label == "status_error")
        #expect(miss(editing("playabilityStatus") { $0["liveStreamability"] = [:] }) == .live)
        #expect(miss(editing("videoDetails") { $0["isLive"] = true }) == .live && miss(editing("videoDetails") { $0["isUpcoming"] = true }) == .live)
        #expect(miss(root(), videoID: "dQw4w9WgXcQ") == .wrongVideo, "An answer for another video")
        #expect(miss(editingFormats { formats in
            formats[0]["signatureCipher"] = "s=AAA&sp=sig&url=" + (formats[0]["url"] as! String); formats[0]["url"] = nil
        }) == .protected, "A cipher needs the player script")
        #expect(miss(editingFormats { $0[0]["url"] = ($0[0]["url"] as! String) + "&n=abcDEF" }) == .protected, "So does an n challenge")
        #expect(miss(editingFormats { $0[0]["url"] = "https://example.com/videoplayback?itag=1" }) == .protected, "Only YouTube's media hosts")
        #expect(miss(editingFormats { $0[0]["targetDurationSec"] = 5 }) == .protected, "A live format")
        #expect(miss(editingFormats { $0.removeAll { ($0["mimeType"] as! String).hasPrefix("audio") } }) == .incomplete, "No separate audio")
        #expect(miss(editingFormats { $0.removeAll() }) == .incomplete, "The muxed file alone is the helper's to choose")
        #expect(miss(editing("videoDetails") { $0["lengthSeconds"] = "0" }) == .malformed)
        if case .miss(.malformed) = InnerTubePlayer.parse(Data("<html>".utf8), videoID: id) {} else { Issue.record("Not JSON"); return }
        let drmOnly = video(editingFormats { formats in for index in formats.indices { formats[index]["drmFamilies"] = ["WIDEVINE"] } })!
        #expect(pick(1080, av1: true, in: drmOnly.formats) == nil, "DRM is never chosen")
        let otf = video(editingFormats { formats in for index in formats.indices where formats[index]["itag"] as? Int == 136 { formats[index]["type"] = "FORMAT_STREAM_TYPE_OTF" } })!
        #expect(!otf.formats.contains { $0.itag == 136 } && pick(1080, av1: false, in: otf.formats) == "134+140", "OTF is skipped, as yt-dlp skips it")
        let gated = video(editing("captions") { captions in
            var renderer = captions["playerCaptionsTracklistRenderer"] as! [String: Any]
            var tracks = renderer["captionTracks"] as! [[String: Any]]
            for index in tracks.indices { tracks[index]["baseUrl"] = (tracks[index]["baseUrl"] as! String) + "&exp=xpe" }
            renderer["captionTracks"] = tracks; captions["playerCaptionsTracklistRenderer"] = renderer
        })!
        #expect(gated.subtitles.isEmpty && gated.originalAutomatic == nil, "Tracks that want a token are left out, as yt-dlp leaves them")

        // Dubbed audio: the original track by its name, the others by language, and each itag's IDs made unique.
        let dubbed = video(editingFormats { formats in
            let standard = formats.first { $0["itag"] as? Int == 140 && $0["isDrc"] == nil }!
            formats.removeAll { ($0["mimeType"] as! String).hasPrefix("audio/mp4") }
            for (track, name, isDefault) in [("en.4", "English (United States) original", true), ("es-US.3", "Spanish (United States)", false), ("fr-FR.3", "French (France)", false)] {
                var copy = standard
                copy["audioTrack"] = ["id": track, "displayName": name, "audioIsDefault": isDefault]
                formats.append(copy)
            }
        })!
        let tracks = dubbed.formats.filter { $0.itag == 140 }
        #expect(Set(tracks.map(\.formatID)) == ["140-0", "140-1", "140-2"] && Set(tracks.compactMap(\.language)) == ["en", "es-US", "fr-FR"])
        #expect(tracks.first { $0.language == "en" }?.languagePreference == 10 && tracks.first { $0.language == "en" }?.formatNote.hasPrefix("English (United States) original (default)") == true)
        func audio(_ language: String?) -> String? {
            InnerTubePlayer.choose(from: dubbed.formats, height: 720, av1: false, lowPower: false, audioLanguage: language)?.audio.language
        }
        #expect(audio(nil) == "en" && audio("original") == "en" && audio("es") == "es-US" && audio("fr") == "fr-FR" && audio("de") == "en",
                     "The original unless a language is asked for; a missing one falls back to the best, which is the original")

        // Codecs, as yt-dlp reads them.
        #expect(InnerTubePlayer.parseCodecs("av01.0.13M.10.0.110.09.16.09.0") == ("av01.0.13M.10.0.110.09.16.09.0", "none", "HDR10"))
        #expect(InnerTubePlayer.parseCodecs("vp09.02.51.10.01.09.16.09.00").dynamicRange == "HDR10" && InnerTubePlayer.parseCodecs("vp9").dynamicRange == nil)
        #expect(InnerTubePlayer.parseCodecs("avc1.42001E, mp4a.40.2") == ("avc1.42001E", "mp4a.40.2", nil) && InnerTubePlayer.parseCodecs("opus") == ("none", "opus", nil))
        #expect(InnerTubePlayer.parseCodecs("") == ("none", "none", nil))

        // The request: no account, and only a well-formed visitor ID.
        let headers = InnerTubePlayer.headers(visitorData: "CgtGakdfclF0NUswUSiHoeXXBg%3D%3D")
        #expect(headers["X-Goog-Visitor-Id"] != nil && headers["Cookie"] == nil && headers["Authorization"] == nil && headers["X-YouTube-Client-Name"] == "101")
        #expect(InnerTubePlayer.headers(visitorData: "a b\r\nCookie: x").keys.contains("X-Goog-Visitor-Id") == false)
        let body = try! JSONSerialization.jsonObject(with: InnerTubePlayer.body(videoID: id)) as! [String: Any]
        #expect(body["videoId"] as? String == id && ((body["context"] as? [String: Any])?["client"] as? [String: Any])?["clientName"] as? String == "VISIONOS"
                     && body["contentCheckOk"] as? Bool == true)
    }
}
