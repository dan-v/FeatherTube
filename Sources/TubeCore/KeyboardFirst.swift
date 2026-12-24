import Foundation

/// The feed grid's single keys: letters act on a card because `/` is what searches. Pure, so the mapping is checked without a window;
/// the grid's responder (`GridKeys` in FeedScreen) only reads the event and runs what this returns.
public enum GridKey: Equatable, Sendable {
    /// The card a single key acts on: the one with the ring while the keyboard drives, otherwise the one under the pointer, whose
    /// buttons name the same keys. Nil when neither shows: a selection you can't see isn't acted on.
    public static func target(selection: String?, active: Bool, hovered: String?) -> String? { active ? selection : hovered }

    public enum Direction: Sendable { case left, right, up, down }
    case move(Direction)
    case play
    case queue, playNext, watchLater, watched, dismiss
    case openChannel, copyLink
    /// The card's whole menu (channel speed, hiding the channel…), which only a right-click opened.
    case menu
    case toggleUpNext, search, shortcuts, clearSelection

    /// macOS virtual key codes the grid and the player read (they don't change with the keyboard layout).
    public enum Code {
        public static let returnKey: UInt16 = 36, enter: UInt16 = 76, escape: UInt16 = 53, space: UInt16 = 49
        public static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
        public static let home: UInt16 = 115, end: UInt16 = 119, pageUp: UInt16 = 116, pageDown: UInt16 = 121, tab: UInt16 = 48
    }

    /// The action for one key press, or nil to let it through. `characters` is the event's characters ignoring modifiers
    /// other than Shift (as `charactersIgnoringModifiers` gives them). Command, Control and Option
    /// presses are never the grid's: they belong to menus.
    public static func action(keyCode: UInt16, characters: String?, shift: Bool, commandLike: Bool) -> GridKey? {
        guard !commandLike else { return nil }
        switch keyCode {
        case Code.left: return .move(.left)
        case Code.right: return .move(.right)
        case Code.down: return .move(.down)
        case Code.up: return .move(.up)
        case Code.returnKey, Code.enter: return .play
        case Code.escape: return .clearSelection
        default: break
        }
        guard let characters, characters.count == 1 else { return nil }
        // `charactersIgnoringModifiers` keeps Shift, so ? arrives as "?" on every layout. A shifted "/" is the slash itself
        // where it needs Shift (German ⇧7, French, Nordic): that's search, as on any other layout.
        if characters == "?" { return .shortcuts }
        switch characters.lowercased() {
        case "h": return .move(.left)
        case "j": return .move(.down)
        case "k": return .move(.up)
        case "l": return .move(.right)
        case "o": return .play
        case "q": return shift ? .playNext : .queue
        case "w": return .watchLater
        case "e": return .watched
        case "x", "d": return .dismiss
        case "c": return .openChannel
        case "y": return .copyLink
        case "m": return .menu
        case "u": return .toggleUpNext
        case "/": return .search
        default: return nil
        }
    }
}

/// Where the selection goes in a grid laid out as rows of IDs (a day section starts a new row, so rows can be short).
public enum GridFocus {
    /// The card to select after `removed` leaves the list (dismissed, or taken out of Up Next): the one that takes its place,
    /// or the one before it when it was last, or nothing when the list empties. A card that isn't in the list leaves the
    /// selection where it was.
    public static func selection(after removed: String, in ids: [String], current: String?) -> String? {
        guard let index = ids.firstIndex(of: removed) else { return current }
        guard current == nil || current == removed else { return current }
        var rest = ids
        rest.remove(at: index)
        return rest.isEmpty ? nil : rest[min(index, rest.count - 1)]
    }
}

/// What the `?` cheat sheet draws, keys that aren't commands included. The commands' own are `AppCommand`'s, and a test holds the two
/// together; ⌘K takes a selected card's key caps from here. `id`s are stable names the palette's commands look up.
public enum ShortcutCatalog {
    public struct Entry: Sendable, Equatable {
        public let id: String
        public let keys: String
        public let title: String
        public init(_ id: String, _ keys: String, _ title: String) { self.id = id; self.keys = keys; self.title = title }
    }
    public struct Group: Sendable {
        public let title: String
        public let entries: [Entry]
    }

