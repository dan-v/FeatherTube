import AVFoundation
import MediaFixtures
import TubeCore

/// An experiment, not the app: AVPlayer set up here in several ways, for choosing how the app should (`bench feel` times its own start).
/// How long AVPlayer takes from an item to its first frame and to moving, one setting at a time, on a video made here and served from
/// this Mac with a set delay and bandwidth. Nothing is shown and nothing is heard. These are times, not instructions: they mean
/// something only beside each other, from one run on a quiet Mac, so the ways take turns.
///   bench start [--runs 30] [--delay 40] [--mbit 50] [--only NAME,NAME] [--stay SECONDS, to see when 1080p arrives]
@MainActor enum StartBench {
    struct Way {
        let name: String
        /// The rung listed first: 0 is the top, 2 the lowest.
        var rung = 2
        var firstEligible = false, seekFirst = false, hostClock = false
        /// Where the start resumes, in seconds.
        var resume: Double?
        /// The top quality's index answers this late.
        var slowTop = 0.0
        /// How long the top quality's playlist may be waited for before it's answered 404. Nil waits for it.
        var patience: Double?
    }
    static let ways = [
        Way(name: "avplayer-chooses"),
        Way(name: "first-eligible", firstEligible: true),
        Way(name: "first-eligible-top", rung: 0, firstEligible: true),
        Way(name: "host-clock-top", rung: 0, firstEligible: true, hostClock: true),
        Way(name: "resume", resume: 12),
        Way(name: "resume-seek-first", seekFirst: true, resume: 12),
        // The second of these is the setting `IndexedMedia.prepare` uses.
        Way(name: "slow-top", slowTop: 3),
        Way(name: "slow-top-first-eligible", firstEligible: true, slowTop: 3),
        Way(name: "slow-top-404", slowTop: 3, patience: 0.5),
    ]

    struct Result {
        var frame: Double, motion: Double, topAt: Double?, firstHeight: Int
        /// When the clock had gone its first second, less that second: later than `motion` when the start stumbled.
        var steady: Double
        /// New pictures in that second, of 30.
        var pictures: Int
    }

    static func run(_ arguments: [String]) async throws {
        func option(_ name: String) -> String? { arguments.firstIndex(of: "--" + name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } }
        let runs = option("runs").flatMap(Int.init) ?? 30, delay = option("delay").flatMap(Double.init) ?? 40, mbit = option("mbit").flatMap(Double.init) ?? 50
        let only = option("only")?.split(separator: ",").map(String.init), stay = option("stay").flatMap(Double.init) ?? 0
        let chosen = ways.filter { only?.contains($0.name) ?? true }
        print("Making a minute of video...")
        let seconds = 60
        let high = try await FragmentedMedia.video(width: 1920, height: 1080, seconds: seconds, bitRate: 3_000_000)
        let middle = try await FragmentedMedia.video(width: 1280, height: 720, seconds: seconds, bitRate: 1_600_000)
        let low = try await FragmentedMedia.video(width: 640, height: 360, seconds: seconds, bitRate: 500_000)
        let sound = try await FragmentedMedia.audio(seconds: Double(seconds))
        print(String(format: "%.1f, %.1f, %.1f and %.2f Mbit/s; answers after %.0f ms, %.0f Mbit/s; %d runs each", high.bitRate / 1e6, middle.bitRate / 1e6, low.bitRate / 1e6, sound.bitRate / 1e6, delay, mbit, runs))
        let server = DistantServer(roundTrip: delay / 1000, bitsPerSecond: mbit * 1e6)
        for (name, media) in [("high", high), ("middle", middle), ("low", low), ("sound", sound)] { server.add(name, media.data) }
        let codecs = ["avc1.640028", "avc1.64001f", "avc1.64001e"]
        let rungs = [(high, 1920, 1080, "high"), (middle, 1280, 720, "middle"), (low, 640, 360, "low")].enumerated().map { offset, rung in
            AdaptiveManifest.Rung(url: server.url(rung.3), width: rung.1, height: rung.2, codec: codecs[offset], frameRate: 30, averageBitRate: rung.0.bitRate)
        }
        let indexes = try [high, middle, low].map { try FragmentIndex.parse($0.data) }, soundIndex = try FragmentIndex.parse(sound.data)
        let manifests = try rungs.indices.map { try AdaptiveManifest(rungs: rungs, start: $0, startIndex: indexes[$0], audioIndex: soundIndex, audioURL: server.url("sound"), audioCodec: "mp4a.40.2") }
        let playlists = try rungs.indices.map { try $0 == 2 ? manifests[2].startPlaylist : manifests[2].playlist(rung: $0, index: indexes[$0]) }

        var results: [String: [Result]] = [:]
        for run in 0..<(runs + 1) {   // the first of each only warms the Mac up
            for way in run.isMultiple(of: 2) ? chosen : chosen.reversed() {
                let folder = UUID().uuidString, began = ProcessInfo.processInfo.systemUptime
                let manifest = manifests[way.rung]
                server.page(folder + "/master.m3u8") { manifest.master }
                server.page(folder + "/audio.m3u8") { manifest.audio }
                for (offset, playlist) in playlists.enumerated() {
                    let late = offset == 0 ? way.slowTop : 0, patience = way.patience
                    server.page(folder + "/" + AdaptiveManifest.playlistName(offset)) {
                        let left = began + late - ProcessInfo.processInfo.systemUptime
                        if let patience, left > patience { Thread.sleep(forTimeInterval: patience); return nil }
                        if left > 0 { Thread.sleep(forTimeInterval: left) }
                        return playlist
                    }
                }
                let result = await start(server.url(folder + "/master.m3u8"), way, stay: stay)
                if run == 0, way.name == chosen[0].name, let result { print("The very first start: \(Int(result.motion * 1000)) ms, \(result.firstHeight)p") }
                if run > 0, let result { results[way.name, default: []].append(result) }
                try await Task.sleep(for: .milliseconds(120))
            }
        }
        func spread(_ values: [Double]) -> String {
            let sorted = values.sorted()
            return String(format: "%5.0f %5.0f", sorted[sorted.count / 2] * 1000, sorted[min(sorted.count - 1, sorted.count * 9 / 10)] * 1000)
        }
        var failed: [String] = []
        print("ms, median and 90th        frame        moving        steady   new pictures   runs   first height" + (stay > 0 ? "   1080p at" : ""))
        for way in chosen {
            if (results[way.name]?.count ?? 0) < runs { failed.append("\(way.name) \(runs - (results[way.name]?.count ?? 0))") }
            guard let all = results[way.name], !all.isEmpty else { print(way.name + ": nothing played"); continue }
            let top = all.compactMap(\.topAt)
            print(way.name.padding(toLength: 24, withPad: " ", startingAt: 0) + spread(all.map(\.frame)) + "   " + spread(all.map(\.motion)) + "   " + spread(all.map(\.steady)) + String(format: "             %2d    %3d", all.map(\.pictures).sorted()[all.count / 2], all.count)
                  + "   " + Dictionary(grouping: all, by: \.firstHeight).map { "\($0.key)p x\($0.value.count)" }.sorted().joined(separator: ", ")
                  + (stay > 0 ? "   " + (top.isEmpty ? "never" : spread(top) + " (\(top.count))") : ""))
        }
        if !failed.isEmpty || chosen.isEmpty { print("FAILED to play: " + failed.joined(separator: ", ")); exit(1) }
    }

