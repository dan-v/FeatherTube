import AppKit
import SwiftUI
import TubeCore

/// One set of actions for the SwiftUI ellipsis and both card context menus.
struct VideoActions: View {
    let video: FeedVideo
    /// Shows the grid's triage letters beside their items. For display only: the grid's own key handler does the work,
    /// and a closed context menu answers no keys, so nothing fires twice. (The card's ••• opens the `NSMenu` form, whose
    /// letters work only while it's open; a SwiftUI menu button's would answer while the pointer's card was showing.)
    var showsKeys = false
    @Environment(AppModel.self) private var app

    var body: some View { MenuEntries(entries: Self.entries(for: video, app: app), showsKeys: showsKeys) }

    @MainActor
    static func menu(for video: FeedVideo, app: AppModel, showsKeys: Bool = true) -> NSMenu {
        MenuEntries.menu(entries(for: video, app: app), showsKeys: showsKeys)
    }

    /// The menu at a card or its ••• (M, the disc on the picture): its top left at the bottom left of `frame`, in window points from
    /// the top as SwiftUI's global frames are; the window's middle without one. As an `NSMenu` it answers the letters it shows
    /// only while it's open.
    @MainActor
    static func popUp(for video: FeedVideo, app: AppModel, showsKeys: Bool = true, below frame: CGRect?) {
        guard let content = NSApp.keyWindow?.contentView else { return }
        let point = frame.map { NSPoint(x: $0.minX, y: content.isFlipped ? $0.maxY : content.bounds.height - $0.maxY) }
            ?? NSPoint(x: content.bounds.midX, y: content.bounds.midY)
        menu(for: video, app: app, showsKeys: showsKeys).popUp(positioning: nil, at: point, in: content)
    }

    @MainActor
    static func entries(for video: FeedVideo, app: AppModel) -> [MenuEntry] {
        let queue = app.playbackLibrary, library = app.library, personal = app.personal
        let page = library.selection
        var entries: [MenuEntry] = []
        if queue.nextVideo?.id != video.id {
            entries.append(.button("Play Next", key: "q", shift: true) { app.triage(video, .playNext) })
        }
        entries.append(.button(queue.isQueued(video.id) ? "Remove from Up Next" : "Add to Up Next", key: "q") { app.triage(video, .queue) })
        entries.append(.button(library.wantsInWatchLater(video.id) ? "Remove from Watch Later" : "Save to Watch Later",
                               enabled: !library.changingWatchLater.contains(video.id), key: "w") { app.triage(video, .watchLater) })
        entries.append(.button(queue.isWatched(video.id) ? "Mark as Unwatched" : "Mark as Watched", key: "e") { app.triage(video, .watched) })
        entries.append(.divider)
        entries.append(.button("Copy Link") { app.copy(video.url) })
        entries.append(.share(video.url, title: video.title))
        if !video.channelID.isEmpty {
            entries.append(.divider)
            let creator = Channel(id: video.channelID, title: video.channelTitle, avatarURL: video.avatarURL)
            if Channel.isValidID(video.channelID) { entries.append(.submenu("Channel Speed", ChannelSpeedMenu.entries(for: video.channelID, playback: app.playback))) }
            if page == .home || app.expandedPlayer {
                entries.append(.button(personal.isHidden(video.channelID) ? "Show Channel in Recommendations" : "Hide Channel from Recommendations") {
                    app.edits.setHidden(creator, !personal.isHidden(video.channelID))
                })
            }
        }
        if page == .history && library.historySource == .local {
            entries.append(.button("Remove from This Mac’s History") { app.removeFromHistory(video) })
        }
        if queue.isDismissed(video.id) {
            entries.append(.button("Restore to Feeds") { app.edits.restoreToFeeds(video) })
        } else if ![.history, .watchLater].contains(page) {
            entries.append(.button("Dismiss", key: "x") { app.edits.dismiss([video]) })
        }
        if !video.channelID.isEmpty {
            entries.append(.divider)
            let followed = library.isFollowing(video.channelID)
            entries.append(.button("\(followed ? "Unsubscribe from" : "Subscribe to") \(video.channelTitle)",
                                   enabled: !library.changingChannels.contains(video.channelID)) {
                app.changeSubscription(Channel(id: video.channelID, title: video.channelTitle, avatarURL: video.avatarURL), subscribed: !followed)
            })
        }
        return entries
    }
}
