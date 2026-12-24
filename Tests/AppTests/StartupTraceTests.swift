import Foundation
import Testing
@testable import TestSupport
@testable import FeatherTube

/// The startup files the benchmarks and the startup report read.
@MainActor @Suite struct StartupTraceTests {
    let folder = TestMedia.folder.appending(path: UUID().uuidString)

    private func latest() throws -> [String: Any] {
        StartupLog.flush()
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "last-startup.json"))) as? [String: Any])
    }
    private func logged() throws -> [[String: Any]] {
        StartupLog.flush()
        return try Data(contentsOf: folder.appending(path: "startup-log.jsonl")).split(separator: 0x0A).map {
            try #require(try JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])
        }
    }

    @Test func aStallIsCountedAfterTheStart() throws {
        let trace = StartupTrace(folder: folder)
        trace.begin(path: "native_indexed_hls", inputTime: ProcessInfo.processInfo.systemUptime - 0.3)
        trace.media = ["width": 1920]
        trace.record("playing")
        trace.noteWait("buffering")
        #expect(try latest()["waits_after_start"] as? Int == 1)
        trace.record("first_frame")
        let file = try latest(), rows = try logged()
        #expect(file["path"] as? String == "native_indexed_hls" && (file["resolved_media"] as? [String: Int])?["width"] == 1920)
        let row = try #require(rows.first), stages = try #require(row["stages"] as? [String: Double])
        let playing = try #require(stages["playing"]), frame = try #require(stages["first_frame"])
        #expect(rows.count == 1 && row["outcome"] as? String == "played" && row["path"] as? String == "native_indexed_hls")
        #expect(row["timing_origin"] as? String == "input_event" && playing >= 0.3 && frame > playing, "timed from the click, not from the open")
    }

    @Test func aStartInterruptedBeforeItsMotionWasSeenSaysSo() throws {
        let trace = StartupTrace(folder: folder)
        trace.begin(path: "interrupted", inputTime: ProcessInfo.processInfo.systemUptime - 0.1)
        trace.awaitsInlineMotion = true
        trace.record("first_frame"); trace.record("playing")
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "startup-log.jsonl").path), "still waiting to be seen moving")
        trace.finish("abandoned")
        let file = try latest(), row = try #require(try logged().first), stages = try #require(row["stages"] as? [String: Double])
        #expect(row["outcome"] as? String == "played" && row["inline_motion_unobserved_reason"] as? String == "playback_interrupted")
        let interrupted = try #require(stages["inline_motion_unobserved"]), playing = try #require(stages["playing"])
        #expect(interrupted >= playing && playing >= 0.1 && stages["inline_motion"] == nil)
        #expect(file["path"] as? String == "interrupted" && (file["details"] as? [String: Any])?["inline_motion_unobserved_reason"] as? String == "playback_interrupted")
    }
}
