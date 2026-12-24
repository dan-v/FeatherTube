import CoreGraphics
import CoreImage
import Foundation
import Synchronization
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// What the app makes of YouTube's answer for a video.
@MainActor @Suite struct StreamTests {
    func stream(_ json: String, formats: String = "[]") throws -> FeatherTube.Stream {
        var stream = try JSONDecoder().decode(FeatherTube.Stream.self, from: Data(json.utf8))
        stream.formatSummaries = try JSONDecoder().decode([AdaptiveVideoFormat].self, from: Data(formats.utf8))
        return stream
    }

    @Test func aShortIsKnownByItsAddressOrItsShape() throws {
        #expect(try stream(#"{"title":"Explicit","webpage_url":"https://www.youtube.com/shorts/00000000001"}"#).isShort)
        #expect(try stream(#"{"title":"Portrait","duration":180}"#, formats: #"[{"width":360,"height":640,"vcodec":"avc1"}]"#).isShort)
        #expect(try !stream(#"{"title":"Landscape","duration":60}"#, formats: #"[{"width":640,"height":360,"vcodec":"avc1"}]"#).isShort)
        #expect(try !stream(#"{"title":"Long portrait","duration":181,"width":360,"height":640}"#).isShort)
    }

    @Test func aBadChapterOrCaptionDoesNotFailTheVideo() throws {
        let odd = try stream(#"{"title": "Odd", "duration": 100, "chapters": [{"start_time": 0}, {"start_time": 10, "title": "Two"}, {"start_time": 20, "title": "Three"}], "subtitles": {"en": [{"ext": "vtt", "url": ""}], "fr": [{"ext": "vtt", "url": "https://example.invalid/fr.vtt", "name": "French"}], "de": [{"ext": "vtt"}]}}"#)
        #expect(odd.captionTracks.map(\.id) == ["fr"])
        #expect(VideoChapters((odd.chapters ?? []).map { ($0.start_time, $0.title ?? "") }, duration: odd.duration).chapters.map(\.title) == ["Two", "Three"])
    }

    /// With the Mac's captions on Automatic: the creator's for someone who doesn't follow the audio that plays, and nothing for a video
    /// that doesn't say what's spoken.
    @Test func automaticCaptionsGoByTheAudioThatPlays() throws {
        func video(playing: Int = 0, _ sounds: String...) throws -> FeatherTube.Stream {
            let captions = #""subtitles":{"en":[{"ext":"vtt","url":"https://example.invalid/en"}]},"automatic_captions":{"de-orig":[{"ext":"vtt","url":"https://example.invalid/de"}],"es-orig":[{"ext":"vtt","url":"https://example.invalid/es"}]}"#
            let formats = sounds.enumerated().map { #"{"url":"https://example.invalid/\#($0)","format_id":"140-\#($0)","vcodec":"none"\#($1)}"# }
            return try stream(#"{"title":"","requested_formats":[{"url":"https://example.invalid/picture","vcodec":"avc1"},{"url":"https://example.invalid/\#(playing)","vcodec":"none"}],\#(captions)}"#,
                              formats: "[" + formats.joined(separator: ",") + "]")
        }
        func shown(_ stream: FeatherTube.Stream, to reader: String) -> String? {
            CaptionPreference.systemChoice(display: .automatic, ids: stream.captionTracks.map(\.id), captionLanguages: [], preferredLanguages: [reader], spokenLanguage: stream.spokenLanguage)
        }
        let ordinary = try video(#","language":"de","language_preference":-1"#)
        #expect(ordinary.spokenLanguage == "de" && shown(ordinary, to: "en-US") == "en" && shown(ordinary, to: "de-DE") == nil)
        let silent = try video("")
        #expect(silent.spokenLanguage == nil && shown(silent, to: "en-US") == nil)
        // Dubbed: the audio that plays, whichever is the original.
        let sounds = [#","language":"de","language_preference":10"#, #","language":"es","language_preference":-1"#]
        for (playing, spoken) in ["de", "es"].enumerated() {
            let dubbed = try video(playing: playing, sounds[0], sounds[1])
            #expect(dubbed.spokenLanguage == spoken && shown(dubbed, to: "en") == "en" && shown(dubbed, to: spoken) == nil)
            #expect(dubbed.captionTracks.map(\.id) == ["en", "auto:\(spoken)-orig"], "in the words that are heard")
        }
    }

    /// YouTube lists the dubs of a video in any order, and they're numbered as listed: an answer from later can have them the other way round.
    @Test func aChosenDubIsTheSameInTheNextAnswer() throws {
        func answer(_ languages: String...) throws -> FeatherTube.Stream {
            let sounds = languages.enumerated().map { #"{"url":"https://example.invalid/\#($1)","format_id":"140-\#($0)","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","language":"\#($1)"}"# }
            let picture = #"{"url":"https://example.invalid/picture","format_id":"136","ext":"mp4","vcodec":"avc1.4d401f","acodec":"none","width":1280,"height":720}"#
            return try stream(#"{"title":""}"#, formats: "[" + (sounds + [picture]).joined(separator: ",") + "]")
        }
        let first = try answer("en", "es", "es-desc"), later = try answer("es-desc", "es", "en")
        for language in ["en", "es", "es-desc"] {
            let chosen = try #require(first.audioChoices.first { $0.format.language == language }).id
            #expect([first, later].map { $0.selecting(height: 720, av1: false, audioID: chosen)?.requested_formats?.last?.url.lastPathComponent } == [language, language])
        }
        #expect(later.selecting(height: 720, av1: false, audioID: "es")?.requested_formats?.last?.format_id == "140-1")
    }

    /// Another quality or dub picks from what's listed: a picture that ends partway is there for want of a whole one, and only then.
    @Test func aPictureCutShortIsTheLastChosen() throws {
        func chosen(_ notes: String...) throws -> Int? {
            let pictures = zip([1080, 720], notes).map { height, note in
                #"{"url":"https://example.invalid/\#(height)","ext":"mp4","vcodec":"avc1.4d401f","acodec":"none","width":\#(height * 16 / 9),"height":\#(height),"format_note":"\#(note)"}"#
            }
            return try stream(#"{"title":"","requested_formats":[{"url":"https://example.invalid/sound","vcodec":"none","acodec":"mp4a.40.2"}]}"#,
                              formats: "[" + pictures.joined(separator: ",") + "]").selecting(height: 1080, av1: false, audioID: nil)?.height
        }
        #expect(try chosen("1080p", "720p") == 1080 && chosen("1080p, DAMAGED", "720p") == 720 && chosen("1080p, DAMAGED", "720p, DAMAGED") == 1080)
    }

    /// An address that has run out can only be refused, so its stream is as good as unknown.
    @Test func aStreamPastItsTimeIsntHandedOut() {
        let cache = StreamCache(networkSince: { .distantPast }), now = Date()
        cache.keep(.minute(), for: "good", until: now + 60)
        cache.restore(.minute(), for: "restored", until: now - 1)
        #expect(cache["good"] != nil && cache["restored"] == nil)
        cache.keep(.minute(), for: "gone", until: now - 1)
        #expect(cache["good"] != nil && cache["gone"] == nil)
    }

    /// Nor is one signed for the address the Mac had on another network. The next answer says whether that's still its address.
    @Test func aStreamFromAnotherNetworkIsntHandedOut() throws {
        func signed(for viewer: String) throws -> FeatherTube.Stream {
            try stream(#"{"title":"","requested_formats":[{"url":"https://rr1---sn-test.googlevideo.com/videoplayback?ip=\#(viewer)"}]}"#)
        }
        let network = Mutex(Date.distantPast), later = Date() + 3600
        let cache = StreamCache(networkSince: { network.withLock { $0 } })
        cache.keep(try signed(for: "192.0.2.1"), for: "home", until: later)
        cache.restore(try signed(for: "192.0.2.1"), for: "restored", until: later)
        #expect(cache["home"] != nil && cache["restored"] != nil)
        network.withLock { $0 = Date() }
        #expect(cache["home"] == nil && cache["restored"] == nil)
        cache.keep(try signed(for: "198.51.100.7"), for: "away", until: later)
        #expect(cache["away"] != nil && cache["home"] == nil && cache["restored"] == nil)
        network.withLock { $0 = Date() + 1 }
        cache.keep(try signed(for: "192.0.2.1"), for: "back", until: later)
        #expect(cache["home"] != nil && cache["restored"] != nil && cache["away"] == nil)
    }

    /// A look-ahead that fails for one video doesn't hold back every other.
    @Test func aPrivateOrRemovedVideoIsItsOwnFailure() {
        #expect(PlaybackPrefetch.failsOnlyThisVideo(AppFailure(message: "ERROR: [youtube] privateVid1: Private video. If the owner of this video has granted you access, please sign in.")))
        #expect(PlaybackPrefetch.failsOnlyThisVideo(AppFailure(message: "ERROR: [youtube] removedVid1: Video unavailable. This video has been removed by the uploader")))
        #expect(!PlaybackPrefetch.failsOnlyThisVideo(AppFailure(message: "YouTube didn’t answer. Try again.")))
        #expect(!PlaybackPrefetch.failsOnlyThisVideo(URLError(.notConnectedToInternet)))
    }

    /// The first read of a video's index, by how long the video is.
    @Test(arguments: [(180.0, 8_192), (3_600, 49_152), (.greatestFiniteMagnitude, 65_536), (.infinity, 8_192)])
    func theFirstReadGrowsWithTheLength(duration: Double, bytes: Int) {
        #expect(MediaIndexLoader.initialPrefixBytes(duration: duration) == bytes)
    }

    @Test func aCancelledReadIsNotAReasonToTryAnotherWay() async {
        await #expect(throws: CancellationError.self) { let _: String? = try await Resolver().direct("test_cancellation") { throw CancellationError() } }
    }

    /// The glow behind the video: the frame on screen reduced to 16 × 9, each cell its part of the picture.
    @Test func theGlowsCellsAreTheirPartOfThePicture() throws {
        let width = 1920, height = 1080
        // Red on the left half and blue on the right, a white dot every 7 px as noise.
        var pixels = [UInt32](repeating: 0, count: width * height)   // BGRA, little-endian: 0xAARRGGBB
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = x % 7 == 0 && y % 7 == 0 ? 0xFFFF_FFFF : x < width / 2 ? 0xFFFF_0000 : 0xFF00_00FF } }
        let picture = pixels.withUnsafeBytes { CIImage(bitmapData: Data($0), bytesPerRow: width * 4, size: CGSize(width: width, height: height), format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) }
        let small = try #require(AmbientSampler.reduced(picture))
        #expect(small.extent.integral == CGRect(x: 0, y: 0, width: 16, height: 9))
        var cells = [UInt8](repeating: 0, count: 16 * 9 * 4)
        CIContext().render(small, toBitmap: &cells, rowBytes: 16 * 4, bounds: CGRect(x: 0, y: 0, width: 16, height: 9), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        for y in 0..<9 { for x in [0, 3, 12, 15] {
            let cell = (y * 16 + x) * 4, red = cells[cell], blue = cells[cell + 2]
            #expect(x < 8 ? red > 200 && blue < 60 : blue > 200 && red < 60, "cell \(x),\(y): red \(red), blue \(blue)")
        } }
    }
}

/// The JavaScript that unlocks a stream's addresses, with stand-ins for the script.
@Suite struct SolverTests {
    let script = PlayerScripts.Current(version: "test", signatureTimestamp: 1, folder: TestMedia.folder)

    /// It holds the solver's queue for good, as a script that hangs would: the warm-up's call as well as a video's.
    @Test(arguments: [["x"], []]) func aSolveThatNeverReturnsTimesOutAndTurnsTheSolverOff(n: [String]) async throws {
        let solver = Solver(testJob: { _, _, _ in Thread.sleep(forTimeInterval: 3600); throw Solver.Failure(reason: "never") })
        let began = ContinuousClock.now
        await #expect { try await solver.solve(script, n: n, sig: [], timeout: 0.05) } throws: { ($0 as? Solver.Failure)?.reason == "timeout" }
        #expect(ContinuousClock.now - began < .seconds(10) && solver.stuck)
        await #expect { try await solver.solve(script, n: ["x"], sig: []) } throws: { ($0 as? Solver.Failure)?.reason == "stuck" }
    }

    /// A busy Mac, or one that slept meanwhile, can hold a solve past its time: the solver is off until it ends, not for good.
    @MainActor @Test func aLateSolveTurnsTheSolverOffUntilItEnds() async throws {
        let ends = DispatchSemaphore(value: 0)
        let solver = Solver(testJob: { _, n, _ in
            if n == ["late"] { ends.wait() }
            return Solver.Answer(solutions: .init(), seconds: 0.01)
        })
        await #expect { try await solver.solve(script, n: ["late"], sig: [], timeout: 0.05) } throws: { ($0 as? Solver.Failure)?.reason == "timeout" }
        #expect(solver.stuck)
        ends.signal()
        await until({ !solver.stuck })
        #expect(try await solver.solve(script, n: ["x"], sig: [], timeout: 10).seconds == 0.01)
    }

    /// Only what the solver makes of a player says the player is one it can't read.
    @Test func aFileThatIsntThereIsntThePlayersFault() async {
        await #expect { try await Solver.preprocess(script, with: "", to: script.preprocessed) } throws: { !($0 is Solver.Failure) }
    }

    @Test func anAnswerInTimeIsTheAnswer() async throws {
        let solver = Solver(testJob: { _, _, _ in Solver.Answer(solutions: .init(), seconds: 0.01) })
        #expect(try await solver.solve(script, n: ["x"], sig: [], timeout: 10).seconds == 0.01 && !solver.stuck)
    }

    @MainActor @Test func onlyAClicksResolverIsUrgentFromTheStart() {
        let click = Resolver(); click.qualityOfService = .userInitiated
        #expect(click.urgency.isRaised && !Resolver().urgency.isRaised)
    }
}