    public static let groups: [Group] = [
        Group(title: "Videos", entries: [
            Entry("move", "↑ ↓ ← →  or  H J K L", "Select a video or channel"),
            Entry("play", "Return  or  O", "Play"),
            Entry("queue", "Q", "Add to Up Next, or take it out"),
            Entry("playNext", "⇧Q", "Play next"),
            Entry("watchLater", "W", "Save to Watch Later, or remove"),
            Entry("watched", "E", "Mark watched or unwatched"),
            Entry("dismiss", "X", "Dismiss (D too; ⌘Z brings it back)"),
            Entry("openChannel", "C", "Open the channel"),
            Entry("copyLink", "Y", "Copy the link"),
            Entry("menu", "M", "Open the video’s menu"),
            Entry("expandStack", "Space", "On a “+N” card: show the rest"),
            Entry("clearSelection", "Escape", "Put a notice away, or clear the selection"),
        ]),
        Group(title: "Latest", entries: [
            Entry("selectVideos", "⌘-click", "Select several videos"),
            Entry("selectWithSpace", "Space", "While selecting: pick the selected video, or leave it out"),
        ]),
        Group(title: "Up Next", entries: [
            Entry("upNext", "U  or  ⌘U", "Show or hide Up Next"),
            Entry("upNextKeys", "↑ ↓  Return", "In Up Next: choose a video, play it"),
            Entry("upNextMove", "⌥↑  ⌥↓  Delete", "In Up Next: move it, take it out"),
            Entry("nextInQueue", "⇧⌘N", "Play the next video in Up Next"),
            Entry("undo", "⌘Z", "Undo a clear, shuffle, add or dismiss"),
        ]),
        Group(title: "App", entries: [
            Entry("palette", "⌘K", "Go to anything: channels, videos, commands"),
            Entry("shortcuts", "?  or  ⌘/", "This list"),
            Entry("search", "/  or  ⌘F", "Search"),
            Entry("openLink", "⌘L", "Open a video link"),
            Entry("pages", "⌘1 – ⌘5", "Latest, Home, Watch Later, History, Channels"),
            Entry("back", "⌘[", "Back"),
            Entry("forward", "⌘]", "Forward"),
            Entry("refresh", "⌘R", "Refresh"),
            Entry("sidebar", "⌃⌘S", "Show or hide the sidebar"),
            Entry("cardSize", "⌘+  ⌘−  ⌘0", "Card size"),
            Entry("closeVideo", "⌘.", "Close the video"),
            Entry("subscriptions", "⇧⌘M", "Manage subscriptions"),
        ]),
        Group(title: "Player", entries: [
            Entry("playPause", "Space  or  K  or  ⌘P", "Play or pause"),
            Entry("skip", "J  /  L", "Back or forward 10 seconds"),
            Entry("seek", "← →  /  ↑ ↓", "Seek 5 seconds / volume"),
            Entry("percent", "0 – 9", "Jump to 0–90 %"),
            Entry("frameStep", ",  /  .", "One frame back or forward (pauses)"),
            Entry("ends", "Home  /  End", "The start / the end, or live"),
            Entry("speed", "⇧<  /  ⇧>", "Slower or faster"),
            Entry("chapters", "⌥←  /  ⌥→", "Previous or next chapter"),
            Entry("fullScreen", "F", "Full screen"),
            Entry("floating", "I  or  ⌥⌘F", "Floating player"),
            Entry("mute", "M", "Mute"),
            Entry("captions", "C", "Captions"),
            Entry("rewindCaptions", "⇧J", "Rewind with captions"),
            Entry("nextVideo", "⇧N", "The next video in Up Next"),
            Entry("audioOnly", "A", "Audio only"),
            Entry("loop", "R", "Loop: start, end, off"),
            Entry("highlight", "H", "Jump to the highlight"),
            Entry("copyFrame", "⇧⌘C  /  ⇧⌘S", "Copy the frame / save it to Downloads"),
            Entry("escape", "Escape", "Leave full screen, or back to browsing"),
        ]),
        Group(title: "Floating player", entries: [
            Entry("floatingHotKey", "⌃⌥Space", "From any app: move away, or bring back"),
            Entry("floatingThrough", "Hold ⌥ over it", "See and click through it"),
        ]),
    ]

    /// The keys for an entry, as the palette shows them.
    public static func keys(_ id: String) -> String? {
        for group in groups { if let entry = group.entries.first(where: { $0.id == id }) { return entry.keys } }
        return nil
    }

    /// The entry that documents a grid action.
    public static func id(for key: GridKey) -> String {
        switch key {
        case .move: "move"
        case .play: "play"
        case .queue: "queue"
        case .playNext: "playNext"
        case .watchLater: "watchLater"
        case .watched: "watched"
        case .dismiss: "dismiss"
        case .openChannel: "openChannel"
        case .copyLink: "copyLink"
        case .menu: "menu"
        case .toggleUpNext: "upNext"
        case .search: "search"
        case .shortcuts: "shortcuts"
        case .clearSelection: "clearSelection"
        }
    }
}

/// How far into a video a card's bar goes.
public enum WatchProgress {
    /// The smallest bar drawn for a partly watched video, so a short watch still shows.
    public static let minimumFraction: Float = 0.04

    /// Watched: the whole bar. Partly watched: the resume point over the length, quantised to 1 % so a saved position that
    /// moves a few seconds doesn't redraw every card. No length, nothing to draw.
    public static func fraction(seconds: Double?, duration: Double?, watched: Bool) -> Float? {
        if watched { return 1 }
        guard let seconds, let duration, duration.isFinite, duration > 0, seconds.isFinite, seconds > 0 else { return nil }
        let raw = min(1, seconds / duration)
        return max(minimumFraction, Float((raw * 100).rounded() / 100))
    }
}

/// The hover preview's scrub band: the bottom of the picture, where the pointer moves the preview through the video.
public enum PreviewScrub {
    /// How tall the band is, from the picture's bottom edge.
    public static let band: Double = 24

    /// The fraction of the video under the pointer, or nil when the pointer isn't in the band. `y` is measured from the
    /// top of the picture, as SwiftUI's hover location is.
    public static func fraction(x: Double, y: Double, width: Double, height: Double) -> Double? {
        guard width > 0, height > 0, x.isFinite, y.isFinite, y >= height - band, y <= height else { return nil }
        return min(1, max(0, x / width))
    }

    /// Where to seek for a fraction, kept a second short of the end so the preview doesn't finish (which stops it).
    public static func seconds(_ fraction: Double, duration: Double) -> Double? {
        guard duration.isFinite, duration > 1, fraction.isFinite else { return nil }
        return min(duration - 1, max(0, fraction * duration))
    }
}
