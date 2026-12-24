import Foundation
import Testing
import TubeCore

/// The native player request: the recorded response parses to what the helper printed for the same video, and every answer it can't vouch for
/// is a miss (the resolve then goes to the helper).
@Suite struct InnerTubePlayerTests {
    let id = RecordedAnswer.videoID, recorded: RecordedAnswer, video: InnerTubePlayer.Video
    init() throws {
        recorded = try RecordedAnswer()
        video = try #require(try recorded.video(), "the recorded response parses")
    }

    // MARK: What the helper printed for it (visionos, lean, --format-sort res:1080)

    @Test func itsFormatsHaveTheHelpersIDsNotesAndLanguages() throws {
        #expect(video.title.hasPrefix("How to stay calm") && video.channel == "TED" && video.channelID == "UCAuUUnT6oDeKwE6v1NGQxug"
                && video.duration == 740 && video.viewCount ?? 0 > 0)
        #expect(video.formats.map(\.formatID) == ["139", "251-drc", "140-drc", "251", "140", "160", "134", "136", "247", "398"],
                "worst first, as yt-dlp lists them: audio, then even volume before the standard")
        let drc = try #require(video.formats.first { $0.formatID == "140-drc" })
        #expect(drc.formatNote == "medium, DRC" && drc.language == "en" && drc.languagePreference == -1 && drc.ext == "m4a" && drc.vcodec == "none",
                "audio takes the original caption's language, as yt-dlp sets it")
        let hd = try #require(video.formats.first { $0.formatID == "136" })
        #expect(hd.formatNote == "720p" && hd.vcodec == "avc1.4D401F" && hd.acodec == "none" && hd.dynamicRange == "SDR" && hd.fps == 25
                && hd.indexRange != nil && hd.initRange?.start == 0 && hd.contentLength ?? 0 > 0 && hd.language == nil)
    }

    private func pick(_ height: Int, av1: Bool, lowPower: Bool = false, language: String? = nil, even: Bool = false, in formats: [InnerTubePlayer.Format]? = nil) -> String? {
        InnerTubePlayer.choose(from: formats ?? video.formats, height: height, av1: av1, lowPower: lowPower, audioLanguage: language, evenVolume: even)
            .map { "\($0.video.formatID)+\($0.audio.formatID)" }
    }

    @Test func thePicksAreTheHelpers() {
        #expect(pick(1080, av1: true) == "398+140", "AV1 at the same size and rate wins")
        #expect(pick(1080, av1: false) == "136+140" && pick(480, av1: false) == "134+140" && pick(100, av1: false) == "160+140",
                "the largest under the ceiling; above it only when nothing fits")
        #expect(pick(1080, av1: false, even: true) == "136+140-drc" && pick(1080, av1: false, lowPower: true) == "136+140")
        #expect(pick(1080, av1: false, language: "fr") == "136+140", "no French track: the standard m4a")
    }

    // MARK: The reply, the helper's three lines

    private func line(_ index: Int, of video: InnerTubePlayer.Video) throws -> Data {
        let choice = try #require(InnerTubePlayer.choose(from: video.formats, height: 1080, av1: false, lowPower: false, audioLanguage: nil))
        let lines = try #require(InnerTubePlayer.helperReply(video, choice: choice)).split(separator: UInt8(ascii: "\n"))
        try #require(lines.count == 3)
        return Data(lines[index])
    }
    private func line(_ index: Int) throws -> Data { try line(index, of: video) }
    private func stream(of video: InnerTubePlayer.Video) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: line(0, of: video)) as? [String: Any]) }
    private func stream() throws -> [String: Any] { try stream(of: video) }

    @Test func theFirstLineIsTheStream() throws {
        let stream = try stream()
        #expect(stream["title"] as? String == video.title && stream["webpage_url"] as? String == "https://www.youtube.com/watch?v=\(id)"
                && stream["height"] as? Int == 720 && stream["vcodec"] as? String == "avc1.4D401F" && stream["acodec"] as? String == "mp4a.40.2"
                && stream["url"] == nil && stream["duration"] as? Double == 740)
        let requested = try #require(stream["requested_formats"] as? [[String: Any]])
        #expect(requested.map { $0["format_id"] as? String } == ["136", "140"] && requested.allSatisfy { ($0["url"] as? String)?.hasPrefix("https://") == true })
    }

    @Test func itsCaptionsAreTheCreatorsAndTheSpokenLanguages() throws {
        let stream = try stream()
        let subtitles = try #require(stream["subtitles"] as? [String: [[String: Any]]]), automatic = try #require(stream["automatic_captions"] as? [String: [[String: Any]]])
        #expect(Set(subtitles.keys) == ["ar", "zh-TW"] && subtitles["ar"]?.first?["name"] as? String == "Arabic", "the creator's tracks, by vssId")
        #expect(Array(automatic.keys) == ["en-orig"] && automatic["en-orig"]?.first?["name"] as? String == "English (Original)",
                "only the spoken language's automatic track, as feathertube_captions.py leaves it")
        let address = try #require(automatic["en-orig"]?.first?["url"] as? String), caption = try #require(URLComponents(string: address))
        let asked = try #require(caption.queryItems)
        #expect(caption.host == "www.youtube.com" && asked.contains(URLQueryItem(name: "fmt", value: "vtt"))
                && !asked.contains { $0.name == "xosf" } && asked.contains(URLQueryItem(name: "kind", value: "asr")))
    }

    @Test func theSecondLineIsItsStoryboards() throws {
        let boards = try #require(JSONSerialization.jsonObject(with: line(1)) as? [[String: Any]])
        #expect(boards.map { $0["width"] as? Int } == [48, 79, 159] && boards.allSatisfy { $0["format_note"] as? String == "storyboard" })
        let sheets = try #require(boards.last?["fragments"] as? [[String: Any]]), first = try #require(sheets.first?["url"] as? String)
        #expect(sheets.count == 6 && first.contains("storyboard3_L2/M0.jpg") && first.hasSuffix("&sigh=rs$TEST"), "150 frames at 5×5 a sheet, level 2's URL")
        #expect(abs(sheets.compactMap { $0["duration"] as? Double }.reduce(0, +) - 740) < 0.001)

        let data = try recorded.data
        let widest = try #require(InnerTubePlayer.storyboard(inPlayerResponse: data, videoID: id))
        #expect(widest.sheets.count == 6 && widest.columns == 5)
        #expect(InnerTubePlayer.storyboard(inPlayerResponse: data, videoID: id, maxWidth: 100)?.columns == 10, "the widest under the limit")
        #expect(InnerTubePlayer.storyboard(inPlayerResponse: data, videoID: "dQw4w9WgXcQ") == nil, "for this video only")
    }

    @Test func theThirdLineFeedsTheLadderTheHelpersDid() throws {
        let renditions = try JSONDecoder().decode([AdaptiveVideoFormat].self, from: line(2))
        #expect(renditions.count == video.formats.count)
        let ladder = AdaptiveVideoFormat.ladder(from: renditions, width: 1280, height: 720, codec: "avc1.4D401F", frameRate: 25, lowPower: false)
        #expect(ladder.compactMap(\.height) == [360, 144])
        #expect(AdaptiveVideoFormat.bestListeningAudio(in: renditions)?.format_id == "140")
    }

    // MARK: What it can't vouch for goes to the helper

    @Test func aVideoThatIsntPlainlyPlayableIsAMiss() throws {
        func refused(_ status: String, _ reason: String) -> RecordedAnswer { recorded.with("playabilityStatus") { $0 = ["status": status, "reason": reason] } }
        let bot = refused("LOGIN_REQUIRED", "Sign in to confirm you’re not a bot")
        #expect(try bot.miss() == .botCheck(visitorData: nil))
        #expect(try bot.with("responseContext") { $0["visitorData"] = "CgtGakdfclF0NUswUSiHoeXXBg%3D%3D" }.miss()
                == .botCheck(visitorData: "CgtGakdfclF0NUswUSiHoeXXBg=="), "the check hands out the visitor ID to ask again with")
        #expect(try refused("LOGIN_REQUIRED", "Sign in to confirm your age").miss()
                == .notPlayable(status: "LOGIN_REQUIRED", reason: "Sign in to confirm your age"), "the helper, with the account")
        #expect(try refused("UNPLAYABLE", "Join this channel to get access to members-only content").miss()?.label == "status_unplayable")
        #expect(try refused("ERROR", "Video unavailable").miss()?.label == "status_error")
        #expect(try recorded.with("playabilityStatus") { $0["liveStreamability"] = [:] }.miss() == .live)
        for flag in ["isLive", "isUpcoming"] { #expect(try recorded.with("videoDetails") { $0[flag] = true }.miss() == .live, "\(flag)") }
        #expect(try recorded.miss(for: "dQw4w9WgXcQ") == .wrongVideo, "an answer for another video")
        #expect(try recorded.with("videoDetails") { $0["lengthSeconds"] = "0" }.miss() == .malformed)
        guard case .miss(.malformed) = InnerTubePlayer.parse(Data("<html>".utf8), videoID: id) else { Issue.record("a page isn't an answer"); return }
    }

    @Test func aFormatThatNeedsMoreThanItsAddressIsAMiss() throws {
        func changed(_ change: (_ format: inout [String: Any], _ address: String) -> Void) throws -> InnerTubePlayer.Miss? {
            try recorded.withFormats { formats in
                let address = try #require(formats[0]["url"] as? String)
                change(&formats[0], address)
            }.miss()
        }
        #expect(try changed { $0["signatureCipher"] = "s=AAA&sp=sig&url=" + $1; $0["url"] = nil } == .protected, "a cipher needs the player script")
        #expect(try changed { $0["url"] = $1 + "&n=abcDEF" } == .protected, "so does an n challenge")
        #expect(try changed { format, _ in format["url"] = "https://example.com/videoplayback?itag=1" } == .protected, "only YouTube's media hosts")
        #expect(try changed { format, _ in format["targetDurationSec"] = 5 } == .protected, "a live format")
        #expect(try recorded.withFormats { $0.removeAll { ($0["mimeType"] as? String)?.hasPrefix("audio") == true } }.miss() == .incomplete, "no separate audio")
        #expect(try recorded.withFormats { $0.removeAll() }.miss() == .incomplete, "the muxed file alone is the helper's to choose")
    }

    // MARK: What's left out, and what's told apart

    @Test func whatCannotPlayIsNeverPicked() throws {
        let locked = try #require(try recorded.withFormats { for index in $0.indices { $0[index]["drmFamilies"] = ["WIDEVINE"] } }.video())
        #expect(pick(1080, av1: true, in: locked.formats) == nil, "DRM")
        let otf = try #require(try recorded.withFormats { for index in $0.indices where $0[index]["itag"] as? Int == 136 { $0[index]["type"] = "FORMAT_STREAM_TYPE_OTF" } }.video())
        #expect(!otf.formats.contains { $0.itag == 136 } && pick(1080, av1: false, in: otf.formats) == "134+140", "OTF is skipped, as yt-dlp skips it")
    }

    /// Passed over here, and marked as yt-dlp marks it for whoever picks from the reply.
    @Test func aPictureMuchShorterThanTheVideoIsPassedOver() throws {
        let cut = try #require(try recorded.withFormats { for index in $0.indices where $0[index]["itag"] as? Int == 136 { $0[index]["approxDurationMs"] = "200000" } }.video())
        #expect(pick(1080, av1: false, in: cut.formats) == "134+140")
        let whole = try JSONDecoder().decode([AdaptiveVideoFormat].self, from: line(2)), marked = try JSONDecoder().decode([AdaptiveVideoFormat].self, from: line(2, of: cut))
        #expect(marked.first { $0.format_id == "136" }?.format_note == "720p, DAMAGED")
        #expect(VideoQuality.available(in: whole, allowAV1: false) == [720, 360, 144] && VideoQuality.available(in: marked, allowAV1: false) == [360, 144])
    }

    private func withCaptions(_ change: (_ tracks: inout [[String: Any]]) throws -> Void) throws -> InnerTubePlayer.Video {
        let answer = try recorded.with("captions") { captions in
            var renderer = try #require(captions["playerCaptionsTracklistRenderer"] as? [String: Any]), tracks = try #require(renderer["captionTracks"] as? [[String: Any]])
            try change(&tracks)
            renderer["captionTracks"] = tracks; captions["playerCaptionsTracklistRenderer"] = renderer
        }
        return try #require(try answer.video())
    }

    @Test func captionsThatWantATokenAreLeftOut() throws {
        let gated = try withCaptions { tracks in
            for index in tracks.indices { tracks[index]["baseUrl"] = try #require(tracks[index]["baseUrl"] as? String) + "&exp=xpe" }
        }
        #expect(gated.subtitles.isEmpty && gated.automatic.isEmpty, "as yt-dlp leaves them")
    }

    @Test func eachSpokenLanguageKeepsItsAutomaticCaptions() throws {
        let dubbed = try withCaptions { tracks in
            var spanish = try #require(tracks.last)
            spanish["vssId"] = "a.es"; spanish["languageCode"] = "es"; spanish["name"] = ["simpleText": "Spanish (auto-generated)"]
            tracks.insert(spanish, at: 0)
        }
        #expect(dubbed.automatic.map(\.key) == ["es-orig", "en-orig"], "whichever YouTube lists first")
        #expect(dubbed.formats.allSatisfy { $0.language == nil }, "audio that doesn't say isn't taken for either")
        let written = try #require(stream(of: dubbed)["automatic_captions"] as? [String: Any])
        #expect(Set(written.keys) == ["en-orig", "es-orig"])
    }

    /// The original track by its name, the others by language, and each itag's IDs made unique.
    @Test func dubbedAudioIsTheOriginalUnlessALanguageIsAskedFor() throws {
        let answer = try recorded.withFormats { formats in
            // Required further down: inside a closure, Swift 6.4 would run the one given to `#require` here in place of the next.
            let standard = formats.first { $0["itag"] as? Int == 140 && $0["isDrc"] == nil }
            formats.removeAll { ($0["mimeType"] as? String)?.hasPrefix("audio/mp4") == true }
            for (track, name, isDefault) in [("en.4", "English (United States) original", true), ("es-US.3", "Spanish (United States)", false), ("fr-FR.3", "French (France)", false)] {
                var dub = try #require(standard)
                dub["audioTrack"] = ["id": track, "displayName": name, "audioIsDefault": isDefault]
                formats.append(dub)
            }
        }
        let dubbed = try #require(try answer.video()), tracks = dubbed.formats.filter { $0.itag == 140 }
        #expect(Set(tracks.map(\.formatID)) == ["140-0", "140-1", "140-2"] && Set(tracks.compactMap(\.language)) == ["en", "es-US", "fr-FR"])
        let original = try #require(tracks.first { $0.language == "en" })
        #expect(original.languagePreference == 10 && original.formatNote.hasPrefix("English (United States) original (default)"))
        func audio(_ language: String?) -> String? {
            InnerTubePlayer.choose(from: dubbed.formats, height: 720, av1: false, lowPower: false, audioLanguage: language)?.audio.language
        }
        #expect(audio(nil) == "en" && audio("original") == "en" && audio("es") == "es-US" && audio("fr") == "fr-FR")
        #expect(audio("de") == "en", "a missing one falls back to the best, which is the original")
    }

    @Test func codecsAreReadAsTheHelperReadsThem() {
        #expect(InnerTubePlayer.parseCodecs("av01.0.13M.10.0.110.09.16.09.0") == ("av01.0.13M.10.0.110.09.16.09.0", "none", "HDR10"))
        #expect(InnerTubePlayer.parseCodecs("vp09.02.51.10.01.09.16.09.00").dynamicRange == "HDR10" && InnerTubePlayer.parseCodecs("vp9").dynamicRange == nil)
        #expect(InnerTubePlayer.parseCodecs("avc1.42001E, mp4a.40.2") == ("avc1.42001E", "mp4a.40.2", nil) && InnerTubePlayer.parseCodecs("opus") == ("none", "opus", nil))
        #expect(InnerTubePlayer.parseCodecs("") == ("none", "none", nil))
    }

    /// No account, and only a well-formed visitor ID.
    @Test func whatItAsksWith() throws {
        let headers = InnerTubePlayer.headers(visitorData: "CgtGakdfclF0NUswUSiHoeXXBg%3D%3D")
        #expect(headers["X-Goog-Visitor-Id"] != nil && headers["Cookie"] == nil && headers["Authorization"] == nil && headers["X-YouTube-Client-Name"] == "101")
        #expect(InnerTubePlayer.headers(visitorData: "a b\r\nCookie: x")["X-Goog-Visitor-Id"] == nil)
        let body = try #require(JSONSerialization.jsonObject(with: InnerTubePlayer.body(videoID: id)) as? [String: Any])
        #expect(body["videoId"] as? String == id && ((body["context"] as? [String: Any])?["client"] as? [String: Any])?["clientName"] as? String == "VISIONOS"
                && body["contentCheckOk"] as? Bool == true)
    }
}
