import Darwin
import Foundation

/// Private temporary folders that can hold session cookies. Each name carries the creating process's id, so a launch can
/// remove what a crashed or force-quit run left behind without touching folders another running copy still uses.
enum PrivateScratch {
    private static let kinds = ["warm", "resolver", "session"]   // "session" was a browser’s cookies, copied: any left behind still go

    static func name(_ kind: String) -> String { "FeatherTube-\(kind)-\(getpid())-\(UUID().uuidString)" }

    /// This process's own, as it quits: whoever would have deleted them doesn't get to.
    static func clear() {
        let folder = FileManager.default.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where kinds.contains(where: { name.hasPrefix("FeatherTube-\($0)-\(getpid())-") }) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Run once at launch, off the main thread.
    static func sweep() {
        let folder = FileManager.default.temporaryDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let me = getpid()
        for entry in entries {
            let parts = entry.lastPathComponent.split(separator: "-", maxSplits: 3).map(String.init)
            guard parts.count >= 3, parts[0] == "FeatherTube", kinds.contains(parts[1]) else { continue }
            // The current naming: kind, process id, then a whole UUID. Anything else (a UUID straight after the kind,
            // whose first group can look like a process id) is the earlier naming.
            if parts.count == 4, let pid = pid_t(parts[2]), UUID(uuidString: parts[3]) != nil {
                // Still ours, or still another live copy's.
                if pid == me || kill(pid, 0) == 0 || errno == EPERM { continue }
            } else {
                // The earlier naming had no process id: anything not touched for ten minutes is no live helper's.
                let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if Date().timeIntervalSince(modified) < 600 { continue }
            }
            try? FileManager.default.removeItem(at: entry)
        }
    }
}
