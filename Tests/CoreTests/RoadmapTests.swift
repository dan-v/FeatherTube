import Foundation
import Testing
import TubeCore

@Suite struct RoadmapTests {
    @Test func roadmapRegressions() {
        let video = FeedVideo(id: "00000000001", title: "Fixture", channelID: "UC0000000000000000000000", channelTitle: "Fixture", duration: 120, timestamp: nil)
        var state = PlaybackState()
        state.recordWatch(video, seconds: 108, settled: false)
        #expect(!state.isWatched(video.id) && state.resumePosition(for: video.id) == 108)
        state.recordWatch(video, seconds: 40, settled: false)
        state.recordWatch(video, seconds: 40)
        #expect(!state.isWatched(video.id) && state.resumePosition(for: video.id) == 40)
        state.recordWatch(video, seconds: 108)
        #expect(state.isWatched(video.id))
        var legacy = PlaybackState(history: [WatchRecord(video: video, seconds: 108, completed: false)])
        #expect(legacy.isWatched(video.id)); legacy.markUnwatched(id: video.id)
        #expect(!legacy.isWatched(video.id))
        let roundtrip = try! JSONDecoder().decode(PlaybackState.self, from: JSONEncoder().encode(state))
        #expect(roundtrip.isWatched(video.id))
        #expect(CaptionPreference.choose(ids: ["es", "auto:en-orig"], languages: ["en-US"], explicit: nil) == "auto:en-orig")
        #expect(CaptionPreference.choose(ids: ["en", "auto:en-orig"], languages: ["en"], explicit: nil) == "en")
        #expect(CaptionPreference.choose(ids: ["de", "en"], languages: ["en"], explicit: "de") == "de")
        #expect(CaptionPreference.choose(ids: [], languages: ["en"], explicit: nil) == nil)
        let dubbed = ["de-orig", "ja-orig", "en-orig", "fr"]
        #expect(CaptionPreference.automaticOriginal(keys: dubbed, spokenLanguage: "en", languages: ["de-DE"]) == "en-orig", "what's spoken, over what you read")
        #expect(CaptionPreference.automaticOriginal(keys: dubbed, spokenLanguage: "en-US", languages: []) == "en-orig")
        #expect(CaptionPreference.automaticOriginal(keys: dubbed, spokenLanguage: nil, languages: ["ja-JP"]) == "ja-orig")
        #expect(CaptionPreference.automaticOriginal(keys: dubbed, spokenLanguage: "ko", languages: ["ko"]) == "de-orig", "the same choice every time")
        #expect(CaptionPreference.automaticOriginal(keys: ["fr"], spokenLanguage: "fr", languages: []) == nil)
        var personal = PersonalState()
        let creator = Channel(id: video.channelID, title: "Fixture")
        personal.hiddenChannels = [creator, creator, Channel(id: "invalid", title: "Bad")]
        personal.validate()
        #expect(personal.hiddenChannels.count == 1)
        let message = FailureMessage.logReason("WARNING: irrelevant\nERROR: [youtube] 00000000001: Failure https://example.invalid/?secret=private")
        #expect(!message.contains("secret") && !message.contains("00000000001") && message.contains("Failure"))
    }
}
