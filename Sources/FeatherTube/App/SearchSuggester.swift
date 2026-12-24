import Foundation
import Observation
import TubeCore

/// What the search field offers under it: your recent searches while it's empty, YouTube's completions as you type.
/// Completions go to YouTube's public suggest endpoint without cookies, so they aren't tied to your account; Settings turns
/// them off. Recents stay on this Mac.
@MainActor @Observable
final class SearchSuggester {
    static let settingKey = "searchSuggestions"
    static let recentKey = "recentSearches"
    private(set) var suggestions: [String] = []
    private(set) var recent: [String] = UserDefaults.standard.stringArray(forKey: SearchSuggester.recentKey) ?? []
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The words just searched: the field showing them (after Return, a chosen completion, a search from elsewhere) asks nothing.
    @ObservationIgnored private var submitted: String?
    @ObservationIgnored private let session: ReplaceableSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 4
        return ReplaceableSession(configuration)
    }()

    static var enabled: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }

    /// Each keystroke replaces the last request; one goes out once typing pauses for 150 ms.
    func update(for text: String) {
        task?.cancel()
        let query = text.trimmingCharacters(in: .whitespaces)
        if let submitted, query == submitted { suggestions = []; return }
        submitted = nil
        // Links aren't searches, and one letter suggests nothing useful.
        guard Self.enabled, query.count >= 2, query.count <= 100, !query.contains("://"), !query.hasPrefix("www."),
              let url = SearchSuggestions.url(for: query) else { suggestions = []; return }
        task = Task { [weak self, session] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard let (data, response) = try? await session.data(for: URLRequest(url: url)), !Task.isCancelled,
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let body = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return }
            self?.suggestions = SearchSuggestions.parse(body, query: query)
        }
    }

    func remember(_ query: String) {
        // A completion still on its way would fill the list in again under the results.
        task?.cancel(); task = nil
        submitted = query.trimmingCharacters(in: .whitespaces)
        recent = SearchSuggestions.remembering(query, in: recent)
        UserDefaults.standard.set(recent, forKey: Self.recentKey)
        suggestions = []
    }

    func clearRecent() {
        recent = []
        UserDefaults.standard.removeObject(forKey: Self.recentKey)
    }
}
