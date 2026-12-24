import AppKit
import Foundation
import TubeCore
import VideoToolbox
import Darwin

/// A resolver exists only during a user-requested operation; no daemon or web engine.
@MainActor
final class Resolver {
    private static var streams: StreamCache { MediaEngine.shared.streams }
    static func clearPlaybackCache() { streams.clear(); PlaybackCacheStore.clear() }
    /// The newest resolves from before the last quit, still unexpired, so the first clicks after launch start from the cache.
    /// With each stream, what the account's answers said of its video (where to report a watch, where it resumes), when it's
    /// this account's and under six hours old: in memory in the same turn as the stream, so no start from it goes without.
    /// `account`: the checks' stand-in for the session's fingerprint.
    static func restorePersistedPlayback(account: String? = nil) async {
        let epoch = PremiumSession.generation
        let account = account ?? YouTubeAccount.sessionFingerprint
        let restored = await PlaybackCacheStore.load()
        guard epoch == PremiumSession.generation else { return }
        for item in restored where Date() < item.entry.until {
            streams.restore(item.stream, for: item.entry.key, until: item.entry.until)
            if let account, let watch = item.entry.account, watch.account == account, let videoID = item.entry.videoID, let extras = watch.extras {
                AccountPlayback.restore(extras, for: videoID, readAt: watch.readAt, session: epoch)
            }
        }
        if !restored.isEmpty { FeedDiagnostics.record("net.helper.restored_streams") }
    }

