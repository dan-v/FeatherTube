import Testing
import TubeCore

@Suite struct WatchTimeTests {
    @Test func watchTime() {
        func video(_ id: String, _ duration: Double?) -> FeedVideo {
            FeedVideo(id: id, title: id, channelID: "UCa", channelTitle: "C", duration: duration, timestamp: nil)
        }
        #expect(WatchTime.remaining(duration: 1200, resume: nil, rate: 1) == 1200)
        #expect(WatchTime.remaining(duration: 1200, resume: 600, rate: 1.5) == 400, "Resume point and speed both shorten what's left")
        #expect(WatchTime.remaining(duration: 100, resume: 500, rate: 1) == 0 && WatchTime.remaining(duration: nil, resume: nil, rate: 1) == nil)
        let videos = [video("short", 540), video("long", 1800), video("resumed", 1800), video("live", nil)]
        let resume: (String) -> Double? = { $0 == "resumed" ? 1500 : nil }
        #expect(WatchTime.total(videos, rate: { _ in 1 }, resume: resume) == 540 + 1800 + 300, "An unknown length adds nothing")
        let perVideo: (FeedVideo) -> Double = { $0.id == "long" ? 2 : 1 }
        #expect(WatchTime.total(videos, rate: perVideo, resume: resume) == 540 + 900 + 300, "A channel's remembered speed applies to its own videos only")
        #expect(WatchTime.label(2700) == "45 min" && WatchTime.label(3600) == "1 hr" && WatchTime.label(22_320) == "6 hr 12 min" && WatchTime.label(20) == "0 min")
    }
}
