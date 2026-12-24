import CryptoKit
import Foundation

/// The player solver's own releases (yt-dlp's EJS, on GitHub): what the app fetches when the solver it ships can't read
/// YouTube's current player, so Premium recovers without a new build. Only a release whose two scripts carry SHA-256 digests
/// is taken, each download must match its digest, and it's used only after it reads that same player (`Solver`).
public struct SolverRelease: Equatable, Sendable {
    public struct Asset: Equatable, Sendable {
        public let url: URL
        public let sha256: String
        public init(url: URL, sha256: String) { self.url = url; self.sha256 = sha256 }
    }
    public let tag: String
    public let lib: Asset
    public let core: Asset

    public static let latestURL = URL(string: "https://api.github.com/repos/yt-dlp/ejs/releases/latest")!
    /// The largest script taken (lib is about 140 KB, core 12 KB).
    static let maxBytes = 2_000_000
    /// How often, at most, the release is asked for while the shipped solver keeps failing.
    public static let interval: TimeInterval = 12 * 3600

    /// GitHub's answer for a release; nil for a draft, a prerelease, or one missing either script or its digest.
    public static func parse(_ data: Data) -> SolverRelease? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = root["tag_name"] as? String, !tag.isEmpty,
              root["draft"] as? Bool != true, root["prerelease"] as? Bool != true,
              let assets = root["assets"] as? [[String: Any]] else { return nil }
        func asset(_ name: String) -> Asset? {
            guard let entry = assets.first(where: { $0["name"] as? String == name }),
                  let link = entry["browser_download_url"] as? String, let url = URL(string: link), url.scheme == "https",
                  url.host == "github.com" || url.host?.hasSuffix(".githubusercontent.com") == true,
                  let digest = entry["digest"] as? String, digest.hasPrefix("sha256:") else { return nil }
            let hex = String(digest.dropFirst("sha256:".count)).lowercased()
            guard hex.count == 64, hex.allSatisfy(\.isHexDigit) else { return nil }
            return Asset(url: url, sha256: hex)
        }
        guard let lib = asset("yt.solver.lib.min.js"), let core = asset("yt.solver.core.min.js") else { return nil }
        return SolverRelease(tag: tag, lib: lib, core: core)
    }

    public static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// A downloaded script is the release's own: its size in bounds and its digest the one GitHub gives.
    public static func matches(_ data: Data, _ asset: Asset) -> Bool {
        data.count > 1000 && data.count <= maxBytes && sha256(data) == asset.sha256
    }

    /// What's kept of an adopted release, next to its two scripts.
    public struct Adopted: Codable, Equatable, Sendable {
        public let tag: String
        public let lib: String
        public let core: String
        /// The solver the app shipped with when this one replaced it: a build that ships another drops it.
        public let shipped: String
        public let at: Date
        public init(tag: String, lib: String, core: String, shipped: String, at: Date) {
            self.tag = tag; self.lib = lib; self.core = core; self.shipped = shipped; self.at = at
        }

        /// Still the one to use: its scripts unchanged on disk, and the app still ships the solver it replaced (a new build
        /// brings its own, newer or tested with it).
        public func usable(lib libData: Data, core coreData: Data, shipped now: String) -> Bool {
            shipped == now && SolverRelease.sha256(libData) == lib && SolverRelease.sha256(coreData) == core
        }
    }
}
