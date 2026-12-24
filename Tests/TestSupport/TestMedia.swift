import AVFoundation
import TubeCore
@testable import FeatherTube

/// Media made on the spot: nothing to download, nothing in the repository.
enum TestMedia {
    /// The only place a test writes. AppFolders gives a run a home of its own by how `swift test` starts one; started any other way, it stops
    /// here, before a made-up session or history takes the place of this Mac's.
    static let folder: URL = {
        precondition(AppFolders.usesDevelopmentHome, "Run the tests with scripts/yt test: only that keeps them off this Mac's own history and session")
        let folder = AppFolders.support.appendingPathComponent("Test media", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// A minute of silence.
    static let minute: URL = {
        let file = folder.appendingPathComponent("minute.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480_000)!
        buffer.frameLength = 480_000
        try! AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
        return file
    }()
}

extension PlayerModel {
    /// A muted player that asks YouTube for nothing and leaves the media keys alone.
    /// `stream`: what YouTube answers when a video is opened.
    static func quiet(library: PlaybackLibrary? = nil, recovery: PlaybackRecovery? = nil, reports: WatchReporter? = nil,
                      preferences: UserDefaults = FakePreferences(), details: WatchDetails? = nil,
                      stream: (@MainActor (URL) async throws -> FeatherTube.Stream)? = nil) -> PlayerModel {
        let model = PlayerModel(details: details ?? WatchDetails(.init(related: { _ in [] }, marks: { _ in nil }, storyboard: { _ in nil })), streamLoader: stream,
                                watchReports: reports ?? WatchReporter(), recovery: recovery, sessions: NotificationCenter(), preferences: preferences, takesMediaKeys: false)
        model.muted = true
        model.surfaces.layerAttached = false   // no layer: an item being ready stands for the first frame
        model.library = library
        return model
    }

    var seconds: Double { player.currentTime().seconds }
    /// Where `place` was, or as much further as it can have played since `start`: on a busy Mac that's a while.
    func isOn(from place: Double, since start: ContinuousClock.Instant) -> Bool {
        seconds > place - 3 && seconds < place + (ContinuousClock.now - start) / .seconds(1) + 0.5
    }
}

extension PlaybackLibrary {
    static func empty() -> PlaybackLibrary { PlaybackLibrary(store: HistoryStore(folder: TestMedia.folder.appendingPathComponent(UUID().uuidString))) }
}

extension FeatherTube.Stream {
    /// YouTube's answer for a video, playing the minute of silence.
    static func minute(_ title: String = "A minute", expiring: Date = .distantFuture, loudness: Double? = nil) -> FeatherTube.Stream {
        let file = TestMedia.minute.absoluteString + "?expire=\(Int(expiring.timeIntervalSince1970))"
        var sound: [String: Any] = ["url": file, "vcodec": "none", "acodec": "mp4a.40.2"]
        let answer: [String: Any] = ["title": title, "url": file, "duration": 60, "requested_formats": [sound]]
        if let loudness { sound["loudness_db"] = loudness }
        let lines = try! [answer, [], [sound]].map { try JSONSerialization.data(withJSONObject: $0) }
        return try! Resolver.decodeStream(Data(lines.joined(separator: Data("\n".utf8))))
    }
}