    /// One start. Nil when it didn't move within ten seconds.
    static func start(_ url: URL, _ way: Way, stay: Double) async -> Result? {
        let began = ProcessInfo.processInfo.systemUptime
        func elapsed() -> Double { ProcessInfo.processInfo.systemUptime - began }
        let item = AVPlayerItem(url: url), player = AVPlayer()
        let output = AVPlayerItemVideoOutput()
        item.add(output)
        item.preferredForwardBufferDuration = 6
        item.startsOnFirstEligibleVariant = way.firstEligible
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        let target = way.resume.map { CMTime(seconds: $0, preferredTimescale: 600) }, near = CMTime(seconds: 2, preferredTimescale: 600)
        if way.seekFirst, let target { item.seek(to: target, toleranceBefore: near, toleranceAfter: near, completionHandler: nil) }
        if way.hostClock { player.automaticallyWaitsToMinimizeStalling = false }
        player.replaceCurrentItem(with: item)
        if !way.seekFirst, let target { player.seek(to: target, toleranceBefore: near, toleranceAfter: near) { _ in } }
        if !way.hostClock { player.playImmediately(atRate: 1) }
        var asked = false, frame: Double?, motion: Double?, height = 0, top: Double?, from: Double?, steady: Double?, pictures = 0, last = CMTime.invalid
        while elapsed() < 10 {
            if way.hostClock, !asked, item.status == .readyToPlay {
                asked = true
                player.preroll(atRate: 1) { ready in
                    Task { @MainActor in
                        guard ready else { return }
                        player.setRate(1, time: .invalid, atHostTime: CMClockGetTime(CMClockGetHostTimeClock()))
                    }
                }
            }
            let now = player.currentTime()
            let (buffer, shownAt) = output.pixelBufferAndDisplayTime(forItemTime: now)
            if let picture = buffer {
                let shown = picture.withUnsafeBuffer { CVPixelBufferGetHeight($0) }
                if frame == nil { frame = elapsed(); height = shown }
                if shown == 1080, top == nil { top = elapsed() }
                if shownAt != last, motion != nil, steady == nil { pictures += 1 }
                last = shownAt
            }
            // Moving: the clock has gone 30 ms on from where it first stood ready.
            if item.status == .readyToPlay, target == nil || now.seconds > 5 {
                if from == nil { from = now.seconds }
                if motion == nil, let from, now.seconds > from + 0.03 { motion = elapsed() - 0.03 }
                if steady == nil, let from, now.seconds > from + 1 { steady = elapsed() - 1 }
            }
            if frame != nil, steady != nil, top != nil || elapsed() >= stay { break }
            try? await Task.sleep(for: .milliseconds(2))
        }
        guard let frame, let motion, let steady else { return nil }
        return Result(frame: frame, motion: motion, topAt: top, firstHeight: height, steady: steady, pictures: pictures)
    }
}
