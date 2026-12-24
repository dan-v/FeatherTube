import Foundation
import JavaScriptCore
import TubeCore

// The resolve phase without the app: the native player request (`InnerTubePlayer`, as `CookielessSource` sends it) against the warm
// helper (`feathertube_serve.py`, as `WarmResolver` runs it), alternating per video, with no window and no app data.
//   scripts/yt bench resolve [--cookies FILE] [--height 1080] [ID ...]
// Without --cookies the helper resolves as the signed-out app does (yt-dlp's own clients, an empty jar; the app asks for a live
// stream with Android VR, `HelperClients.signedOutLive`, which `--extractor` stands in for). With --cookies (a Netscape jar; a
// private copy is used, so the file isn't rewritten) it resolves as the signed-in app's lean read does. The native request never
// sends cookies either way. Prints one line per video and the median / p90 of each path.
// Exit 1 when the helper failed for a video, or YouTube answered the native request for none: the native one missing now and then is
// what the helper is there for.

//
//   scripts/yt bench resolve --check-solver
// Whether the installed solver (.tools) reads the player YouTube serves today, loaded as the app loads it (`PlayerChallenge.solverSource`).
// When it can't, nothing fails out loud: playback falls back to the cookieless formats and Premium's are gone. `scripts/yt setup`
// ends with this; exit 1 means the app's Premium path is off until yt-dlp's next release.

let defaultIDs = ["aqz-KE-bpKQ", "R6MlUcmOul8", "eRsGyueVLvQ", "WhWc3b3KhnY", "_cMxraX_5RE", "aircAruvnKk", "kJQP7kiw5Fk", "9bZkp7q19f0",
                  "jNQXAC9IVRw", "8jPQjjsBbIc", "rFZHOHl-L8A", "dQw4w9WgXcQ"]
var arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    defer { arguments.removeSubrange(index...index + 1) }
    return arguments[index + 1]
}
if arguments.contains("--check-solver") { exit(PlayerChallenge.PlayerFile.allCases.map(checkSolver).allSatisfy { $0 } ? 0 : 1) }
let cookies = option("--cookies")
/// `--extractor ARGS` replaces the app's extractor arguments, to compare player clients (`youtube:player_client=android_vr`, …).
let extractorOverride = option("--extractor")
let height = option("--height").flatMap(Int.init) ?? 1080
let ids = arguments.isEmpty ? defaultIDs : arguments
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let helper = root.appendingPathComponent(".tools/resolver/yt-dlp_macos"), deno = root.appendingPathComponent(".tools/deno")
guard FileManager.default.isExecutableFile(atPath: helper.path) else { print("No helper at \(helper.path): run scripts/yt setup"); exit(2) }
let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("resolve-bench-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: scratch) }
let jar = scratch.appendingPathComponent("cookies.txt")
if let cookies { try! FileManager.default.copyItem(at: URL(fileURLWithPath: cookies), to: jar) }
else { try! Data("# Netscape HTTP Cookie File\n".utf8).write(to: jar) }

// MARK: The solver against today's player

func checkSolver(_ file: PlayerChallenge.PlayerFile) -> Bool {
    let solver = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".tools/resolver/_internal/yt_dlp_ejs/yt/solver")
    guard let lib = try? String(contentsOf: solver.appendingPathComponent("lib.min.js"), encoding: .utf8),
          let core = try? String(contentsOf: solver.appendingPathComponent("core.min.js"), encoding: .utf8) else {
        print("No solver at \(solver.path): run scripts/yt setup"); return false
    }
    guard let api = try? String(contentsOf: URL(string: "https://www.youtube.com/iframe_api")!, encoding: .utf8),
          let version = PlayerChallenge.playerVersion(inIframeAPI: api), let url = PlayerChallenge.playerURL(version: version, file: file),
          let player = try? String(contentsOf: url, encoding: .utf8) else { print("YouTube's player could not be fetched."); return false }
    guard let timestamp = PlayerChallenge.signatureTimestamp(inPlayer: player) else { print("Player \(version) has no signature timestamp."); return false }
    let context = JSContext()!
    var thrown: String?
    context.exceptionHandler = { _, exception in thrown = exception?.toString() }
    context.evaluateScript(PlayerChallenge.solverSource(lib: lib, core: core))
    guard thrown == nil, let solve = context.objectForKeyedSubscript(PlayerChallenge.solverEntry), solve.isObject else {
        print("The solver doesn't load: \(thrown ?? "no function")"); return false
    }
    let challenge = PlayerChallenge.selfTestChallenge, began = Date()
    /// The full player, then its preprocessed form, as the app does on a new version and then on every start.
    func ask(_ request: [String: Any]) -> (solved: String, preprocessed: String?)? {
        let answer = solve.call(withArguments: [request])?.toDictionary() as? [String: Any] ?? [:]
        guard thrown == nil, let value = PlayerChallenge.solutions(answer, n: [challenge], sig: [])?.n[challenge] else { return nil }
        return (value, answer["preprocessed_player"] as? String)
    }
    guard let first = ask(PlayerChallenge.solverRequest(player: player, preprocessed: nil, n: [challenge], sig: [])), let preprocessed = first.preprocessed else {
        print("The solver can't read player \(version): \(thrown ?? "unsolved")"); return false
    }
    let parse = Date().timeIntervalSince(began), again = Date()
    guard let second = ask(PlayerChallenge.solverRequest(player: nil, preprocessed: preprocessed, n: [challenge], sig: [])), second.solved == first.solved else {
        print("The preprocessed player \(version) solves differently: \(thrown ?? "unsolved")"); return false
    }
    print(String(format: "Solver check passed: player %@ \(file.rawValue) (timestamp %d), parsed in %.2f s, then solved in %.3f s", version, timestamp, parse, Date().timeIntervalSince(again)))
    return true
}

