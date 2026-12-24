import Foundation
import Darwin
import TubeCore

/// One helper process that stays up between resolves (see `feathertube_serve.py`), so a click doesn't pay for
/// interpreter start-up, imports, new TLS connections and a fresh JavaScript runtime each time: a resolve drops
/// from about 1.1 s to about 0.5 s. It starts when the app expects playback and stops after a few idle minutes,
/// when the session changes, or on any protocol trouble; every caller falls back to a one-shot helper then.
@MainActor
final class WarmResolver {
    static let shared = WarmResolver()

    private init() {
        // A helper that dies between requests must surface as a write error here, not end the app.
        signal(SIGPIPE, SIG_IGN)
    }
    static let settingKey = "warmResolver"
    static let idleLimit: TimeInterval = 8 * 60

    struct Reply {
        let status: Int32
        let out: Data
        let err: String
    }

    private var process: Process?
    private var input: FileHandle?
    private var directory: URL?
    private var pending: [String: CheckedContinuation<Reply, Error>] = [:]
    private var ready = false
    private var readyWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var idleTimer: DispatchWorkItem?
    private var generation: UUID?
    private var failures = 0
    private var lastFailure = Date.distantPast
    /// Three failures in a row (an install that can't serve, a network that keeps timing out) send callers to one-shot
    /// helpers, but only for a while: a days-long session shouldn't stay on the slow path after one bad stretch.
    private var healthy: Bool {
        if failures >= 3, Date().timeIntervalSince(lastFailure) > 5 * 60 { failures = 0 }
        return failures < 3
    }
    private func noteFailure() { failures += 1; lastFailure = Date() }
    private(set) var inFlight = 0
    /// Its jar is from before the saved session was replaced by the browser's: it isn't written back, and the process starts over once it's idle.
    private(set) var hasOldCookies = false
    func sessionReplaced() {
        guard process != nil else { return }
        hasOldCookies = true
        if inFlight == 0 { stop() }
    }

    /// The private folder that holds this process's cookie jar; nil when no process is running.
    var cookieURL: URL? { directory?.appendingPathComponent("cookies.txt") }

    /// Only the bundled helper with its plugins can serve; a test or substitute helper runs one-shot.
    static var available: Bool {
        guard UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true,
              ProcessInfo.processInfo.environment["FEATHERTUBE_YTDLP"] == nil,
              let plugins = pluginsURL,
              FileManager.default.fileExists(atPath: plugins.appendingPathComponent("plugins/yt_dlp_plugins/extractor/feathertube_serve.py").path),
              let executable = Resolver.executable, executable.lastPathComponent == "yt-dlp_macos" else { return false }
        return true
    }

    static var pluginsURL: URL? {
        [Bundle.main.resourceURL?.appendingPathComponent("HelperPlugins"),
         URL(fileURLWithPath: FileManager.default.currentDirectoryPath + "/Resources/HelperPlugins")]
            .compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Start ahead of demand (app activation, a feed on screen, a hover) when a session exists. Signed out it starts with the
    /// first resolve instead, so a launch with nothing to play runs no helper. Either way the native resolve's connection opens.
    func warm() {
        let native = Resolver.nativeSources(signedIn: PremiumSession.read() != nil)
        if !native.isEmpty { Task(priority: .utility) { await MediaEngine.shared.preconnect() } }
        // Signed in, starts are the account's own answer from this process (`PlayerSource`): the helper starts only when a
        // resolve misses and needs it.
        if native.contains(where: \.asksAccount), MediaEngine.shared.asksAccount {
            Task(priority: .utility) { await MediaEngine.shared.prewarm() }
            Resolver.keepSessionFresh()
            return
        }
        guard Self.available, healthy, PremiumSession.read() != nil else { return }
        if process == nil { launch() }
        scheduleIdle()
    }

    func stop() {
        Resolver.flushRotatedCookies()
        idleTimer?.cancel(); idleTimer = nil
        let child = process
        process = nil
        try? input?.close()
        input = nil
        ready = false
        for waiter in readyWaiters.values { waiter.resume(returning: false) }
        readyWaiters.removeAll()
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values { continuation.resume(throwing: WarmUnavailable()) }
        if let child, child.isRunning {
            child.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [weak child] in
                if let child, child.isRunning { kill(child.processIdentifier, SIGKILL) }
            }
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        hasOldCookies = false
    }

    struct WarmUnavailable: Error {
        /// The request itself ran out of time; a one-shot retry would most likely wait as long again.
        var timedOut = false
    }

    /// Runs one helper invocation in the warm process. Throws `WarmUnavailable` when the caller should
    /// fall back to a one-shot helper. A cancellation stops waiting without disturbing the process, unless
    /// `finishWhenCancelled`: then the caller keeps waiting for the answer it already paid for (a resolve
    /// abandoned by a hover that moved on still lands in the playback cache) and checks cancellation itself.
    func run(_ arguments: [String], cookies: Data, timeout: TimeInterval = 45, finishWhenCancelled: Bool = false) async throws -> Reply {
        guard Self.available, healthy else { throw WarmUnavailable() }
        if generation != PremiumSession.generation || hasOldCookies && inFlight == 0 { stop() }
        if process == nil { launch() }
        guard let cookieURL else { throw WarmUnavailable() }
        // The process keeps its own rotated jar in memory; the file only seeds a fresh process.
        if !FileManager.default.fileExists(atPath: cookieURL.path) {
            try AppFolders.writePrivate(cookies, to: cookieURL)
        }
        scheduleIdle()
        let ready = await waitUntilReady(cancellable: !finishWhenCancelled)
        try Task.checkCancellation()   // nothing has been asked yet, so nothing is wasted by stopping here
        guard ready else { throw WarmUnavailable() }
        let id = UUID().uuidString
        let request = try JSONSerialization.data(withJSONObject: ["id": id, "args": ["--cookies", cookieURL.path] + arguments])
        inFlight += 1
        defer { inFlight -= 1; scheduleIdle() }
        let deadline = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let waiting = self.pending.removeValue(forKey: id) else { return }
                waiting.resume(throwing: WarmUnavailable(timedOut: true))
                // A stuck extraction may hold yt-dlp's state; start over rather than reuse it.
                self.noteFailure()
                self.stop()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard let input else { continuation.resume(throwing: WarmUnavailable()); return }
                pending[id] = continuation
                do { try input.write(contentsOf: request + Data([0x0A])) } catch {
                    pending[id] = nil
                    continuation.resume(throwing: WarmUnavailable())
                }
            }
        } onCancel: {
            guard !finishWhenCancelled else { return }
            Task { @MainActor in self.pending.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
        }
    }

