import Foundation

/// YouTube's search completions, as its suggest endpoint returns them: JSONP wrapping `[query, [[text, …], …], …]`.
public enum SearchSuggestions {
    public static func url(for query: String) -> URL? {
        var components = URLComponents(string: "https://suggestqueries-clients6.youtube.com/complete/search")
        components?.queryItems = [.init(name: "client", value: "youtube"), .init(name: "ds", value: "yt"), .init(name: "q", value: query)]
        return components?.url
    }

    /// The completions in order, without duplicates or the query itself, at most `limit`. Anything unexpected is no suggestions.
    public static func parse(_ body: String, query: String, limit: Int = 8) -> [String] {
        guard let open = body.firstIndex(of: "("), let close = body.lastIndex(of: ")"), open < close,
              let data = String(body[body.index(after: open)..<close]).data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any], array.count > 1,
              let entries = array[1] as? [Any] else { return [] }
        let typed = query.trimmingCharacters(in: .whitespaces).lowercased()
        var seen = Set<String>()
        return Array(entries.compactMap { ($0 as? [Any])?.first as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= 200 && $0.lowercased() != typed && seen.insert($0.lowercased()).inserted }
            .prefix(limit))
    }

    /// Recent searches, newest first: the new one moves to the front, case-insensitively unique, bounded.
    public static func remembering(_ query: String, in recent: [String], limit: Int = 20) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 200 else { return recent }
        return Array(([trimmed] + recent.filter { $0.lowercased() != trimmed.lowercased() }).prefix(limit))
    }
}
