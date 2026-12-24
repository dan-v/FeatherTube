import AppKit

/// The main window, for what can ask for it while it's closed: the Dock menu, Settings, the Floating Player.
@MainActor
enum MainWindow {
    /// Its scene's, which SwiftUI gives its window as the identifier.
    static let id = "main"
    /// Opens it again; set by the window once it exists.
    static var open: (() -> Void)?

    /// Back if it was closed. An open one isn't brought forward.
    static func show() {
        if !isOpen { open?() }
    }

    static func isMain(_ window: NSWindow?) -> Bool { window?.identifier?.rawValue == id }
    static var window: NSWindow? { NSApp.windows.first(where: isMain) }
    private static var isOpen: Bool { NSApp.windows.contains { isMain($0) && $0.isVisible } }

    /// For a menu item that shows something in it: opened if it was closed (the app goes on without it while the Floating
    /// Player plays), brought in front of Settings or the Floating Player, and then the action.
    static func front(_ action: @escaping @MainActor () -> Void) {
        if isMain(NSApp.keyWindow) { action(); return }
        let wasOpen = isOpen
        open?()
        // A window that's only just opening has nothing in it to answer yet.
        if wasOpen { action() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: action) }
    }
}

extension NSWindow {
    /// What the pointer is on at a point in the window. `hitTest` takes the superview's coordinates: a SwiftUI page's own run the
    /// other way up.
    func view(under point: NSPoint) -> NSView? {
        guard let contentView, let frame = contentView.superview else { return nil }
        return contentView.hitTest(frame.convert(point, from: nil))
    }
}