// MARK: The warm helper

final class WarmHelper: @unchecked Sendable {
    private let process = Process(), input = Pipe(), output = Pipe()
    private var buffer = Data()
    init() {
        process.executableURL = helper
        var environment = ProcessInfo.processInfo.environment
        environment["FEATHERTUBE_SERVE"] = "1"
        environment["PATH"] = helper.deletingLastPathComponent().path + ":/usr/bin:/bin"
        process.environment = environment
        process.arguments = ["--ignore-config", "--no-plugin-dirs", "--plugin-dirs", root.appendingPathComponent("Resources/HelperPlugins").path,
                             "--cache-dir", scratch.appendingPathComponent("cache").path, "--socket-timeout", "10", "--retries", "1",
                             "--js-runtimes", "deno:\(deno.path)", "--", "feathertube:serve"]
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try! process.run()
        _ = readLine()   // {"ready": true}
    }
    private func readLine() -> [String: Any] {
        // As long as the app waits for one (`WarmResolver.run`).
        let limit = DispatchWorkItem { print("FAILED: no answer from the helper in 45 s"); exit(1) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: limit)
        defer { limit.cancel() }
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[..<newline]
                buffer.removeSubrange(...newline)
                return (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]
            }
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { return [:] }
            buffer.append(chunk)
        }
    }
    func resolve(_ id: String) -> (seconds: Double, ok: Bool, formats: String) {
        let format = HelperFormat.selector(av1: true, lowPower: false, audioLanguage: nil)
        let extractor = extractorOverride ?? (cookies == nil ? HelperClients.full(signedOut: true, live: false) : HelperClients.signedInLean)
        // As `WarmResolver` sends it: each request carries the shared options too; the process's own aren't applied per request.
        let args = ["--cookies", jar.path, "--cache-dir", scratch.appendingPathComponent("cache").path, "--socket-timeout", "10", "--retries", "1",
                    "--js-runtimes", "deno:\(deno.path)", "--no-playlist", "--skip-download", "--no-audio-multistreams", "--no-video-multistreams",
                    "--extractor-args", extractor, "--format-sort", "res:\(height)", "--format", format,
                    "--print", "%(.{url,title,webpage_url,channel,channel_id,uploader,width,height,fps,duration,vcodec,acodec,requested_formats,description,view_count,timestamp,chapters,subtitles,automatic_captions,heatmap})j",
                    "--print", "%(formats.:4.{format_note,width,columns,rows,fps,fragments})j",
                    "--print", "%(formats.:.{height,width,fps,vcodec,acodec,ext,protocol,url,has_drm,tbr,format_id,language,language_preference,format_note})j",
                    "--", "https://www.youtube.com/watch?v=\(id)"]
        let request = try! JSONSerialization.data(withJSONObject: ["id": id, "args": args]) + Data([0x0A])
        let start = Date()
        input.fileHandleForWriting.write(request)
        let reply = readLine()
        let seconds = Date().timeIntervalSince(start)
        guard (reply["status"] as? NSNumber)?.intValue == 0, let out = reply["out"] as? String,
              let first = out.split(separator: "\n").first, let stream = try? JSONSerialization.jsonObject(with: Data(first.utf8)) as? [String: Any] else {
            let detail = ((reply["err"] as? String) ?? "").split(separator: "\n").last { $0.contains("ERROR") }.map { String($0.prefix(160)) } ?? ""
            return (seconds, false, detail)
        }
        let picked = (stream["requested_formats"] as? [[String: Any]])?.compactMap { $0["format_id"] as? String }.joined(separator: "+") ?? "muxed \(stream["height"] ?? "?")p"
        let media = (stream["requested_formats"] as? [[String: Any]])?.compactMap { $0["url"] as? String } ?? [stream["url"] as? String].compactMap { $0 }
        let refused = media.compactMap(Self.probe)
        return (seconds, refused.isEmpty, picked + (refused.isEmpty ? "" : " refused: " + refused.joined(separator: ", ")))
    }
    /// Whether a chosen file plays to its end: a 2 KB read of its last bytes (an HLS manifest: one GET), as `MediaEngine.endStatus`
    /// reads. A listed format can answer its first bytes and then 403 (Android VR's muxed file did), or 403 outright (signed-out
    /// tv_samsung). Nil when it answered; otherwise the status.
    static func probe(_ address: String) -> String? {
        guard let url = URL(string: address) else { return "bad URL" }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("AppleCoreMedia/1.0.0 (Macintosh; U; Intel Mac OS X 15_0; en_us)", forHTTPHeaderField: "User-Agent")
        if !address.contains("m3u8"), let length = URLComponents(string: address)?.queryItems?.first(where: { $0.name == "clen" })?.value.flatMap(Int.init), length > 2048 {
            request.setValue("bytes=\(length - 2048)-\(length - 1)", forHTTPHeaderField: "Range")
        } else if !address.contains("m3u8") { request.setValue("bytes=0-2047", forHTTPHeaderField: "Range") }
        let done = DispatchSemaphore(value: 0)
        final class Status: @unchecked Sendable { var code = 0 }
        let status = Status()
        URLSession.shared.dataTask(with: request) { _, response, _ in
            status.code = (response as? HTTPURLResponse)?.statusCode ?? 0; done.signal()
        }.resume()
        done.wait()
        return (200..<300).contains(status.code) ? nil : "HTTP \(status.code)"
    }
    func stop() { try? input.fileHandleForWriting.close(); process.terminate() }
}

