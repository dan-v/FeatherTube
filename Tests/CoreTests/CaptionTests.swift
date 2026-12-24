import Testing
@testable import TubeCore

@Suite struct WebVTTTests {
    @Test func readsWhatYouTubeServes() {
        let cues = WebVTT.parse("""
        WEBVTT
        Kind: captions
        Language: en

        00:00:01.000 --> 00:00:03.500 align:start position:0%
        Hello <c>world</c> &amp; friends

        00:00:03.500 --> 00:00:03.510
        Hello world & friends

        1:02.000 --> 1:04.250
        Line one
        <00:01:03.000><c>line</c><00:01:03.500><c> two</c>

        00:00:00.500 --> 00:00:00.400
        Backwards

        garbage --> line
        """)
        // The near-zero transition cue, the reversed one and the malformed line are dropped; tags and entities are gone.
        #expect(cues == [CaptionCue(start: 1, end: 3.5, text: "Hello world & friends"), CaptionCue(start: 62, end: 64.25, text: "Line one\nline two")])
    }

    let spaced = [CaptionCue(start: 1, end: 3.5, text: "one"), CaptionCue(start: 62, end: 64.25, text: "two")]
    /// Auto captions overlap: a long line stays under a short one.
    let overlapping = [CaptionCue(start: 0, end: 10, text: "long"), CaptionCue(start: 2, end: 4, text: "short")]

    @Test func aCueShowsFromItsStartUntilItsEnd() {
        #expect(WebVTT.active(in: spaced, at: 0.5) == nil)
        #expect(WebVTT.active(in: spaced, at: 1)?.text == "one")
        #expect(WebVTT.active(in: spaced, at: 3.5) == nil)
        #expect(WebVTT.active(in: spaced, at: 63)?.text == "two")
        #expect(WebVTT.active(in: spaced, at: 100) == nil)
        #expect(WebVTT.active(in: spaced, at: .nan) == nil)
    }

    @Test func theNewestCoveringCueWins() {
        #expect(WebVTT.active(in: overlapping, at: 3)?.text == "short")
        #expect(WebVTT.active(in: overlapping, at: 5)?.text == "long")
    }

    @Test func theNextChangeIsAnEndOrAStart() {
        #expect(WebVTT.nextChange(in: spaced, after: 0) == 1)
        #expect(WebVTT.nextChange(in: spaced, after: 1) == 3.5)
        #expect(WebVTT.nextChange(in: spaced, after: 3.5) == 62)
        #expect(WebVTT.nextChange(in: spaced, after: 64.25) == nil)
        #expect(WebVTT.nextChange(in: overlapping, after: 0) == 2)
        #expect(WebVTT.nextChange(in: overlapping, after: 2) == 4)
        #expect(WebVTT.nextChange(in: overlapping, after: 4) == 10)
        #expect(WebVTT.nextChange(in: [], after: 0) == nil)
        #expect(WebVTT.nextChange(in: spaced, after: .nan) == nil)
    }

    /// Going from change to change shows exactly what looking every few milliseconds would.
    @Test func noChangeIsMissed() {
        let cues = overlapping + [CaptionCue(start: 10, end: 12, text: "next"), CaptionCue(start: 11, end: 11.5, text: "inside"), CaptionCue(start: 14, end: 15, text: "after a gap")]
        var time = 0.0, shown = WebVTT.active(in: cues, at: 0)?.text, change = WebVTT.nextChange(in: cues, after: 0)
        while time < 16 {
            time += 0.004
            while let next = change, next <= time { shown = WebVTT.active(in: cues, at: next)?.text; change = WebVTT.nextChange(in: cues, after: next) }
            #expect(shown == WebVTT.active(in: cues, at: time)?.text, "at \(time)")
        }
    }
}

/// The system's caption setting on a profile that never chose. Everything is passed in, nothing read from this Mac.
@Suite struct SystemCaptionTests {
    func choice(_ display: SystemCaptionDisplay, ids: [String] = ["en", "fr", "auto:de"], captions: [String] = [], languages: [String] = ["en-US"], spoken: String?) -> String? {
        CaptionPreference.systemChoice(display: display, ids: ids, captionLanguages: captions, preferredLanguages: languages, spokenLanguage: spoken)
    }

    @Test func forcedOnlyShowsNothing() { #expect(choice(.forcedOnly, spoken: "de") == nil) }

    @Test func alwaysOnPrefersTheCaptionSettingsLanguageThenTheMacs() {
        #expect(choice(.alwaysOn, spoken: "en") == "en")
        #expect(choice(.alwaysOn, captions: ["fr"], spoken: "en") == "fr")
        #expect(choice(.alwaysOn, languages: ["ja"], spoken: "de") == "en")   // nothing you read: the creator's first
        #expect(choice(.alwaysOn, ids: [], spoken: "en") == nil)
    }

    @Test func automaticIsOnlyForALanguageYouDontRead() {
        #expect(choice(.automatic, spoken: "en") == nil)
        #expect(choice(.automatic, spoken: "en-GB") == nil)
        #expect(choice(.automatic, spoken: nil) == nil)
        #expect(choice(.automatic, captions: ["de"], spoken: "de") == nil)
        #expect(choice(.automatic, spoken: "de") == "en")
        #expect(choice(.automatic, ids: ["auto:de", "auto:en"], spoken: "de") == "auto:en")
        #expect(choice(.automatic, ids: ["auto:de"], spoken: "de") == nil)   // captions in the language you don't follow
    }
}

@Suite struct CaptionAppearanceTests {
    let system = CaptionAppearance.System(fontName: ".AppleSystemUIFontMedium", scale: 1, text: .white, background: .clear,
                                          window: .black(0.5), windowRadius: 8, edge: CaptionAppearance.Edge.none)

    @Test func untouchedSettingsKeepTheAppsLook() { #expect(CaptionAppearance.resolve(user: system, default: system) == .standard) }

    @Test func onlyWhatYouChangedComesThrough() {
        var large = system
        large.scale = 1.5; large.text = .init(red: 1, green: 1, blue: 0, alpha: 1); large.edge = .outline; large.fontName = "Menlo-Regular"
        let look = CaptionAppearance.resolve(user: large, default: system)
        #expect(look.scale == 1.5 && look.text.blue == 0 && look.edge == .outline && look.fontName == "Menlo-Regular")
        #expect(look.window == CaptionAppearance.standard.window && look.background == .clear)
    }

    @Test func aClearWindowAndSolidLinesComeThrough() {
        var classic = system
        classic.window = .clear; classic.background = .black(1)
        let look = CaptionAppearance.resolve(user: classic, default: system)
        #expect(look.window == .clear && look.background == .black(1))
    }

    @Test func textGrowsWithThePicture() {
        #expect(CaptionAppearance.standard.fontSize(forHeight: 900) == 30)
        #expect(CaptionAppearance.standard.fontSize(forHeight: 0) == 13)
    }
}
