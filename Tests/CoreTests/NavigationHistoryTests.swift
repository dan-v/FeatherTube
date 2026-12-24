import Testing
import TubeCore

@Suite struct NavigationHistoryTests {
    @Test func navigationHistory() {
        var history = NavigationHistory(at: "latest")
        #expect(history.goBack() == nil && history.goForward() == nil, "nothing to walk yet")
        history.note("home")
        history.note("channel")
        #expect(history.back == ["latest", "home"] && history.current == "channel" && history.forward.isEmpty, "push")
        history.note("channel")
        #expect(history.back == ["latest", "home"], "the same place noted twice is one entry")
        #expect(history.goBack() == "home" && history.current == "home" && history.forward == ["channel"], "back")
        #expect(history.goBack() == "latest" && history.back.isEmpty && history.forward == ["channel", "home"])
        #expect(history.goForward() == "home" && history.back == ["latest"] && history.forward == ["channel"], "forward")
        history.note("search")
        #expect(history.forward.isEmpty && history.back == ["latest", "home"] && history.current == "search", "a new place clears forward")
        history.settle(at: "search?q")
        #expect(history.current == "search?q" && history.back == ["latest", "home"], "settling records no step")

        var long = NavigationHistory(at: 0)
        for place in 1...80 { long.note(place) }
        #expect(long.back.count == 50 && long.back.first == 30 && long.back.last == 79 && long.current == 80, "capped at 50, oldest dropped")
    }
}
