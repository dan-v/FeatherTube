import SwiftUI
import TubeCore

/// The page's hold on its grid: for the keys, which act on what's shown, and for what waits on the scroll.
@MainActor final class GridHandle {
    weak var view: GridView?
    /// The list on show, where the page has several (a channel's tabs and orders). As one gives way to another the page is short for a
    /// moment, which puts it at its top: that isn't where the last one was left.
    var list: PageMemory?
    /// Whether the page was last said to be scrolled down.
    var away: Bool?
    var videos: [FeedVideo] { view?.videos ?? [] }
    func video(_ id: String) -> FeedVideo? { view.flatMap { view in view.index(of: id).map { view.videos[$0] } } }
}

extension EnvironmentValues {
    /// Where a page's cards get their pictures, in a test.
    @Entry var gridPictures: GridPictures?
}

/// A page's cards. It reads what cards say about you (watched, how far, queued) here, so a change redraws the grid's few cards in view
/// and not the page around them.
struct FeedGrid: View {
    let content: GridContent
    let hooks: GridHooks
    let handle: GridHandle
    let page: PageMemory
    let scrolled: (GridView) -> Void
    /// Back where the page was left, or at its top.
    let settled: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.gridPictures) private var pictures

    var body: some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.drew("FeedGrid")
        #endif
        let library = app.playbackLibrary
        let _ = (library.watchedIDs, library.progress, library.queuedIDs, app.library.channel(forID: ""))
        Host(content: content, hooks: hooks, handle: handle, page: page, scrolled: scrolled, settled: settled, app: app, pictures: pictures ?? GridPictures())
            .frame(maxWidth: .infinity).frame(height: GridView.layout(content).height)
            .id(ObjectIdentifier(page))
            #if DEV_HARNESS
            // `hover ID` in the harness: rests the pointer on that card.
            .onReceive(NotificationCenter.default.publisher(for: DevHarness.hoverNotification)) { note in
                guard let request = note.object as? (String, Bool), let view = handle.view else { return }
                view.pointer?.hover(request.1 ? view.index(of: request.0) : nil)
            }
            #endif
    }

    private struct Host: NSViewRepresentable {
        let content: GridContent, hooks: GridHooks, handle: GridHandle, page: PageMemory
        let scrolled: (GridView) -> Void, settled: () -> Void
        let app: AppModel, pictures: GridPictures

        func makeNSView(context: Context) -> GridView {
            let view = GridView(app: app, page: page, pictures: pictures)
            view.show(content)
            app.hero.cardFrame = { [weak view] in view?.pictureInWindow($0) }
            let done = { [handle, page, scrolled, settled, weak view] in
                view?.onScroll = { view in
                    guard handle.list === page else { return }
                    page.place = view.place
                    scrolled(view)
                }
                settled()
            }
            if let place = page.place { view.go(to: place, done: done) } else { Task { done() } }
            return view
        }
        func updateNSView(_ view: GridView, context: Context) {
            handle.view = view
            view.pointer?.hooks = hooks
            view.show(content)
        }
        static func dismantleNSView(_ view: GridView, coordinator: ()) { view.end() }
    }
}
