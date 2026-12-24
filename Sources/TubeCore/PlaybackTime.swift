import Foundation

public enum PlaybackTime {
    public static func format(_ seconds: Double) -> String {
        let value = seconds.isFinite ? Int(min(max(seconds, 0), 1e11)) : 0
        return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
    }

    /// "1:23 / 18:39", or live "LIVE" at the edge and "−2:05 behind live" before it. Empty with no length yet.
    public static func clock(position: Double, duration: Double, live: Bool) -> String {
        guard duration > 0 else { return "" }
        if live {
            let behind = max(0, duration - position)
            return behind < 15 ? "LIVE" : "−\(format(behind)) behind live"
        }
        return "\(format(position)) / \(format(duration))"
    }
}

/// A saved frame's file name: the video's title, safe for any file system, and the moment, "Title at 12m04s".
public enum FrameFile {
    public static func name(title: String, seconds: Double) -> String {
        var safe = title.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t").union(.controlCharacters)).joined(separator: " ")
        safe = safe.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        while safe.hasPrefix(".") { safe.removeFirst() }
        if safe.count > 120 { safe = String(safe.prefix(120)).trimmingCharacters(in: .whitespaces) }
        if safe.isEmpty { safe = "Frame" }
        let total = seconds.isFinite ? max(0, Int(seconds)) : 0
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return safe + " at " + (h > 0 ? "\(h)h\(String(format: "%02d", m))m\(String(format: "%02d", s))s" : "\(m)m\(String(format: "%02d", s))s")
    }
}
