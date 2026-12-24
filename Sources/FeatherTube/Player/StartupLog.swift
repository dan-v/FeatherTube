import AVFoundation
import os
import TubeCore

/// Points of interest for Instruments (os_signpost): each video start as an interval with its stages as events, and each
/// helper resolve as an interval of its own. Names only, no video IDs. Nearly free when nothing is recording.
enum Signposts {
    static let startup = OSSignposter(subsystem: "personal.FeatherTube", category: "Startup")
}

/// What a click on a video came with, for the startup log. None of it changes what plays.
struct StartOrigin {
    /// The click's or key's own time, by the system's uptime.
    var inputTime: TimeInterval?
    /// Where the card's playing preview was, when it was clicked.
    var hoverPreviewPosition: Double?
    /// How long the pointer had been on the card, and how long before the click its press began preparing the stream.
    var hoverSeconds: Double?, pressLeadSeconds: Double?
}

/// One video start, from the click to playing: the stages it reached and how it was served.
@MainActor final class StartupTrace {
    /// Where its files go.
    private let folder: URL
    init(folder: URL = AppFolders.caches) { self.folder = folder }
    private var began: TimeInterval?
    private(set) var stages: [String: Double] = [:]
    var path = ""
    var media: [String: Any] = [:]
    var details: [String: Any] = [:]
    /// The index reads this start waited for. Asked when the start is logged, so a request that lost to another one is in it too.
    var indexReads: (@MainActor () -> [String: [[String: any Sendable]]])?
    /// The item this start put in; nil until then. Another start's, still playing under this one, isn't.
    private(set) weak var item: AVPlayerItem?
    private var finished = true
    var awaitsInlineMotion = false
    /// Waits after playback started (stalls), counted for the startup comparison.
    private var waitsAfterStart = 0
    private var signpostID: OSSignpostID?
    private var signpostState: OSSignpostIntervalState?

    func begin(path: String, inputTime: TimeInterval? = nil) {
        finish("abandoned")   // a new open supersedes one that never started playing
        let now = ProcessInfo.processInfo.systemUptime
        let eventTime = inputTime.flatMap { (0...2).contains(now - $0) ? $0 : nil }
        began = eventTime ?? now
        #if DEBUG || DEV_HARNESS
        if let eventTime { WindowBurst.recordPlaybackInput(eventTime) }
        #endif
        stages = [:]; media = [:]; details = [:]; indexReads = nil; self.path = path; item = nil
        details["timing_origin"] = eventTime == nil ? "open" : "input_event"
        finished = false; waitsAfterStart = 0
        let id = Signposts.startup.makeSignpostID()
        signpostID = id
        signpostState = Signposts.startup.beginInterval("Video start", id: id, "\(path, privacy: .public)")
    }

    /// Nothing is being timed any more; a late wait or stage is ignored.
    func forget() { began = nil; item = nil }

    func installed(_ item: AVPlayerItem) { self.item = item }

    /// Why the player waited before playing during startup, with when (seconds from click).
    func noteWait(_ reason: String) {
        if began != nil, stages["playing"] != nil {
            waitsAfterStart += 1
            StartupLog.writeLatest(snapshot, in: folder)
            return
        }
        guard let began, !finished else { return }
        var waits = details["waits"] as? [String] ?? []
        waits.append(String(format: "%.2f:", ProcessInfo.processInfo.systemUptime - began) + reason)
        details["waits"] = waits
    }

    /// `--measure-inline-motion`: one request the player made for this start (what, how many bytes, and when it was sent, began
    /// answering and finished, in seconds from the click). Only until the start is settled.
    func noteRequest(_ kind: String, bytes: Int, sent: Date, answered: Date, done: Date) {
        guard let began, !finished else { return }
        let now = Date(), uptime = ProcessInfo.processInfo.systemUptime
        func seconds(_ date: Date) -> Double { (uptime - now.timeIntervalSince(date) - began) * 1000 }
        var requests = details["requests"] as? [String] ?? []
        requests.append(String(format: "%@ %d B sent %.0f first byte %.0f done %.0f ms", kind, bytes, seconds(sent), seconds(answered), seconds(done)))
        details["requests"] = requests
    }

    /// `--measure-inline-motion`: a player event worth placing on the timeline (likely to keep up, a rate change).
    func noteEvent(_ name: String, at date: Date) {
        guard let began, !finished else { return }
        let seconds = ProcessInfo.processInfo.systemUptime - Date().timeIntervalSince(date) - began
        var events = details["events"] as? [String] ?? []
        events.append(String(format: "%@ %.0f ms", name, seconds * 1000))
        details["events"] = events
    }

