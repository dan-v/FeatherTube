import Foundation
import Testing
import TubeCore

@Suite struct SearchSuggestionsTests {
    /// The suggest endpoint's JSONP, as returned (November 2026), and recent-search bookkeeping.
    @Test func searchSuggestions() {
        let body = #"window.google.ac.h(["swift concur",[["swift concurrency",0,[512]],["Swift Concurrency",0,[512]],["swift concur",0],["swift concurrency explained",0,[512]]],{"k":1,"q":"x"}])"#
        #expect(SearchSuggestions.parse(body, query: "swift concur") == ["swift concurrency", "swift concurrency explained"])
        #expect(SearchSuggestions.parse(body, query: "x", limit: 1).count == 1)
        #expect(SearchSuggestions.parse("<html>nope</html>", query: "x").isEmpty && SearchSuggestions.parse("f([1])", query: "x").isEmpty)
        #expect(SearchSuggestions.url(for: "a b&c")?.query?.contains("q=a%20b%26c") == true)
        var recent = SearchSuggestions.remembering("Swift", in: [])
        recent = SearchSuggestions.remembering("rust", in: recent)
        recent = SearchSuggestions.remembering("swift", in: recent)
        #expect(recent == ["swift", "rust"], "\(recent)")
        #expect(SearchSuggestions.remembering("  ", in: recent) == recent)
        #expect(SearchSuggestions.remembering("x", in: (0..<30).map(String.init)).count == 20)
    }
}