// MARK: The native request

let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCache = nil; config.timeoutIntervalForRequest = 4
    return URLSession(configuration: config)
}()
var visitor: String?

@MainActor func fetch(_ id: String) async throws -> Data {
    var request = URLRequest(url: InnerTubePlayer.endpoint)
    request.httpMethod = "POST"
    request.httpBody = InnerTubePlayer.body(videoID: id)
    for (field, value) in InnerTubePlayer.headers(visitorData: visitor) { request.setValue(value, forHTTPHeaderField: field) }
    return try await session.data(for: request).0
}

@MainActor func native(_ id: String) async -> (seconds: Double, ok: Bool, detail: String) {
    let start = Date()
    for attempt in 0..<2 {
        guard let data = try? await fetch(id) else { return (Date().timeIntervalSince(start), false, "error") }
        switch InnerTubePlayer.parse(data, videoID: id) {
        case .video(let video):
            guard let choice = InnerTubePlayer.choose(from: video.formats, height: height, av1: true, lowPower: false, audioLanguage: nil),
                  InnerTubePlayer.helperReply(video, choice: choice) != nil else { return (Date().timeIntervalSince(start), false, "no_choice") }
            return (Date().timeIntervalSince(start), true, "\(choice.video.formatID)+\(choice.audio.formatID)")
        case .miss(.botCheck(let fresh)) where attempt == 0 && fresh != nil && fresh != visitor:
            visitor = fresh
        case .miss(let miss):
            return (Date().timeIntervalSince(start), false, miss.label)
        }
    }
    return (Date().timeIntervalSince(start), false, "bot_check")
}

// MARK: Run

func summary(_ values: [Double]) -> String {
    guard !values.isEmpty else { return "n=0" }
    let sorted = values.sorted()
    let median = sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    let p90 = sorted[min(sorted.count - 1, Int((0.9 * Double(sorted.count - 1)).rounded()))]
    return String(format: "median %.3f / p90 %.3f  n=%d", median, p90, values.count)
}

let warm = WarmHelper()
// One of each first: the helper's imports and the first TLS connections are paid once per launch, not per click.
_ = warm.resolve("dQw4w9WgXcQ")
_ = await native("dQw4w9WgXcQ")
print("\(cookies == nil ? "signed out" : "signed in") helper vs native, \(ids.count) videos, ceiling \(height)p")
var helperTimes: [Double] = [], servedTimes: [Double] = [], effective: [Double] = []
var accepted: [String] = [], fellBack: [String] = [], unhelped: [String] = []
for (index, id) in ids.enumerated() {
    // Alternate which goes first, so neither always gets the warmer connection.
    var n: (seconds: Double, ok: Bool, detail: String) = (0, false, "")
    var h: (seconds: Double, ok: Bool, formats: String) = (0, false, "")
    if index % 2 == 0 { n = await native(id); h = warm.resolve(id) } else { h = warm.resolve(id); n = await native(id) }
    if h.ok { helperTimes.append(h.seconds) } else { unhelped.append(id) }
    if n.ok { servedTimes.append(n.seconds); accepted.append(id); effective.append(n.seconds) }
    else { fellBack.append("\(id) (\(n.detail))"); if h.ok { effective.append(n.seconds + h.seconds) } }
    print(String(format: "%@  native %.3f %@  helper %.3f %@", id, n.seconds, n.ok ? n.detail : "miss: " + n.detail,
                 h.seconds, h.ok ? h.formats : "failed " + h.formats))
}
warm.stop()
print("helper (what worked)      " + summary(helperTimes))
print("native (accepted only)    " + summary(servedTimes))
print("native, then helper on a miss (what a click pays)  " + summary(effective))
print("native accepted: " + accepted.joined(separator: " "))
print("native fell back: " + (fellBack.isEmpty ? "none" : fellBack.joined(separator: ", ")))
if !unhelped.isEmpty || accepted.isEmpty {
    print("FAILED: " + (unhelped.isEmpty ? "the native request never worked" : "the helper failed for " + unhelped.joined(separator: " ")))
    try? FileManager.default.removeItem(at: scratch)
    exit(1)
}
