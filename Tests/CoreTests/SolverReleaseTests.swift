import Foundation
import Testing
import TubeCore

@Suite struct SolverReleaseTests {
    @Test func solverRelease() {
        let digest = String(repeating: "ab", count: 32)
        func release(_ assets: [[String: Any]], extra: [String: Any] = [:]) -> Data {
            try! JSONSerialization.data(withJSONObject: ["tag_name": "0.9.1", "assets": assets].merging(extra) { $1 })
        }
        func asset(_ name: String, url: String? = nil, digest: String? = "sha256:" + digest) -> [String: Any] {
            var entry: [String: Any] = ["name": name, "browser_download_url": url ?? "https://github.com/yt-dlp/ejs/releases/download/0.9.1/\(name)"]
            if let digest { entry["digest"] = digest }
            return entry
        }
        let both = [asset("yt.solver.lib.min.js"), asset("yt.solver.core.min.js"), asset("yt.solver.lib.js")]
        guard let parsed = SolverRelease.parse(release(both)) else { Issue.record("a release with both scripts"); return }
        #expect(parsed.tag == "0.9.1" && parsed.lib.sha256 == digest && parsed.core.url.lastPathComponent == "yt.solver.core.min.js")
        #expect(SolverRelease.parse(release([asset("yt.solver.lib.min.js")])) == nil, "core missing")
        #expect(SolverRelease.parse(release([asset("yt.solver.lib.min.js", digest: nil), asset("yt.solver.core.min.js")])) == nil, "no digest")
        #expect(SolverRelease.parse(release([asset("yt.solver.lib.min.js", digest: "md5:00"), asset("yt.solver.core.min.js")])) == nil, "not SHA-256")
        #expect(SolverRelease.parse(release([asset("yt.solver.lib.min.js", url: "http://github.com/x"), asset("yt.solver.core.min.js")])) == nil, "not HTTPS")
        #expect(SolverRelease.parse(release([asset("yt.solver.lib.min.js", url: "https://example.com/x"), asset("yt.solver.core.min.js")])) == nil, "not GitHub")
        #expect(SolverRelease.parse(release(both, extra: ["prerelease": true])) == nil && SolverRelease.parse(release(both, extra: ["draft": true])) == nil)
        #expect(SolverRelease.parse(Data("{\"message\":\"API rate limit exceeded\"}".utf8)) == nil)
        // Downloads: the digest and size decide.
        let script = Data(repeating: 0x61, count: 5000)
        let good = SolverRelease.Asset(url: parsed.lib.url, sha256: SolverRelease.sha256(script))
        #expect(SolverRelease.matches(script, good))
        #expect(!SolverRelease.matches(script + Data([0x62]), good), "a changed byte")
        #expect(!SolverRelease.matches(Data(), SolverRelease.Asset(url: parsed.lib.url, sha256: SolverRelease.sha256(Data()))), "empty")
        // An adopted release lasts while its files are untouched and the app ships the same solver.
        let core = Data(repeating: 0x63, count: 2000)
        let adopted = SolverRelease.Adopted(tag: "0.9.1", lib: SolverRelease.sha256(script), core: SolverRelease.sha256(core), shipped: "e6fe0d53", at: Date())
        #expect(adopted.usable(lib: script, core: core, shipped: "e6fe0d53"))
        #expect(!adopted.usable(lib: script, core: core, shipped: "11112222"), "a new build brings its own")
        #expect(!adopted.usable(lib: core, core: core, shipped: "e6fe0d53"), "an edited file")
        let encoded = try! JSONEncoder().encode(adopted)
        #expect((try? JSONDecoder().decode(SolverRelease.Adopted.self, from: encoded)) == adopted)
    }
}
