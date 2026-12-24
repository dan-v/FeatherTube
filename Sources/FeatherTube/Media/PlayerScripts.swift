import Foundation
import TubeCore

/// One of YouTube's player files (`PlayerChallenge.PlayerFile`): its current version and signature timestamp, with the script and
/// its preprocessed form on disk, per version. A version becomes current only once it's preprocessed, so a click never pays for the parse.
actor PlayerScripts {
    /// The app's, one a file.
    static func shared(_ file: PlayerChallenge.PlayerFile) -> PlayerScripts { file == .main ? main : tcl }
    private static let main = PlayerScripts(.main), tcl = PlayerScripts(.tcl)
    private let file: PlayerChallenge.PlayerFile
    init(_ file: PlayerChallenge.PlayerFile) { self.file = file }
    static let defaultsKey = "nativePremiumPlayer"

    struct Current: Sendable, Equatable {
        let version: String
        let signatureTimestamp: Int
        let folder: URL
        var file = PlayerChallenge.PlayerFile.main
        private var suffix: String { file == .main ? "" : "-" + file.rawValue }
        var script: URL { folder.appendingPathComponent("base\(suffix).js") }
        var preprocessed: URL { preprocessed(by: Solver.fingerprint) }
        /// Named for the solver that wrote it: an updated solver reads the player afresh.
        func preprocessed(by solver: String) -> URL { folder.appendingPathComponent("preprocessed\(suffix)-\(solver).js") }
    }

    private var known: (current: Current, checked: Date)?
    private var loadedSaved = false
    private var refreshing: Task<Current, Error>?
    private var forcedAt = Date.distantPast
    /// How long a version is used before `iframe_api` is asked again (in the background).
    private let freshFor: TimeInterval = 3600

    static let folder = AppFolders.caches.appendingPathComponent("NativePremium", isDirectory: true)

    /// What a click uses: the current version, when its preprocessed script is on disk. A version past its hour is used as it
    /// is while `iframe_api` is asked again in the background.
    func ready() -> Current? {
        if !loadedSaved { loadedSaved = true; known = saved() }
        guard let found = known, FileManager.default.fileExists(atPath: found.current.preprocessed.path) else { return nil }
        if Date().timeIntervalSince(found.checked) > freshFor, refreshing == nil {
            known = (found.current, Date())
            Task(priority: .utility) { _ = try? await self.refresh() }
        }
        return found.current
    }

    /// A usable version, fetched and preprocessed first if there's none (look-ahead, the warm-up).
    func prepared() async throws -> Current {
        if let ready = ready() { return ready }
        return try await refresh()
    }

    /// After a solve failed with `version`: the current version, if YouTube has moved on from it (at most once in five minutes).
    /// YouTube still on that version: its preprocessed script is made again from `base.js` (a damaged file looks like this), and
    /// the retry is with that. A version that still fails its self-test is left unusable until the next launch.
    func refresh(replacing version: String) async throws -> Current? {
        guard Date().timeIntervalSince(forcedAt) > 5 * 60, !unusable.contains(version) else { return nil }
        forcedAt = Date()
        if let found = known?.current, found.version == version {
            try? FileManager.default.removeItem(at: found.preprocessed)
            Solver.shared.forget()
        }
        return try await refresh()
    }
    /// Versions whose preprocessing failed (the solver can't read that player): not tried again this launch.
    private var unusable: Set<String> = []

    /// Asks `iframe_api` for the version; one not seen yet is fetched and preprocessed, and only then is it current.
    func refresh() async throws -> Current {
        if let refreshing { return try await refreshing.value }
        let task = Task { try await self.load() }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func load() async throws -> Current {
        NativePremium.note("net.native_premium.iframe_api")
        let (page, _) = try await MediaEngine.session.data(from: URL(string: "https://www.youtube.com/iframe_api")!)
        guard let version = PlayerChallenge.playerVersion(inIframeAPI: String(decoding: page, as: UTF8.self)),
              let url = PlayerChallenge.playerURL(version: version, file: file) else { throw URLError(.cannotParseResponse) }
        if let found = known?.current, found.version == version, FileManager.default.fileExists(atPath: found.preprocessed.path) {
            return use(found)
        }
        let script = Current(version: version, signatureTimestamp: 0, folder: Self.folder.appendingPathComponent(version, isDirectory: true), file: file)
        let text: String
        if let existing = try? String(contentsOf: script.script, encoding: .utf8) {
            text = existing
        } else {
            NativePremium.note("net.native_premium.player_script")
            let (data, response) = try await MediaEngine.session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count > 100_000, data.count < 20_000_000 else { throw URLError(.badServerResponse) }
            try FileManager.default.createDirectory(at: script.folder, withIntermediateDirectories: true)
            try AppFolders.writePrivate(data, to: script.script)
            text = String(decoding: data, as: UTF8.self)
        }
        guard let sts = PlayerChallenge.signatureTimestamp(inPlayer: text) else { throw URLError(.cannotParseResponse) }
        let current = Current(version: version, signatureTimestamp: sts, folder: script.folder, file: file)
        if !FileManager.default.fileExists(atPath: current.preprocessed.path) {
            // A version already known unreadable isn't parsed again, but a newer solver may still read it (`recover` asks at most
            // every 12 hours).
            if unusable.contains(version) {
                guard file == .main, await SolverUpdate.recover(reading: current) else { throw URLError(.cannotDecodeContentData) }
                unusable.remove(version)
                return use(current)
            }
            do { try await Solver.preprocess(current) } catch {
                // The shipped solver can't read it: a newer release of the solver may (YouTube's changes are usually answered
                // within days). One that does is used from here on, and this version is current after all.
                // Never for the backups' file alone: the one that reads it might not read the first source's.
                if file == .main, await SolverUpdate.recover(reading: current) { return use(current) }
                unusable.insert(version)
                NativePremium.note("net.native_premium.preprocess_failed")
                if file == .main { NativePremium.noteUnreadablePlayer(version) }
                // Here too: YouTube ships a player most days, 3 MB each, and a solver that can't read one can't read the next.
                prune(keeping: [version, known?.current.version].compactMap { $0 })
                throw error
            }
        }
        return use(current)
    }

    /// `current` is preprocessed: it's the version clicks use from now on.
    private func use(_ current: Current) -> Current {
        let before = known?.current.version
        known = (current, Date())
        save(current)
        if file == .main { UserDefaults.standard.removeObject(forKey: NativePremium.unreadableKey) }
        prune(keeping: [current.version, before].compactMap { $0 })
        return current
    }

    private var key: String { file == .main ? Self.defaultsKey : Self.defaultsKey + "." + file.rawValue }

    private func saved() -> (Current, Date)? {
        guard let entry = UserDefaults.standard.dictionary(forKey: key),
              let version = entry["version"] as? String, PlayerChallenge.playerURL(version: version) != nil,
              let sts = entry["sts"] as? Int, let date = entry["checked"] as? Date else { return nil }
        return (Current(version: version, signatureTimestamp: sts, folder: Self.folder.appendingPathComponent(version, isDirectory: true), file: file), date)
    }

    private func save(_ current: Current) {
        UserDefaults.standard.set(["version": current.version, "sts": current.signatureTimestamp, "checked": Date()], forKey: key)
    }

    /// The current version and the one before it stay (a resolve may be using it), and the other files' current ones; older ones go.
    private func prune(keeping versions: [String]) {
        let others = PlayerChallenge.PlayerFile.allCases.compactMap {
            UserDefaults.standard.dictionary(forKey: $0 == .main ? Self.defaultsKey : Self.defaultsKey + "." + $0.rawValue)?["version"] as? String
        }
        let keep = Set(versions + others)
        guard let entries = try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil) else { return }
        for entry in entries where !keep.contains(entry.lastPathComponent) && PlayerChallenge.playerURL(version: entry.lastPathComponent) != nil {
            try? FileManager.default.removeItem(at: entry)
        }
    }
}