    /// The helper's reply as the player reads it: the stream on the first line, storyboards and every rendition after.
    nonisolated static func decodeStream(_ data: Data) throws -> Stream {
        let lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        var stream = try JSONDecoder().decode(Stream.self, from: Data(lines.first ?? data[...]))
        if lines.count > 1 { stream.storyboardFormats = try? JSONDecoder().decode([StoryboardFormat].self, from: Data(lines[1])) }
        if lines.count > 2 { stream.formatSummaries = try? JSONDecoder().decode([AdaptiveVideoFormat].self, from: Data(lines[2])) }
        return stream
    }
    private static var active: [UUID: Process] = [:]
    static var outstandingHelpers: Int { active.count + WarmResolver.shared.inFlight }
    static func invalidateSession() {
        clearPlaybackCache(); PlaybackPrefetch.cancelAll(); IndexStore.shared.clear(); WarmResolver.shared.stop()
        upkeep?.cancel(); upkeep = nil; upkeepID = nil; MediaEngine.shared.sessionChanged()
        for process in active.values { terminate(process) }
    }
    /// Cookies YouTube rotated during warm resolves go back to the Keychain once things are quiet: one read and at most one
    /// Keychain write two seconds after the last resolve, rather than on the main actor in the middle of every click. A
    /// jar caught mid-write by another request is skipped, and a session that changed meanwhile isn't overwritten.
    private static var cookiePersist: DispatchWorkItem?
    private static var pendingCookiePersist: (() -> Void)?
    private static func persistRotatedCookiesSoon() {
        cookiePersist?.cancel()
        let epoch = PremiumSession.generation
        pendingCookiePersist = {
            guard epoch == PremiumSession.generation, !WarmResolver.shared.hasOldCookies, let jar = WarmResolver.shared.cookieURL,
                  let data = try? Data(contentsOf: jar) else { return }
            PremiumSession.keep(renewed: data)
        }
        let work = DispatchWorkItem { MainActor.assumeIsolated { flushRotatedCookies() } }
        cookiePersist = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }
    /// Writes what's pending now (also when the warm helper is about to go, and its jar with it).
    static func flushRotatedCookies() {
        cookiePersist?.cancel(); cookiePersist = nil
        let pending = pendingCookiePersist
        pendingCookiePersist = nil
        pending?()
    }
    /// The saved session is newer than what's pending: that goes unwritten.
    static func dropRotatedCookies() { cookiePersist?.cancel(); cookiePersist = nil; pendingCookiePersist = nil }
    /// When an authenticated helper run last succeeded (and so saved the session's rotated cookies back).
    private static let authenticatedRunKey = "authenticatedHelperRunAt"
    private static func noteAuthenticatedRun() { PremiumSession.preferences.set(Date(), forKey: authenticatedRunKey) }
    private static var upkeep: Task<Void, Never>?
    /// The upkeep task now: one from before an `invalidateSession` that ends late clears nothing of the next one's.
    private static var upkeepID: UUID?
    /// Signed in, starts come from this process (`PlayerSource`), whose answers carry no `Set-Cookie` (measured), so the helper,
    /// the one thing that saved YouTube's rotated cookies back (`persistRotatedCookiesSoon`) and copies them again from the
    /// browser profile the session came from, may not run for days. So at most every four hours, three minutes after the app
    /// becomes active, one light account read through it: the first entry of the channels list, the read `refreshCredentials`
    /// makes, with the usual browser refresh when one is due. A read: nothing is written to the account.
    static func keepSessionFresh() {
        guard upkeep == nil, PremiumSession.read() != nil, executable != nil else { return }
        let last = PremiumSession.preferences.object(forKey: authenticatedRunKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 4 * 3600 else { return }
        let id = UUID()
        upkeepID = id
        upkeep = Task {
            defer { if upkeepID == id { upkeep = nil; upkeepID = nil } }
            try? await Task.sleep(for: .seconds(180))
            // Another authenticated run meanwhile (a fallback, a listing) already saved the jar.
            let since = PremiumSession.preferences.object(forKey: authenticatedRunKey) as? Date ?? .distantPast
            // Gone from the front meanwhile: the next time it's used is soon enough, rather than a helper process for nobody.
            guard !Task.isCancelled, NSApp?.isActive != false, PremiumSession.read() != nil, outstandingHelpers == 0, Date().timeIntervalSince(since) > 4 * 3600 else { return }
            FeedDiagnostics.record("net.helper.session_upkeep")
            let resolver = Resolver()
            _ = try? await RequestDemand.$current.withValue(RequestDemand(.background)) {
                try await resolver.run(["--flat-playlist", "--playlist-end", "1", "--print", "%(id)s", "--", "https://www.youtube.com/feed/channels"],
                                       authenticated: true)
            }
        }
    }
    private static var leanFailures = 0 { didSet { if leanFailures > oldValue { leanFailedAt = Date() } } }
    private static var leanFailedAt = Date.distantPast
    /// Lean resolves stay off after three misses in a row, for ten minutes rather than the rest of the session:
    /// a run of live or private videos says nothing about the next upload.
    private static var leanAllowed: Bool {
        if leanFailures >= 3, Date().timeIntervalSince(leanFailedAt) > 10 * 60 { leanFailures = 0 }
        return leanFailures < 3
    }
    private var process: Process?
    private(set) var playbackTimings: [String: Double] = [:]
    /// This run's direct read was told the session no longer signs in, so an empty helper listing isn't an empty feed.
    var directSessionRejected = false
    /// Helper runs are background work unless someone is waiting on this one (a click on a video).
    var qualityOfService: QualityOfService = .utility { didSet { if qualityOfService == .userInitiated { urgency.raise() } } }
    /// Someone waits on this resolve: a click's from the start, look-ahead's or a hover's once a click joins it
    /// (`PlaybackPrefetch.join`). Read live, so the native paths stop waiting for what a click wouldn't.
    let urgency = Urgency()
    /// Signed in, someone is waiting (a click, a press, a resting pointer): when the account's sources miss, the cookieless native
    /// answer is taken. Off for look-ahead and the queue, which have time to ask the helper for the account's Premium formats.
    /// Signed out the native answer is the only one, so this doesn't matter.
    var nativeFirst = false
    nonisolated private static func terminate(_ child: Process) {
        guard child.isRunning else { return }
        child.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [weak child] in
            if let child, child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }
    /// The app is quitting: no helper goes on with the session, and no copy of it stays.
    static func quit() {
        WarmResolver.shared.stop()
        active.values.forEach(terminate)
        PrivateScratch.clear()
    }
    func cancel() { if let process { Self.terminate(process) } }

    /// The bundled helper's version (from versions.json), so caches never outlive the helper that wrote them.
    static let helperVersion: String = {
        let urls = [Bundle.main.resourceURL?.appendingPathComponent("versions.json"),
                    URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/.tools/versions.json")].compactMap { $0 }
        for url in urls {
            if let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let version = object["yt-dlp"] as? String, version.range(of: "^[0-9.]+$", options: .regularExpression) != nil { return version }
        }
        return "unknown"
    }()

    static var executable: URL? {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("Resolver/yt-dlp_macos").path,
            Bundle.main.resourceURL?.appendingPathComponent("yt-dlp").path,
            ProcessInfo.processInfo.environment["FEATHERTUBE_YTDLP"],
            FileManager.default.currentDirectoryPath + "/.tools/resolver/yt-dlp_macos",
            FileManager.default.currentDirectoryPath + "/.tools/yt-dlp",
            "/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"
        ].compactMap { $0 }
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }).map(URL.init(fileURLWithPath:))
    }

    func run(_ arguments: [String], authenticated: Bool = false, browserCopy: BrowserCopy? = nil, forceBrowserRefresh: Bool = false, useSavedSession: Bool = false, playbackRequest: Bool = false, finishWhenCancelled: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        let epoch = PremiumSession.generation
        guard let executable = Self.executable else {
            throw AppFailure(message: "Install the playback helper: run scripts/yt setup, then rebuild the app.", causes: [.init(what: "no helper in the app")])
        }
        // Signed out, playback goes without an account: the warm helper seeded with an empty jar, or a one-shot helper
        // with no cookies. Nothing it hands back is saved as a session.
        let signedOutPlayback = playbackRequest && browserCopy == nil && PremiumSession.read() == nil
        let authenticated = authenticated && !signedOutPlayback
        let traceRequests = playbackRequest && PremiumSession.devFlag("--trace-resolver-requests")
        // The saved session through the warm helper: same arguments and result, without a process launch per call.
        let refreshDue = (PremiumSession.preferences.object(forKey: PreferenceKey.browserSessionRefreshedAt) as? Date).map { Date().timeIntervalSince($0) >= 90 } ?? true
        if authenticated || signedOutPlayback, browserCopy == nil, !forceBrowserRefresh, !traceRequests, WarmResolver.available,
           useSavedSession || playbackRequest || !refreshDue, signedOutPlayback || PremiumSession.read() != nil {
            let warmStart = ProcessInfo.processInfo.systemUptime
            do {
                // One run is one turn at the YouTube pacer (it's several requests, one after another). The cookies are read when
                // the turn comes, not when it was queued: a sign-out or another account meanwhile, and it doesn't start.
                let reply = try await RequestPacer.youTube.run {
                    try Self.stillWanted(epoch, finishWhenCancelled: finishWhenCancelled)
                    guard let cookies = signedOutPlayback ? Self.emptyCookieJar : PremiumSession.read() else { throw CancellationError() }
                    return try await WarmResolver.shared.run(Self.sharedArguments(executable: executable) + arguments, cookies: cookies,
                                                             finishWhenCancelled: finishWhenCancelled)
                }
                if reply.status != 0, RequestPacer.isThrottle(message: reply.err) { await RequestPacer.youTube.throttled() }
                FeedDiagnostics.record("net.helper.warm")
                playbackTimings["helper_attempts", default: 0] += 1
                playbackTimings["warm_helper", default: 0] = 1
                playbackTimings["helper_seconds", default: 0] += ProcessInfo.processInfo.systemUptime - warmStart
                if !finishWhenCancelled { try Task.checkCancellation() }
                try PremiumSession.check(epoch)
                if authenticated, Self.sessionRejected(reply.err) {
                    WarmResolver.shared.stop()
                    if !useSavedSession, PremiumSession.preferences.data(forKey: PreferenceKey.browserProfileBookmark) != nil {
                        return try await run(arguments, authenticated: true, forceBrowserRefresh: true, playbackRequest: playbackRequest)
                    }
                    throw AppFailure(message: FailureMessage.Kind.sessionRejected.message)
                }
                guard reply.status == 0 else {
                    let detail = String(reply.err.suffix(1800))
                    throw AppFailure(message: detail.isEmpty ? "YouTube didn’t answer. Try again." : detail)
                }
                if authenticated { Self.persistRotatedCookiesSoon(); Self.noteAuthenticatedRun() }
                return reply.out
            } catch let unavailable as WarmResolver.WarmUnavailable {
                try Task.checkCancellation()
                // One deadline for the click: a resolve that just timed out shouldn't wait a minute more one-shot.
                if unavailable.timedOut { throw AppFailure(message: "YouTube took too long to answer. Try again.") }
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(PrivateScratch.name("resolver"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outURL = directory.appendingPathComponent("out"), errURL = directory.appendingPathComponent("err")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: outURL), errors = try FileHandle(forWritingTo: errURL)
        defer { try? output.close(); try? errors.close() }
        let child = Process()
        child.qualityOfService = qualityOfService
        child.executableURL = executable
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:") + (environment["PATH"] ?? "")
        environment["FEATHERTUBE_TRACE_REQUESTS"] = traceRequests ? "1" : nil
        // It copies the browser's cookies there again, and leaves the copy behind when it's stopped.
        environment["TMPDIR"] = directory.path
        child.environment = environment
        var authentication: [String] = []
        var cookieFile: URL?
        let exportedCookies = directory.appendingPathComponent("browser-cookies.txt")
        let refreshedAt = PremiumSession.preferences.object(forKey: PreferenceKey.browserSessionRefreshedAt) as? Date
        let needsBrowserRefresh = refreshedAt.map { Date().timeIntervalSince($0) >= 90 } ?? true
        let snapshotStart = ProcessInfo.processInfo.systemUptime
        let wantsBrowser = !useSavedSession && authenticated && (forceBrowserRefresh || (!playbackRequest && needsBrowserRefresh) || PremiumSession.read() == nil)
        if wantsBrowser, PremiumSession.reader == .app {
            // Read here, so the helper runs with the saved session, now the browser's.
            let jar = try? await PremiumSession.browserJar()
            try Task.checkCancellation()
            try PremiumSession.check(epoch)
            if let jar { _ = try await Self.takeBrowserSession(jar, epoch) }
        }
        let freshProfile = wantsBrowser && PremiumSession.reader == .helper ? (try? await PremiumSession.browserSnapshot()) : nil
        playbackTimings["browser_snapshot_seconds", default: 0] += ProcessInfo.processInfo.systemUptime - snapshotStart
        defer { if let freshProfile { try? FileManager.default.removeItem(at: freshProfile.folder) } }
        // The copy took a moment: the session may have changed, or this helper stopped being wanted.
        try Task.checkCancellation()
        try PremiumSession.check(epoch)
        // A browser's private YouTube-only copy: the helper decrypts it (Chromium through the browser's Keychain item) and
        // exports what it read as a cookie jar.
        if let copy = browserCopy ?? freshProfile {
            authentication = ["--cookies-from-browser", "\(copy.browser.helperBrowser):\(copy.folder.path)", "--cookies", exportedCookies.path]
            environment["FEATHERTUBE_KEYRING"] = copy.browser.helperKeyring
            child.environment = environment
        } else if authenticated {
            guard PremiumSession.read() != nil else {
                throw PremiumSession.missing
            }
            // Written when this run's turn at the pacer comes (below), from the session as it is then.
            let cookieURL = directory.appendingPathComponent("cookies.txt")
            cookieFile = cookieURL
            authentication = ["--cookies", cookieURL.path]
        }
        // yt-dlp looks for yt_dlp_plugins one level below the given folder.
        let plugins = Bundle.main.resourceURL.map { $0.appendingPathComponent("HelperPlugins") }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? ["--plugin-dirs", $0.path] : nil } ?? []
        child.arguments = ["--ignore-config", "--no-plugin-dirs"] + plugins + Self.sharedArguments(executable: executable) + authentication + arguments
        child.standardOutput = output; child.standardError = errors
        process = child
        let operation = UUID()
        if authenticated || browserCopy != nil { Self.active[operation] = child }
        defer { process = nil; Self.active[operation] = nil }
        FeedDiagnostics.record(authenticated ? "net.helper.authenticated" : "net.helper.public")
        playbackTimings["helper_attempts", default: 0] += 1
        // One run is one turn at the YouTube pacer; the minute's deadline starts once it's this run's turn.
        // Signing in has five: someone is typing the Mac's password for the Keychain.
        var helperStart = ProcessInfo.processInfo.systemUptime
        let status: Int32 = try await RequestPacer.youTube.run {
        // The turn may come long after the run was queued (a pause, background work ahead): a sign-out, another account or
        // a cancelled run meanwhile, and nothing starts; the session's cookies are the ones it has now.
        try Self.stillWanted(epoch, finishWhenCancelled: false)
        if let cookieFile {
            guard let cookies = PremiumSession.read() else { throw CancellationError() }
            try AppFolders.writePrivate(cookies, to: cookieFile)
        }
        helperStart = ProcessInfo.processInfo.systemUptime
        let timeout = DispatchWorkItem { [weak child] in
            if let child { Self.terminate(child) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (browserCopy == nil ? 60 : 300), execute: timeout)
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            child.terminationHandler = { child in continuation.resume(returning: child.terminationStatus) }
            do {
                try child.run()
                playbackTimings["helper_spawn_seconds", default: 0] += ProcessInfo.processInfo.systemUptime - helperStart
            } catch {
                child.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        } onCancel: { Task { @MainActor in Self.terminate(child) } }
        }
        playbackTimings["helper_seconds", default: 0] += ProcessInfo.processInfo.systemUptime - helperStart
        try Task.checkCancellation()
        try PremiumSession.check(epoch)
        var detail = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        if browserCopy != nil, BrowserKeyFailure.isSaid(in: detail) { throw BrowserKeyFailure(status: nil) }
        if traceRequests {
            detail = detail.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
                let fields = line.split(separator: " ")
                if fields.first == "YT_LITE_PHASE" {
                    if fields.count == 3, ["extraction_wall", "extraction_cpu"].contains(fields[1]),
                       let duration = Double(fields[2]), duration.isFinite, duration >= 0 {
                        playbackTimings["\(fields[1])_seconds", default: 0] += duration
                    }
                    return false
                }
                guard let marker = fields.first, marker == "YT_LITE_REQUEST" || marker == "YT_LITE_BODY" else { return true }
                if fields.count == 3, ["player_api", "player_script", "watch_page", "other"].contains(fields[1]),
                   let duration = Double(fields[2]), duration.isFinite, duration >= 0 {
                    if marker == "YT_LITE_REQUEST" {
                        playbackTimings["\(fields[1])_requests", default: 0] += 1
                        playbackTimings["\(fields[1])_open_seconds", default: 0] += duration
                    } else {
                        playbackTimings["\(fields[1])_read_seconds", default: 0] += duration
                    }
                }
                return false
            }.joined(separator: "\n")
        }
        if status != 0, RequestPacer.isThrottle(message: detail) { await RequestPacer.youTube.throttled() }
        if authenticated && Self.sessionRejected(detail) {
            // After a forced refresh the saved session is the one just rejected.
            if freshProfile != nil, !forceBrowserRefresh, !useSavedSession, PremiumSession.read() != nil { return try await run(arguments, authenticated: true, useSavedSession: true) }
            if freshProfile == nil, !forceBrowserRefresh, !useSavedSession, PremiumSession.preferences.data(forKey: PreferenceKey.browserProfileBookmark) != nil {
                return try await run(arguments, authenticated: authenticated, browserCopy: browserCopy, forceBrowserRefresh: true, playbackRequest: playbackRequest)
            }
            throw AppFailure(message: FailureMessage.Kind.sessionRejected.message)
        }
        if status != 0, authenticated, freshProfile != nil, !useSavedSession, PremiumSession.read() != nil { return try await run(arguments, authenticated: true, useSavedSession: true) }
        guard status == 0 else {
            throw AppFailure(message: String(detail.suffix(1800)).isEmpty ? "YouTube didn’t answer. Try again." : String(detail.suffix(1800)),
                             causes: Self.causes(status: status, said: detail))
        }
        if authenticated { Self.noteAuthenticatedRun() }
        if freshProfile != nil {
            let account = try await Self.takeBrowserSession(try? Data(contentsOf: exportedCookies), epoch), saved = browserCopy == nil && PremiumSession.read() != nil
            if account == .other, !saved { throw AppFailure(message: "The browser profile is signed in to another account. Use Sign In Again in Settings to switch.") }
            // This run read as the other account, or perhaps did: its answer (their lists) isn't used. Asked again as the saved account.
            if account != .same, saved {
                return try await run(arguments, authenticated: true, useSavedSession: true, playbackRequest: playbackRequest)
            }
        }
        else if let cookieFile {
            // Keep cookies rotated by YouTube instead of discarding the helper's updated jar.
            if let jar = try? Data(contentsOf: cookieFile) { PremiumSession.keep(renewed: jar) }
        }
        if browserCopy != nil { PremiumSession.preferences.set(Date(), forKey: PreferenceKey.browserSessionRefreshedAt) }
        return try Data(contentsOf: browserCopy == nil ? outURL : exportedCookies)
    }

    /// How a run ended, for a report: its status, YouTube's, and which of these it said. The rest of its output may quote anything.
    static func causes(status: Int32, said: String) -> [AppFailure.Cause] {
        let known: [StaticString] = ["login required", "Sign in to confirm", "cookies are no longer valid", "database is locked", "no such table", "no such column", "UnicodeDecodeError",
                                     "Permission denied", "Operation not permitted", "CERTIFICATE_VERIFY_FAILED", "Traceback"]
        let answer = said.firstMatch(of: /HTTP Error (\d{3})\b/).flatMap { Int($0.1) }
        return [.init(what: "helper exit", code: Int(status))] + (answer.map { [.init(what: "HTTP", code: $0)] } ?? [])
            + known.filter { said.contains("\($0)") }.map { .init(what: $0) }
    }

    /// Cookies just read from the remembered browser profile. Only the same account's replace the saved session
    /// (`YouTubeAccount.copiedAccount`); unsure, the saved one stays and the next refresh asks again.
    private static func takeBrowserSession(_ copied: Data?, _ epoch: UUID) async throws -> YouTubeAccount.CopiedAccount {
        let account: YouTubeAccount.CopiedAccount = if let copied { await YouTubeAccount.copiedAccount(copied) } else { .unknown }
        try PremiumSession.check(epoch)
        switch account {
        case .same:
            if let copied, PremiumSession.read() != nil, PremiumSession.keep(renewed: copied) {
                dropRotatedCookies(); WarmResolver.shared.sessionReplaced()
            }
        case .other:
            FeedDiagnostics.record("net.account.refresh_other_account")
            NotificationCenter.default.post(name: .sessionAttention, object: nil, userInfo: [
                "message": "The browser profile FeatherTube signs in with is now signed in to another account. Nothing was changed here; use Sign In Again in Settings to switch."])
        case .unknown:
            FeedDiagnostics.record("net.account.refresh_unchecked")
        }
        PremiumSession.preferences.set(Date(), forKey: PreferenceKey.browserSessionRefreshedAt)
        return account
    }

    static let emptyCookieJar = BrowserCookies.jar([])

    /// At a helper run's turn at the pacer: the session it was asked under is still the one (`PremiumSession.generation`), and
    /// it wasn't cancelled meanwhile (unless it's one that finishes for the cache anyway).
    private static func stillWanted(_ epoch: UUID, finishWhenCancelled: Bool) throws {
        if !finishWhenCancelled { try Task.checkCancellation() }
        try PremiumSession.check(epoch)
    }

    static func sessionRejected(_ detail: String) -> Bool {
        ["cookies are no longer valid", "cookies have expired", "unable to log in", "not logged in"].contains(where: detail.lowercased().contains)
    }

    /// Options every helper run shares, one-shot or warm.
    static func sharedArguments(executable: URL) -> [String] {
        // Per helper version: the plugin enables a player cache that upstream doesn't version.
        let cache = AppFolders.caches.appendingPathComponent("Resolver").appendingPathComponent(helperVersion)
        var runtime: [String] = []
        let denoCandidates = [executable.deletingLastPathComponent().appendingPathComponent("deno"),
                              Bundle.main.resourceURL?.appendingPathComponent("deno"),
                              URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/.tools/deno")].compactMap { $0 }
        if let bundledDeno = denoCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            runtime = ["--js-runtimes", "deno:\(bundledDeno.path)"]
        }
        return ["--cache-dir", cache.path, "--socket-timeout", "10", "--retries", "1"] + runtime
    }

    static func playbackCacheKey(_ url: URL, height: Int, av1: Bool) -> String {
        "\(url.absoluteString)#\(height)#\(av1 ? "av1" : "h264")#audio=\(UserDefaults.standard.string(forKey: PreferenceKey.preferredAudioLanguage) ?? "original")\(UserDefaults.standard.bool(forKey: PreferenceKey.evenVolume) ? "#even" : "")\(ProcessInfo.processInfo.isLowPowerModeEnabled ? "#lowpower" : "")"
    }
    /// AV1 only where the media engine decodes it in hardware.
    nonisolated static let hardwareAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    static func cachedPlayback(_ key: String) -> Stream? { streams[key] }

    /// A cached stream that failed to prepare (an expired or IP-bound URL) must be resolved again.
    static func evictPlayback(_ url: URL, height: Int, av1: Bool) {
        let key = playbackCacheKey(url, height: height, av1: av1)
        streams.forget(key)
        PlaybackCacheStore.forget(key)
    }

    /// Where a click's stream came from, for the startup log.
    enum PlaybackSource: String {
        case cache, joinedPrefetch = "joined_prefetch", resolved, joinFailed = "join_failed"

        var reusesStream: Bool { self == .cache || self == .joinedPrefetch }
    }

    func playback(_ url: URL, height: Int, av1: Bool) async throws -> Stream {
        try await playbackWithSource(url, height: height, av1: av1).stream
    }

    func playbackWithSource(_ url: URL, height: Int, av1: Bool) async throws -> (stream: Stream, source: PlaybackSource) {
        let cacheKey = Self.playbackCacheKey(url, height: height, av1: av1)
        if let stream = Self.cachedPlayback(cacheKey) { return (stream, .cache) }
        // Join a hover-intent resolution already under way instead of starting over. Only someone at the screen promotes it at
        // the pacer (look-ahead joining look-ahead stays background), and only a click makes it a click's.
        let epoch = PremiumSession.generation
        let interactive = RequestDemand.lane == .interactive
        do {
            if let stream = try await PlaybackPrefetch.join(cacheKey, promoting: interactive, urgent: interactive && urgency.isRaised) {
                return (stream, .joinedPrefetch)
            }
        } catch {
            try Task.checkCancellation()
            try PremiumSession.check(epoch)
            // A paid video's answer won't change for asking again.
            if FailureMessage.Kind(message: FailureMessage.summary(error.localizedDescription)) == .paid { throw error }
            let retry = try await resolvePlayback(url, height: height, av1: av1)
            PlaybackPrefetch.noteResolved()
            return (retry, .joinFailed)
        }
        try Task.checkCancellation()
        try PremiumSession.check(epoch)
        if let stream = Self.cachedPlayback(cacheKey) { return (stream, .cache) }
        let stream = try await resolvePlayback(url, height: height, av1: av1)
        PlaybackPrefetch.noteResolved()
        return (stream, .resolved)
    }

    /// Every playback resolve, a click's, a hover's or look-ahead's. A private or removed video's failure is kept
    /// (`UnavailableVideoStore`), so the feeds leave it out; a success clears it.
    func resolvePlayback(_ url: URL, height: Int, av1: Bool) async throws -> Stream {
        do {
            let stream = try await resolvePlaybackOnce(url, height: height, av1: av1)
            UnavailableVideoStore.shared.noteResolved(url)
            return stream
        } catch {
            UnavailableVideoStore.shared.noteFailure(error, url: url)
            throw error
        }
    }

    /// The checks' stand-ins for the native sources.
    static var standIns: [any MediaSource]?

    /// The sources in this process, first to last. Development: `--no-native-premium` leaves out the account's and
    /// `--no-native-resolve` the rest, for comparisons.
    static func nativeSources(signedIn: Bool) -> [any MediaSource] {
        // A substitute helper (the checks' fixtures) owns every answer, unless the checks also stand in for these.
        let sources = standIns ?? (ProcessInfo.processInfo.environment["FEATHERTUBE_YTDLP"] == nil ? MediaEngine.order(signedIn: signedIn) : [])
        return sources.filter { !PremiumSession.devFlag($0.asksAccount ? "--no-native-premium" : "--no-native-resolve") }
    }

    private func resolvePlaybackOnce(_ url: URL, height: Int, av1: Bool) async throws -> Stream {
        playbackTimings.removeAll(keepingCapacity: true)
        let signpost = Signposts.startup.beginInterval("Resolve", id: Signposts.startup.makeSignpostID())
        defer { Signposts.startup.endInterval("Resolve", signpost) }
        let epoch = PremiumSession.generation
        let cacheKey = Self.playbackCacheKey(url, height: height, av1: av1)
        let choice = MediaAsk.Choice(height: height, av1: av1 && Self.hardwareAV1,
                                     forceAV1: CommandLine.arguments.contains("--benchmark-av1") && PremiumSession.usesLocalSession && Self.hardwareAV1,
                                     lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                     audioLanguage: UserDefaults.standard.string(forKey: PreferenceKey.preferredAudioLanguage),
                                     evenVolume: UserDefaults.standard.bool(forKey: PreferenceKey.evenVolume))
        let videoID = VideoLink.videoID(in: url)
        let ask = MediaAsk(videoID: videoID, cookies: PremiumSession.read().map { YouTubeCookie.parse($0) }, choice: choice, urgency: urgency,
                           cookielessWillDo: nativeFirst, session: epoch)
        let sources = Self.nativeSources(signedIn: ask.signedIn)
            + [HelperSource(resolver: self, url: url, read: .lean), HelperSource(resolver: self, url: url, read: .full)]
        let answer: MediaAnswer
        do {
            defer {
                playbackTimings.merge(ask.log[\.timings]) { _, new in new }
                // Kept before the start reads it.
                if let videoID { AccountPlayback.remember(ask.log[\.extras], for: videoID, session: epoch) }
            }
            answer = try await MediaEngine.shared.resolve(ask, from: sources)
        }
        let stream = answer.stream
        try PremiumSession.check(epoch)
        if stream.isShort { throw AppFailure(message: "Shorts are disabled.") }
        let media = [stream.url].compactMap { $0 } + (stream.requested_formats ?? []).map(\.url)
            + (stream.formatSummaries ?? []).compactMap(\.url)
        // One without the account's formats is reused for ten minutes, not the hour: the next resolve may have them.
        let until = StreamExpiry.reuseUntil(media, now: Date(), cap: stream.withoutAccount ? 600 : 3600)
        Self.streams.keep(stream, for: cacheKey, until: until)
        // Live streams' manifests move on; only recordings are worth keeping past a relaunch.
        if stream.duration != nil, !stream.withoutAccount {
            PlaybackCacheStore.remember(key: cacheKey, until: until, lean: stream.lean, reply: answer.reply, videoID: videoID, inProcess: stream.answeredInProcess)
        }
        return stream
    }

    /// The helper's read of a video with these player clients (`HelperClients`).
    private func extract(_ url: URL, _ choice: MediaAsk.Choice, _ extractorArguments: String) async throws -> MediaAnswer {
        let format = HelperFormat.selector(av1: choice.av1, forceAV1: choice.forceAV1, lowPower: choice.lowPower,
                                           audioLanguage: choice.audioLanguage, evenVolume: choice.evenVolume)
        let data = try await run(["--no-playlist", "--skip-download", "--no-audio-multistreams", "--no-video-multistreams",
                                  "--extractor-args", extractorArguments, "--format-sort", "res:\(choice.height)", "--format", format,
                                  "--print", "%(.{url,title,webpage_url,channel,channel_id,uploader,width,height,fps,duration,vcodec,acodec,requested_formats,description,view_count,timestamp,chapters,subtitles,automatic_captions,heatmap})j",
                                  // Storyboards are listed first among the formats; a second line, already in memory, no request.
                                  "--print", "%(formats.:4.{format_note,width,columns,rows,fps,fragments})j",
                                  // All rendition URLs arrive in this same extraction; no per-quality helper calls during adaptation.
                                  "--print", "%(formats.:.{height,width,fps,vcodec,acodec,ext,protocol,url,has_drm,tbr,format_id,language,language_preference,format_note})j", "--", url.absoluteString], authenticated: true, playbackRequest: true, finishWhenCancelled: true)
        // Tens to hundreds of KB (captions lists, heatmap, storyboards): decoded off the main actor, which also serves hover
        // prefetches while the grid scrolls.
        let decodeStart = ProcessInfo.processInfo.systemUptime
        defer { playbackTimings["decode_seconds", default: 0] += ProcessInfo.processInfo.systemUptime - decodeStart }
        return try await Task.detached(priority: qualityOfService == .userInitiated ? .userInitiated : .utility) {
            MediaAnswer(reply: data, stream: try Resolver.decodeStream(data))
        }.value
    }

    /// The lean extraction skips the 1.3 MB watch page, which takes about 0.7 s and holds nothing playback needs: chapters, the
    /// heatmap and the channel's name follow from `next` (WatchMarks). A video it can't serve (live, or anything new from
    /// YouTube) gets the full one, and repeated failures leave lean off for a while so each open isn't paying twice.
    fileprivate func leanAnswer(_ url: URL, _ ask: MediaAsk) async throws -> MediaAnswer {
        guard Self.leanAllowed else { throw SourceFailure(.video("off")) }
        do {
            var answer = try await extract(url, ask.choice, HelperClients.signedInLean)
            guard (answer.stream.requested_formats?.count ?? 0) > 1 else { throw SourceFailure(.video("incomplete")) }
            Self.leanFailures = 0
            answer.stream.lean = true
            return answer
        } catch {
            try Task.checkCancellation()
            try PremiumSession.check(ask.session)
            if FailureMessage.isConnectionFailure(error) { throw error }
            // The account's own refusal: the full read would hear the same, and it says nothing about the lean read.
            switch FailureMessage.Kind(message: FailureMessage.summary(error.localizedDescription)) {
            case .paid, .privateVideo, .membersOnly, .ageRestricted, .regionBlocked, .upcoming: throw error
            default: break
            }
            Self.leanFailures += 1
            throw error as? SourceFailure ?? SourceFailure(.video("helper"))
        }
    }

    fileprivate func fullAnswer(_ url: URL, _ ask: MediaAsk, leanMissed: Bool) async throws -> MediaAnswer {
        let live = ask.log[\.live], answer: MediaAnswer
        do { answer = try await extract(url, ask.choice, HelperClients.full(signedOut: !ask.signedIn, live: live)) } catch where !ask.signedIn && !live
            && HelperClients.missedFormat(error.localizedDescription) {
            // A live stream the native request didn't get to say was one (it was off, or not asked).
            try Task.checkCancellation()
            try PremiumSession.check(ask.session)
            playbackTimings["helper_live_retry"] = 1
            answer = try await extract(url, ask.choice, HelperClients.signedOutLive)
        }
        // A live stream is expected to miss (lean skips HLS, all it has); it says nothing about the next upload.
        if leanMissed, answer.stream.duration == nil { Self.leanFailures = max(0, Self.leanFailures - 1) }
        return answer
    }
}

/// yt-dlp, the last asked. Signed in, first its lean read; signed out there's no lean one: without the watch page there's no
/// visitor data, and YouTube refused it outright.
struct HelperSource: MediaSource {
    enum Read { case lean, full }
    let resolver: Resolver, url: URL, read: Read
    var name: String { read == .lean ? "helper_lean" : "helper_full" }
    /// They're the account's, but say nothing of the account's path in this process (`PremiumHealth`).
    let asksAccount = false

    func wanted(_ ask: MediaAsk, after failures: [SourceFailure]) -> Bool { read == .full || ask.signedIn }
    func answer(_ ask: MediaAsk, _ engine: MediaEngine) async throws -> MediaAnswer {
        switch read {
        case .lean: try await resolver.leanAnswer(url, ask)
        case .full: try await resolver.fullAnswer(url, ask, leanMissed: ask.log[\.timings]["helper_lean_miss_off"] == nil && ask.log[\.timings]["helper_lean"] == 0)
        }
    }
}
