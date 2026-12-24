import SwiftUI

/// Behind a list that isn't a grid (Channels, a channel's playlists, the shortcuts): keeps how far down its page is, goes back there when
/// the page comes back, and knows what of the list is in view, for the arrow keys.
struct ListPlace: NSViewRepresentable {
    let page: PageMemory
    var handle = Handle()
    /// `GridHandle.list`, where the page has several.
    var isShown: (PageMemory) -> Bool = { _ in true }

    @MainActor final class Handle { fileprivate(set) weak var view: Keeper? }

    func makeNSView(context: Context) -> Keeper { Keeper(page: page, isShown: isShown) }
    func updateNSView(_ view: Keeper, context: Context) { handle.view = view }

    final class Keeper: NSView {
        private let page: PageMemory, isShown: (PageMemory) -> Bool
        /// Not yet where it was left: where it is isn't its place.
        private var returning = true
        nonisolated(unsafe) private var watches: [NSObjectProtocol] = []

        init(page: PageMemory, isShown: @escaping (PageMemory) -> Bool = { _ in true }) { self.page = page; self.isShown = isShown; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        deinit { watches.forEach(NotificationCenter.default.removeObserver) }
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// The part of the list on screen, in its own coordinates.
        var sight: CGRect { enclosingScrollView?.sight(of: self) ?? .zero }
        func scroll(by distance: CGFloat) { if let scroll = enclosingScrollView { scroll.scrollPage(to: scroll.pageOffset + distance) } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watches.forEach(NotificationCenter.default.removeObserver); watches = []
            guard window != nil, let scroll = enclosingScrollView, let list = scroll.documentView else { return }
            needsLayout = true
            func watch(_ name: Notification.Name, _ view: NSView, _ then: @escaping @MainActor (Keeper) -> Void) {
                watches.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { then(self) } }
                })
            }
            scroll.contentView.postsBoundsChangedNotifications = true
            watch(NSView.boundsDidChangeNotification, scroll.contentView) { if !$0.returning, $0.isShown($0.page) { $0.page.offset = scroll.pageOffset } }
            // It's laid out a little at a time: there as soon as it's tall enough, or as far down as it goes.
            watch(NSView.frameDidChangeNotification, list) { $0.needsLayout = true }
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                self?.goBack(asFarAsItGoes: true)
            }
        }

        /// Not sooner: SwiftUI puts a new page at its top once it has made it. It can lay it out before that, outside the window.
        override func layout() { super.layout(); if window != nil { goBack() } }

        private func goBack(asFarAsItGoes: Bool = false) {
            guard returning, let scroll = enclosingScrollView, asFarAsItGoes || scroll.lastOffset >= page.offset else { return }
            returning = false
            // Left at its top, or new: it stays where the page is, under a channel's header.
            if page.offset > 0 { scroll.scrollPage(to: page.offset) }
        }
    }
}
