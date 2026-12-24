import AppKit
import TubeCore

/// The Dock icon's menu: what's playing, and what's next. The Dock adds its own window list and Quit.
@MainActor
enum DockMenu {
    /// Enough to pick from; the queue panel has the rest.
    private static let queueShown = 10

    static func entries(_ app: AppModel) -> [MenuEntry] {
        let playback = app.playback, controls = PlayerControls(model: playback), queue = app.library.signedOut ? [] : app.playbackLibrary.queue
        // Into the Floating Player when it's up, as the Next key does, not the window you closed.
        func showWindow() { if !playback.floatingPlayerOpen { MainWindow.show() } }
        var entries: [MenuEntry] = []
        if let video = playback.currentVideo, playback.hasSelection {
            entries += [.button(short(video.title), enabled: false) {}, .button(video.channelTitle, enabled: false) {}, .divider,
                        .button(playback.wantsToPlay ? "Pause" : "Play") { _ = controls.perform(.playPause) }]
        } else {
            entries.append(.button("Nothing Playing", enabled: false) {})
        }
        guard !queue.isEmpty else { return entries }
        entries += [.button("Next Video") { showWindow(); _ = controls.perform(.next) }, .divider, .button("Up Next", enabled: false) {}]
        entries += queue.prefix(queueShown).map { video in .button(short(video.title)) { showWindow(); app.play(video) } }
        if queue.count > queueShown {
            entries.append(.button("Show Up Next…") { MainWindow.show(); NSApp.activate(); app.showingQueue = true })
        }
        return entries
    }

    /// Menus grow to their widest item; a long title would make this one span the screen.
    static func short(_ title: String, limit: Int = 60) -> String {
        title.count <= limit ? title : String(title.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
