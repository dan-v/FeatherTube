import AppKit
import AVFoundation
import TubeCore
@testable import FeatherTube

/// Seek-to-motion, headless: how long skips and jumps take to show the new frame and play on, on real public videos.
/// The production PlayerModel, an offscreen AVPlayerLayer (frames are decoded as on screen), no window, signed out.
///   scripts/yt bench seek [--buffer S] [--tolerance S] [--settle S] [--watch S] [ID ...]
/// Signed out, YouTube stops serving a stream about a minute in (403s), so each case opens the video afresh at 2:00, lets the
/// forward buffer fill as it would while watching (`--settle`, default 8 s), seeks once and stops.
/// Per seek: `frame` is the call to a decoded frame at the landing point; `moving` the call to the clock running on from it.
/// `buffered` says whether the target was already loaded when the seek was asked for.
/// `--raw` seeks the AVPlayer directly, past PlayerModel, for comparison.
/// Exit 1 when a video didn't start or a seek never moved on: the medians are of the ones that did.
/// `--watch S` plays each video S seconds without seeking and reports where, if anywhere, it stops.
@main struct SeekBench {
    struct Sample { let label: String; let buffered: Bool; let frame: Double?; let moving: Double? }

    @MainActor static func main() async throws {
        setbuf(stdout, nil)
        _ = NSApplication.shared
        precondition(AppFolders.usesDevelopmentHome, "Run it through scripts/yt bench seek: a folder of its own, and no account")
        var args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("--dev-home=") }
        func option(_ name: String) -> Double? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            defer { args.removeSubrange(i...i + 1) }
            return Double(args[i + 1])
        }
        let buffer = option("--buffer"), tolerance = option("--tolerance"), settle = option("--settle") ?? 8, watch = option("--watch")
        let raw = args.contains("--raw"); args.removeAll { $0 == "--raw" }
        let ids = args.isEmpty ? ["aqz-KE-bpKQ", "8jPQjjsBbIc", "rFZHOHl-L8A", "WhWc3b3KhnY"] : args

        // Signed out, and everything in the development home: no account, no real caches or history touched.
        let suite = "FeatherTube-seekbench"
        UserDefaults().removePersistentDomain(forName: suite)
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        PremiumSession.preferences = preferences

        func until(_ timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
            let limit = Date().addingTimeInterval(timeout)
            while Date() < limit { if condition() { return true }; try? await Task.sleep(for: .milliseconds(5)) }
            return false
        }

        /// A fresh start at `at`, playing; nil if it didn't start.
        func start(_ id: String, at: Double) async -> (PlayerModel, AVPlayerLayer)? {
            Resolver.clearPlaybackCache()
            let model = PlayerModel(details: WatchDetails(.init(related: { _ in [] }, marks: { _ in nil })))
            model.muted = true; model.sponsorBlockEnabled = false
            let layer = AVPlayerLayer(player: model.player)
            layer.frame = CGRect(x: 0, y: 0, width: 1280, height: 720)
            model.open("https://www.youtube.com/watch?v=" + id, startAt: at)
            guard await until(25, { model.isPlaying && model.player.currentTime().seconds > at + 0.3 }), let item = model.player.currentItem else {
                print("  \(id): didn't start (\(model.error ?? "no error"))"); model.stop(); return nil
            }
            if let buffer { item.preferredForwardBufferDuration = buffer }
            return (model, layer)
        }

        var samples: [Sample] = [], unstarted = 0
        for id in ids {
            if let watch {
                guard let (model, _) = await start(id, at: 0) else { unstarted += 1; continue }
                let started = Date()
                while Date().timeIntervalSince(started) < watch {
                    try await Task.sleep(for: .seconds(5))
                    print(String(format: "  %3.0f s: at %.1f s, playing %@, phase %@", Date().timeIntervalSince(started),
                                 model.player.currentTime().seconds, model.isPlaying ? "yes" : "no", "\(model.phase)"))
                }
                model.stop(); continue
            }
            let cases: [(String, Double)] = [("+3", 3), ("+10", 10), ("-10", -10), ("+30", 30), ("+120", 120)]
            print(id)
            for (label, offset) in cases {
                guard let (model, layer) = await start(id, at: 120) else { unstarted += 1; break }
                _ = layer
                try await Task.sleep(for: .seconds(settle))
                guard let item = model.player.currentItem else { unstarted += 1; model.stop(); continue }
                let output = AVPlayerItemVideoOutput()
                item.add(output)
                try await Task.sleep(for: .milliseconds(300))
                let target = model.player.currentTime().seconds + offset
                let ahead = item.loadedTimeRanges.map(\.timeRangeValue).first { $0.containsTime(item.currentTime()) }
                let buffered = item.loadedTimeRanges.map(\.timeRangeValue).contains { $0.containsTime(CMTime(seconds: target, preferredTimescale: 600)) }
                let started = Date()
                if raw {   // AVPlayer alone, for comparison: no resume call in the completion
                    let tol = CMTime(seconds: tolerance ?? 0, preferredTimescale: 600)
                    model.player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tolerance == nil ? CMTime(seconds: 0.15, preferredTimescale: 600) : tol) { _ in }
                } else {
                    model.seek(to: target, tolerance: tolerance)
                }
                var frame: Double?, moving: Double?
                _ = await until(15) {
                    guard model.player.currentItem === item else { return false }
                    let now = item.currentTime()
                    if frame == nil, output.hasNewPixelBuffer(forItemTime: now) {
                        let (picture, shown) = output.pixelBufferAndDisplayTime(forItemTime: now)
                        // Not one from before the seek, played on: three seconds back is soon within a wide tolerance.
                        if picture != nil, (target - max(0.5, tolerance ?? 0)...target + 2.5).contains(shown.seconds) {
                            frame = Date().timeIntervalSince(started)
                        }
                    }
                    if moving == nil, model.seekTarget == nil, model.isPlaying, now.seconds > target + 0.1, now.seconds < target + 2.5 {
                        moving = Date().timeIntervalSince(started)
                    }
                    return frame != nil && moving != nil
                }
                samples.append(Sample(label: label, buffered: buffered, frame: frame, moving: moving))
                let loaded = ahead.map { $0.end.seconds - target + offset } ?? 0
                print(String(format: "  %-5@ %@ (%.1f s loaded ahead)  frame %@  moving %@", label, buffered ? "buffered" : "fetched ", loaded,
                             frame.map { String(format: "%4.0f ms", $0 * 1000) } ?? "   –   ", moving.map { String(format: "%4.0f ms", $0 * 1000) } ?? "   –"))
                if frame == nil || moving == nil { print("    stuck: playing \(model.isPlaying) phase \(model.phase) at \(model.player.currentTime().seconds)") }
                model.stop()
            }
        }

        func summary(_ name: String, _ values: [Double]) -> String {
            guard !values.isEmpty else { return "\(name) –" }
            let sorted = values.sorted()
            return String(format: "%@ median %.0f ms, p90 %.0f ms", name, sorted[sorted.count / 2] * 1000, sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.9))] * 1000)
        }
        if watch == nil {
            print("\nSummary (\(buffer.map { "buffer \(Int($0)) s" } ?? "default buffer"), \(tolerance.map { "tolerance \($0) s" } ?? "exact seeks")):")
            for group in [("buffered", samples.filter(\.buffered)), ("fetched", samples.filter { !$0.buffered })] where !group.1.isEmpty {
                print("  \(group.0) (\(group.1.count)): " + [summary("frame", group.1.compactMap(\.frame)), summary("moving", group.1.compactMap(\.moving))].joined(separator: "; "))
            }
        }
        let stuck = samples.filter { $0.frame == nil || $0.moving == nil }.count
        if unstarted + stuck > 0 || (samples.isEmpty && watch == nil) { print("FAILED: \(unstarted) starts and \(stuck) seeks didn't work"); exit(1) }
        exit(0)
    }
}