    /// A stage `item` reached, if it's this start's.
    func record(_ stage: String, of item: AVPlayerItem?) { if item === self.item { record(stage) } }

    func record(_ stage: String) {
        guard let began, stages[stage] == nil else { return }
        stages[stage] = ProcessInfo.processInfo.systemUptime - began
        if let signpostID { Signposts.startup.emitEvent("Stage", id: signpostID, "\(stage, privacy: .public)") }
        StartupLog.writeLatest(snapshot, in: folder)
        if awaitsInlineMotion && stages["first_frame"] != nil && stages["inline_motion"] == nil { return }
        if stages["playing"] != nil,
           stages["first_frame"] != nil || stages["item_ready_without_surface"] != nil {
            finish("played")
        }
    }

    /// Failed, and why: the cause or the helper's words, without the video's ID (`FailureMessage.logReason`).
    func fail(_ message: String) {
        details["failure"] = FailureMessage.logReason(message)
        finish("failed")
    }

    private var snapshot: [String: Any] {
        ["seconds_from_click": stages, "path": path, "resolved_media": media, "waits_after_start": waitsAfterStart,
         "details": details]
    }

    /// One line per startup in a rolling local log (no IDs, titles or URLs): how the click was served and how long each stage took.
    func finish(_ outcome: String) {
        guard began != nil, !finished, !stages.isEmpty || outcome != "abandoned" else { return }
        if outcome == "abandoned", stages["playing"] != nil, awaitsInlineMotion {
            recordInterruptedMotion()
        }
        finished = true
        if let signpostState { Signposts.startup.endInterval("Video start", signpostState, "\(outcome, privacy: .public)") }
        signpostState = nil; signpostID = nil
        var entry = details
        entry["outcome"] = outcome == "abandoned" && stages["playing"] != nil ? "played" : outcome; entry["stages"] = stages; entry["path"] = path
        // What played, so a quality that quietly went away shows: format IDs (`721+141` is Premium), not the video's.
        if let video = media["video_format"] as? String, let audio = media["audio_format"] as? String { entry["formats"] = video + "+" + audio }
        if let indexReads, details["index_at_resolution"] as? String != "cached" {
            let reads = indexReads()
            if !reads.isEmpty { entry["index_reads"] = reads }
        }
        entry["at"] = Date().timeIntervalSince1970.rounded()
        StartupLog.append(entry, in: folder)
    }

    private func recordInterruptedMotion() {
        guard let began, stages["inline_motion"] == nil, stages["inline_motion_unobserved"] == nil else { return }
        awaitsInlineMotion = false
        details["inline_motion_unobserved_reason"] = "playback_interrupted"
        stages["inline_motion_unobserved"] = ProcessInfo.processInfo.systemUptime - began
        StartupLog.writeLatest(snapshot, in: folder)
    }
}

/// Startup timing files in Caches/FeatherTube, written off the main thread. `last-startup.json` is the latest
/// startup (benchmarks read it); `startup-log.jsonl` keeps the last 500 for real-use distributions.
enum StartupLog {
    private static let queue = DispatchQueue(label: "FeatherTube.StartupLog", qos: .utility)

    /// Everything handed over is on disk.
    static func flush() { queue.sync {} }

    static func writeLatest(_ snapshot: [String: Any], in folder: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys]) else { return }
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: folder.appendingPathComponent("last-startup.json"), options: .atomic)
        }
    }

    /// Scripted test launches (scratch history, benchmarks) log separately,
    /// so the real-use log only ever holds clicks a person made.
    private static let scripted = CommandLine.arguments.contains {
        $0.hasPrefix("--playback-file=") || $0.hasPrefix("--benchmark")
    }

    static func append(_ entry: [String: Any], in folder: URL) {
        guard let json = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        let line = json + [0x0A]
        queue.async {
            let url = folder.appendingPathComponent(scripted ? "startup-log-scripted.jsonl" : "startup-log.jsonl")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let handle = try? FileHandle(forWritingTo: url) else { try? line.write(to: url); return }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.write(contentsOf: line)
            // Trim to the newest 500 (and at most 360 KB) once past 600 KB. Lines run ~600 bytes, so a 240 KB threshold was
            // passed by the trimmed file itself, and every open from then on re-read and rewrote the whole log.
            if size > 600_000, let data = try? Data(contentsOf: url) {
                var kept = [Data.SubSequence](), bytes = 0
                for line in data.split(separator: 0x0A, omittingEmptySubsequences: true).reversed() {
                    guard kept.count < 500, bytes + line.count < 360_000 else { break }
                    kept.append(line); bytes += line.count + 1
                }
                try? Data(kept.reversed().joined(separator: [0x0A]) + [0x0A]).write(to: url, options: .atomic)
            }
        }
    }
}
