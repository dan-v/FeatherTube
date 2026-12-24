import TubeCore

/// What the window calls the pages reached by name, and their sidebar symbols: one list for the sidebar, the Go menu, the palette,
/// the window title and Back.
extension Route {
    var name: String? {
        switch self {
        case .latest: "Latest"
        case .home: "Home"
        case .watchLater: "Watch Later"
        case .history: "History"
        case .channels: "Channels"
        case .search: "Search"
        default: nil
        }
    }

    var symbol: String {
        switch self {
        // One family: plain outlines with no enclosing circles, so the column reads as a set.
        case .latest: "play.square"
        case .home: "house"
        case .watchLater: "bookmark"
        case .history: "clock"
        case .channels: "square.grid.2x2"
        default: "questionmark"
        }
    }

    /// The Go menu's pages with their ⌘ digit, and the palette's first commands, in the sidebar's order.
    static let goPages: [(page: Route, key: Character)] = [(.latest, "1"), (.home, "2"), (.watchLater, "3"), (.history, "4"), (.channels, "5")]
}
