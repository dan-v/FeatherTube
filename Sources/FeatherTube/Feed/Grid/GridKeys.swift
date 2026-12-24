import AppKit
import SwiftUI
import TubeCore

/// One key stop for the whole grid, as the video's own responder is. SwiftUI's focus refused every request after launch
/// (a `focusable` view with Full Keyboard Access off), so a page or palette that had the keys left the grid deaf to them.
///
/// One rule, kept here alone: when nothing in the window has the keys and the page is in view, they're the page's. A video closed
/// or left, Escape in the search field, ⌘K gone: AppKit gives the window itself the keys then, and every key would be dead.
struct GridKeys: View {
    let handle: (NSEvent) -> Bool
    @Environment(AppModel.self) private var app
    // Read here, outside the page's body, so that opening a video doesn't rebuild the feed.
    var body: some View { Responder(inView: app.pageInView, claims: { app.canFocusGrid }, handle: handle) }

    private struct Responder: NSViewRepresentable {
        let inView: Bool
        let claims: () -> Bool
        let handle: (NSEvent) -> Bool
        func makeNSView(context: Context) -> KeyView { KeyView(claims: claims()) }
        func updateNSView(_ view: KeyView, context: Context) { view.handle = handle; view.inView = inView }
    }

    final class KeyView: NSView {
        var handle: ((NSEvent) -> Bool)?
        /// Nothing covers the page: no video, no ⌘K.
        var inView = false { didSet { if inView, !oldValue { takeUnheldKeys() } } }
        /// A page that has just come takes the keys from the one it replaces.
        private var claims: Bool
        private var holder: NSKeyValueObservation?
        init(claims: Bool) { self.claims = claims; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func keyDown(with event: NSEvent) {
            // Held down: taken, so nothing else hears it, but done once.
            if event.isARepeat, let key = GridKey(event), !key.repeats { return }
            if handle?(event) != true, !scrollPage(event) { super.keyDown(with: event) }
        }
        /// A page without cards (a channel's Playlists and About) scrolls with the keys any page does. It lies in front of this view
        /// rather than around it, so the keys wouldn't reach it by themselves.
        private func scrollPage(_ event: NSEvent) -> Bool {
            guard let turn = PageTurn(event) ?? PageTurn(arrow: event), let content = window?.contentView else { return false }
            let middle = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            func pages(in view: NSView) -> [NSScrollView] {
                if view.isHidden { return [] }
                if let scroll = view as? NSScrollView { return scroll.convert(scroll.bounds, to: nil).contains(middle) ? [scroll] : [] }
                return view.subviews.flatMap(pages)
            }
            guard let page = pages(in: content).max(by: { $0.bounds.height < $1.bounds.height }) else { return false }
            page.turn(turn)
            return true
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            holder = window?.observe(\.firstResponder) { [weak self] _, _ in MainActor.assumeIsolated { self?.takeUnheldKeys() } }
            if claims, let window { claims = false; window.makeFirstResponder(self) }
        }
        /// A turn later: whoever let go of the keys may be about to hand them on.
        private func takeUnheldKeys() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.inView, let window = self.window, window.firstResponder === window else { return }
                window.makeFirstResponder(self)
            }
        }
    }
}

extension GridKey {
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags
        guard let key = Self.action(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, shift: flags.contains(.shift),
                                    commandLike: !flags.isDisjoint(with: [.command, .control, .option])) else { return nil }
        self = key
    }
}
