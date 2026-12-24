import Foundation
import Testing
@testable import TubeCore

/// An hour-long video, watched on a clock that starts at zero.
@Suite struct PlaybackStateTests {
    let video = FeedVideo.sample(1, duration: 3_600)
    func minute(_ n: Double) -> Date { Date(timeIntervalSince1970: n * 60) }

    @Test func aFinishedVideoStartsOver() {
        var state = PlaybackState()
        state.recordWatch(video, seconds: 3_600, completed: true, at: minute(60))
        #expect(state.isWatched(video.id))
        #expect(state.resumePosition(for: video.id) == nil)
    }

    @Test func watchingAgainKeepsItsPlaceAndTheWatchedMarker() {
        var state = PlaybackState()
        state.recordWatch(video, seconds: 3_600, completed: true, at: minute(60))
        state.recordWatch(video, seconds: 1_800, at: minute(200))
        #expect(state.resumePosition(for: video.id) == 1_800)
        #expect(state.isWatched(video.id))
        // Finished again: from the start once more.
        state.recordWatch(video, seconds: 3_590, at: minute(260))
        #expect(state.resumePosition(for: video.id) == nil)
    }

    @Test func markingWatchedHalfwayIsNotAPlaceToResume() {
        var state = PlaybackState()
        state.recordWatch(video, seconds: 1_800, at: minute(30))
        state.recordWatch(video, seconds: 1_800, completed: true, at: minute(31))
        #expect(state.resumePosition(for: video.id) == nil)
    }

    @Test func aRewatchSurvivesSavingAndLoading() throws {
        var state = PlaybackState()
        state.recordWatch(video, seconds: 3_600, completed: true, at: minute(60))
        state.recordWatch(video, seconds: 1_800, at: minute(200))
        let loaded = try JSONDecoder().decode(PlaybackState.self, from: JSONEncoder().encode(state))
        #expect(loaded.resumePosition(for: video.id) == 1_800)
        #expect(loaded.isWatched(video.id))
    }

    /// Files written before `finishedAt` existed say only that a video was finished.
    @Test func aRecordFinishedBeforeDatesWereKeptCanBeWatchedAgain() throws {
        var state = PlaybackState()
        state.recordWatch(video, seconds: 3_600, completed: true, at: minute(60))
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        var history = try #require(json["history"] as? [[String: Any]])
        history[0]["finishedAt"] = nil; json["history"] = history
        var old = try JSONDecoder().decode(PlaybackState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.isWatched(video.id) && old.resumePosition(for: video.id) == nil)
        old.recordWatch(video, seconds: 900, at: minute(300))
        #expect(old.resumePosition(for: video.id) == 900 && old.isWatched(video.id))
    }

    // MARK: What a file holds

    @Test func aFileSavedWithTheOldLimitGrowsPastIt() throws {
        let history = (0..<500).map { WatchRecord(video: .sample($0), seconds: 60, completed: false, updatedAt: minute(Double($0))) }
        let file = try JSONEncoder().encode(PlaybackState(history: history))
        var state = try JSONDecoder().decode(PlaybackState.self, from: file)
        state.recordWatch(.sample(9_999), seconds: 30, at: minute(9_999))
        #expect(state.history.count == 501)
        #expect(state.resumePosition(for: FeedVideo.sample(0).id) == 60, "The oldest kept its place")
    }

    @Test func oneUnreadableRecordDoesNotTakeTheRestWithIt() throws {
        let records = (0..<3).map { WatchRecord(video: .sample($0), seconds: 60, completed: false, updatedAt: minute(Double($0))) }
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(PlaybackState(history: records))) as? [String: Any])
        var history = try #require(json["history"] as? [Any])
        history[1] = ["video": "not a video"]; json["history"] = history
        let state = try JSONDecoder().decode(PlaybackState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(state.history.count == 2)
    }
}
