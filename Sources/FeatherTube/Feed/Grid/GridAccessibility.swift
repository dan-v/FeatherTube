import AppKit
import TubeCore

/// A card to VoiceOver, Voice Control and Switch Control: one stop that reads the essentials, with the card's actions. Every card on the
/// page has one, on screen or not; where it is comes from the layout when asked.
final class GridCardElement: NSAccessibilityElement {
    let id: String
    private weak var grid: GridView?

    init(id: String, grid: GridView) {
        self.id = id; self.grid = grid
        super.init()
        setAccessibilityParent(grid)
        setAccessibilityRole(.button)
    }

    /// AppKit asks on the main thread, where the grid is; the compiler can't know that of an `NSAccessibilityElement`.
    private func with<T>(_ body: @MainActor (GridView, Int) -> T) -> T? {
        nonisolated(unsafe) var answer: T?
        let id = id, grid = grid
        MainActor.assumeIsolated {
            if let grid, let index = grid.index(of: id) { answer = body(grid, index) }
        }
        return answer
    }

    override func accessibilityLabel() -> String? { with { grid, index in Self.summary(grid.content.card(grid.videos[index])) } }
    override func accessibilityFrame() -> NSRect {
        with { grid, index in grid.window?.convertToScreen(grid.convert(grid.layoutMap.frame(index), to: nil)) ?? .zero } ?? .zero
    }
    override func isAccessibilitySelected() -> Bool { with { grid, index in grid.content.card(grid.videos[index]).picked == true } ?? false }
    override func isAccessibilityFocused() -> Bool { with { [id] grid, _ in grid.ring != nil && grid.app?.keyboardActive == true && grid.app?.keyboardSelection == id } ?? false }
    /// VoiceOver's cursor and the arrow keys' ring are the same place, and the page scrolls to it.
    override func setAccessibilityFocused(_ focused: Bool) {
        guard focused else { return }
        _ = with { [id] grid, index in
            if grid.ring != nil { grid.app?.keyboardSelection = id; grid.app?.keyboardActive = true }
            grid.reveal(index)
        }
    }
    override func accessibilityPerformPress() -> Bool {
        with { grid, index in
            let video = grid.videos[index]
            if grid.content.picks { grid.pointer?.hooks.toggle(video) } else { grid.pointer?.play(video) }
            return grid.pointer != nil
        } ?? false
    }
    override func accessibilityPerformShowMenu() -> Bool {
        with { grid, index in
            guard let app = grid.app else { return false }
            VideoActions.menu(for: grid.videos[index], app: app, showsKeys: false)
                .popUp(positioning: nil, at: NSPoint(x: grid.pictureFrame(index).minX, y: grid.pictureFrame(index).maxY), in: grid)
            return true
        } ?? false
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        with { grid, index in Self.actions(grid, index) } ?? nil
    }
    @MainActor private static func actions(_ grid: GridView, _ index: Int) -> [NSAccessibilityCustomAction]? {
        guard let app = grid.app, !grid.content.picks else { return nil }
        let video = grid.videos[index], id = video.id, card = grid.content.card(video)
        func action(_ name: String, _ run: @escaping @MainActor () -> Void) -> NSAccessibilityCustomAction {
            NSAccessibilityCustomAction(name: name) { MainActor.assumeIsolated { run() }; return true }
        }
        var actions = [action("Play Next") { app.triage(video, .playNext) },
                       action(app.playbackLibrary.isQueued(id) ? "Remove from Up Next" : "Add to Up Next") { app.triage(video, .queue) },
                       action(app.library.wantsInWatchLater(id) ? "Remove from Watch Later" : "Save to Watch Later") { app.triage(video, .watchLater) },
                       action(app.playbackLibrary.isWatched(id) ? "Mark as Unwatched" : "Mark as Watched") { app.triage(video, .watched) }]
        // As the card's menu has it: not in History or Watch Later.
        if app.playbackLibrary.isDismissed(id) { actions.append(action("Restore to Feeds") { app.edits.restoreToFeeds(video) }) }
        else if ![.history, .watchLater].contains(app.library.selection) { actions.append(action("Dismiss") { app.edits.dismiss([video]) }) }
        if let open = app.channelAction(for: video), card.words.channel != nil { actions.append(action("Open \(video.channelTitle)") { open() }) }
        if let more = card.more { actions.append(action("Show \(more) More from \(video.channelTitle)") { grid.pointer?.hooks.expand(video) }) }
        return actions
    }

    @MainActor static func summary(_ card: GridCard) -> String {
        let video = card.video
        var parts = [video.title, video.channelTitle].filter { !$0.isEmpty }
        if video.live == true { parts.append("live now") }
        if video.membersOnly == true { parts.append("members only") }
        if let duration = video.duration { parts.append(Duration.seconds(duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))) }
        parts += card.words.facts.filter { $0 != "live now" }
        if card.status.watched { parts.append("watched") }
        else if let progress = card.status.progress { parts.append("\(Int((progress * 100).rounded())) percent watched") }
        if card.status.queued { parts.append("in Up Next") }
        if let more = card.more { parts.append("\(more) more") }
        return parts.joined(separator: ", ")
    }
}
