import Foundation
import TubeCore

/// When the solver the app ships can't read YouTube's current player, Premium stops. The
/// solver's own project usually answers YouTube's change within days, so this asks GitHub for its latest release, at most every
/// 12 hours and only while the shipped solver is failing, and takes it only if
///   - GitHub gives SHA-256 digests for both scripts and each download matches its digest, and
///   - it reads the very player the shipped one couldn't (the same self-test every player passes before it's used).
/// It then lasts until a build ships a different solver. The scripts run in JavaScriptCore with nothing of the app's exposed,
/// as the shipped ones do. Nothing about you is sent: one request to GitHub's API and two downloads.
enum SolverUpdate {
    private static let checkedKey = "solverUpdateChecked"
    private static var folder: URL { AppFolders.support.appendingPathComponent("Solver", isDirectory: true) }
    private static var manifest: URL { folder.appendingPathComponent("adopted.json") }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    /// The adopted release's solver, if there is one still good for this build (see `SolverRelease.Adopted.usable`); one that
    /// isn't is removed.
    static func adopted(shipped: String) -> (source: String, record: SolverRelease.Adopted)? {
        guard let data = try? Data(contentsOf: manifest),
              let record = try? JSONDecoder().decode(SolverRelease.Adopted.self, from: data) else { return nil }
        let lib = try? Data(contentsOf: folder.appendingPathComponent("lib.min.js"))
        let core = try? Data(contentsOf: folder.appendingPathComponent("core.min.js"))
        guard let lib, let core, record.usable(lib: lib, core: core, shipped: shipped) else {
            try? FileManager.default.removeItem(at: folder)
            NativePremium.note("net.native_premium.solver_update_dropped")
            return nil
        }
        return (PlayerChallenge.solverSource(lib: String(decoding: lib, as: UTF8.self), core: String(decoding: core, as: UTF8.self)), record)
    }

    /// After the solver in use failed to read `player`: true when a newer release read it and is now the solver.
    static func recover(reading player: PlayerScripts.Current) async -> Bool {
        let next = UserDefaults.standard.object(forKey: checkedKey) as? Date ?? .distantPast
        guard Date() >= next else { return false }
        // Asked again in 12 hours once GitHub has answered; an hour if it couldn't be reached (offline, say).
        UserDefaults.standard.set(Date().addingTimeInterval(3600), forKey: checkedKey)
        NativePremium.note("net.native_premium.solver_update_check")
        do {
            var request = URLRequest(url: SolverRelease.latestURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("FeatherTube", forHTTPHeaderField: "User-Agent")
            let (answer, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let release = SolverRelease.parse(answer) else {
                NativePremium.note("net.native_premium.solver_update_unreadable"); return false
            }
            UserDefaults.standard.set(Date().addingTimeInterval(SolverRelease.interval), forKey: checkedKey)
            // The release we're already running: nothing newer yet.
            guard Solver.active?.checksums != [release.lib.sha256, release.core.sha256] else {
                NativePremium.note("net.native_premium.solver_update_none"); return false
            }
            let lib = try await download(release.lib), core = try await download(release.core)
            let source = PlayerChallenge.solverSource(lib: String(decoding: lib, as: UTF8.self), core: String(decoding: core, as: UTF8.self))
            let output = player.preprocessed(by: Solver.fingerprint(of: source))
            do { try await Solver.preprocess(player, with: source, to: output) } catch {
                NativePremium.note("net.native_premium.solver_update_also_fails"); return false
            }
            // Written whole beside the folder, then swapped in: a failed write leaves the solver that was there as it was.
            let staging = folder.deletingLastPathComponent().appendingPathComponent("Solver-new", isDirectory: true)
            try? FileManager.default.removeItem(at: staging)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try AppFolders.writePrivate(lib, to: staging.appendingPathComponent("lib.min.js"))
            try AppFolders.writePrivate(core, to: staging.appendingPathComponent("core.min.js"))
            let record = SolverRelease.Adopted(tag: release.tag, lib: release.lib.sha256, core: release.core.sha256,
                                               shipped: Solver.shippedFingerprint, at: Date())
            try AppFolders.writePrivate(try JSONEncoder().encode(record), to: staging.appendingPathComponent("adopted.json"))
            if FileManager.default.fileExists(atPath: folder.path) {
                _ = try FileManager.default.replaceItemAt(folder, withItemAt: staging)
            } else {
                try FileManager.default.moveItem(at: staging, to: folder)
            }
            Solver.use(source, origin: "ejs " + release.tag, checksums: [release.lib.sha256, release.core.sha256])
            NativePremium.note("net.native_premium.solver_update_adopted")
            return true
        } catch {
            NativePremium.note("net.native_premium.solver_update_failed")
            return false
        }
    }

    private static func download(_ asset: SolverRelease.Asset) async throws -> Data {
        var request = URLRequest(url: asset.url)
        request.setValue("FeatherTube", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, SolverRelease.matches(data, asset) else { throw URLError(.badServerResponse) }
        return data
    }
}