    private func waitUntilReady(cancellable: Bool) async -> Bool {
        if ready { return true }
        guard process != nil else { return false }
        // A click that's moved on stops waiting for the start (up to 20 s), and its place at the pacer goes with it.
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if cancellable && Task.isCancelled { continuation.resume(returning: false) } else { readyWaiters[id] = continuation }
            }
        } onCancel: {
            guard cancellable else { return }
            Task { @MainActor in self.readyWaiters.removeValue(forKey: id)?.resume(returning: false) }
        }
    }

    private func scheduleIdle() {
        idleTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.inFlight == 0 { self.stop() } else { self.scheduleIdle() }
            }
        }
        idleTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleLimit, execute: work)
    }

    private func launch() {
        guard let executable = Resolver.executable, let plugins = Self.pluginsURL else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(PrivateScratch.name("warm"))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        } catch { return }
        let child = Process()
        child.qualityOfService = .userInitiated
        child.executableURL = executable
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:") + (environment["PATH"] ?? "")
        environment["FEATHERTUBE_SERVE"] = "1"
        environment["FEATHERTUBE_TRACE_REQUESTS"] = nil
        environment["TMPDIR"] = folder.path
        child.environment = environment
        child.arguments = ["--ignore-config", "--no-plugin-dirs", "--plugin-dirs", plugins.path] + Resolver.sharedArguments(executable: executable)
            + ["--", "feathertube:serve"]
        let stdin = Pipe(), stdout = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        // Lines are cut on the handle's own serial queue and delivered through the main queue in order.
        let lines = LineSplitter()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            for line in lines.append(data) {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(line, from: child) } }
            }
        }
        child.terminationHandler = { [weak self] ended in
            Task { @MainActor in
                guard let self, self.process === ended else { return }
                self.noteFailure()
                self.stop()
            }
        }
        do { try child.run() } catch {
            try? FileManager.default.removeItem(at: folder)
            noteFailure()
            return
        }
        process = child
        input = stdin.fileHandleForWriting
        directory = folder
        generation = PremiumSession.generation
        ready = false
        FeedDiagnostics.record("net.helper.warm_launch")
        // A helper that never reports ready (a broken install, a hung import) must not hold callers.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self, weak child] in
            MainActor.assumeIsolated {
                guard let self, let child, self.process === child, !self.ready else { return }
                self.noteFailure()
                self.stop()
            }
        }
    }

    private func receive(_ line: Data, from child: Process) {
        guard child === process,
              let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        if object["ready"] as? Bool == true {
            ready = true
            for waiter in readyWaiters.values { waiter.resume(returning: true) }
            readyWaiters.removeAll()
            return
        }
        guard let id = object["id"] as? String, let continuation = pending.removeValue(forKey: id) else { return }
        failures = 0   // an answer, not only a start: one that starts and then hangs or dies each time has to reach the limit
        let status = (object["status"] as? NSNumber)?.int32Value ?? 1
        continuation.resume(returning: Reply(status: status, out: Data(((object["out"] as? String) ?? "").utf8),
                                             err: (object["err"] as? String) ?? ""))
    }
}

/// Splits a byte stream into lines; used only from one file handle's serial readability queue. A playback reply is
/// hundreds of KB arriving in pipe-sized chunks, so each chunk is searched once (memchr from where the last search
/// stopped) rather than the whole growing buffer again: rescanning cost seconds per reply in a debug build.
private final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private var searched = 0

    func append(_ data: Data) -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        var start = 0
        buffer.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var from = searched
            while from < raw.count, let hit = memchr(base + from, 0x0A, raw.count - from) {
                let newline = base.distance(to: UnsafeRawPointer(hit))
                lines.append(Data(bytes: base + start, count: newline - start))
                start = newline + 1
                from = start
            }
        }
        if start > 0 { buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + start)) }
        searched = buffer.count
        // One reply is at most a few MB; anything far larger is not this protocol.
        if buffer.count > 64 << 20 { buffer.removeAll(); searched = 0 }
        return lines
    }
}
