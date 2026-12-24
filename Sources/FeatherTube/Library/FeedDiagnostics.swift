import TubeCore
import Foundation

/// Aggregate local counters only: never queries, IDs, URLs, titles or account material.
@MainActor enum FeedDiagnostics {
    private static var counts: [String: Int] = [:]
    static func summary() -> String {
        counts.filter { $0.key.hasPrefix("net.") || $0.key.hasPrefix("fallback.") }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    }
    static func recordDuration(_ event: String, since start: Date) {
        let milliseconds = max(0, Int(Date().timeIntervalSince(start) * 1000))
        counts[event + "_samples", default: 0] += 1
        counts[event + "_total_ms", default: 0] += milliseconds
        counts[event + "_max_ms"] = max(counts[event + "_max_ms", default: 0], milliseconds)
        record(event + "_completed")
    }
    static func record(_ event: String) { counts[event, default: 0] += 1 }
}
