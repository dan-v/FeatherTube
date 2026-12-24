import AVFoundation
import MediaFixtures
import TubeCore
@testable import FeatherTube

/// The app as a person uses it for a while: changing page, searching, ⌘K, and on video made here and served from this Mac with the
/// distance of a real host, from a click to the video's first picture; and what the app holds on to after two hundred of them and as many page changes. No window is shown,
/// nobody is asked for anything. The time means something on a quiet Mac only, so it isn't part of `scripts/yt check`.
///   scripts/yt bench feel [--write] [--every, to see each time and not just the median]
@MainActor enum FeelBench {
    /// 40 ms away, 50 Mbit/s.
    private static let roundTrip = 0.04, bitsPerSecond = 50e6

    static func run(_ arguments: [String]) async throws {
        IndexedMedia.allowLocalFixtures = true
        let folder = AppFolders.support
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let server = DistantServer(try await MadeMedia.files.value, roundTrip: roundTrip, bitsPerSecond: bitsPerSecond)
        // One an hour until now: fewer in a day than there are channels, so none are stacked.
        let videos = (0..<300).map { video($0, before: Date()) }
        // Each video at an address of its own, as they are: nothing kept of one serves another.
        let bench = PageBench(videos, in: folder) { url in try Resolver.decodeStream(server.reply(.init(mark: "v=" + (VideoLink.videoID(in: url) ?? "")))) }
        let app = bench.app
        await bench.until("Latest") { bench.shows(videos, whole: false) }
        await bench.rest(1)
        var reached = await bench.measureAll(videos)
        var starts: [Double] = [], held: [Int: Double] = [:]
        for index in 0..<200 {
            let output = AVPlayerItemVideoOutput(), before = app.playback.player.currentItem, began = ProcessInfo.processInfo.systemUptime
            var item: AVPlayerItem?
            app.play(videos[index])
            await bench.until("a picture of video \(index)", within: 20) {
                if item == nil, let now = app.playback.player.currentItem, now !== before { item = now; now.add(output) }
                return item.map { output.hasNewPixelBuffer(forItemTime: $0.currentTime()) } ?? false
            }
            starts.append(ProcessInfo.processInfo.systemUptime - began)
            await bench.rest(0.1)
            app.goBack()
            app.navigator.selectPage(index.isMultiple(of: 2) ? .watchLater : .latest)
            await bench.until("the page after video \(index)") { bench.shows(index.isMultiple(of: 2) ? videos.suffix(100).reversed() : videos, whole: index.isMultiple(of: 2)) }
            if index + 1 == 20 || index + 1 == 200 {
                app.playback.stop()
                await bench.rest(3)
                held[index + 1] = footprint()
            }
        }
        starts.removeFirst()   // which also sets the Mac's decoder up
        reached["click_to_picture_ms"] = starts.sorted()[starts.count / 2] * 1000
        reached["footprint_after_20_mb"] = held[20]!
        reached["footprint_grown_by_200_mb"] = held[200]! - held[20]!
        try verdict(reached, write: arguments.contains("--write"))
    }

    /// Against docs/performance/feel-budgets.json, or into it with a quarter more: these are times and memory, which vary, not instructions.
    /// What two hundred videos leave behind is a few megabytes either way, so its budget is one a leak would pass.
    private static func verdict(_ reached: [String: Double], write: Bool) throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../docs/performance/feel-budgets.json").standardizedFileURL
        if write {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try (encoder.encode(reached.merging(["footprint_grown_by_200_mb": 20]) { $1 }.mapValues { Int(($0 * 1.25).rounded(.up)) }) + Data("\n".utf8)).write(to: file)
        }
        let budgets = try JSONDecoder().decode([String: Double].self, from: Data(contentsOf: file))
        var over = budgets.keys.filter { reached[$0] == nil }
        for (name, value) in reached.sorted(by: { $0.key < $1.key }) {
            let fits = budgets[name].map { value <= $0 } ?? false
            if !fits { over.append(name) }
            print(name + pad(String(format: "%.0f", value), 40 - name.count) + pad(budgets[name].map { String(format: "%.0f", $0) } ?? "none", 10) + (fits ? "" : "  OVER"))
        }
        print(over.isEmpty ? "Within budget" : "Over budget or missing: " + over.sorted().joined(separator: ", "))
        if !over.isEmpty { exit(1) }
    }

    private static func pad(_ text: String, _ width: Int) -> String { String(repeating: " ", count: max(0, width - text.count)) + text }
    private static func footprint() -> Double {
        var usage = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &usage) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        return Double(usage.ri_phys_footprint) / 1_048_576
    }
}
