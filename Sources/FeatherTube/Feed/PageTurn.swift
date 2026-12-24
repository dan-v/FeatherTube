import AppKit

/// What the keys every scrolling page answers do: Page Up and Down, Home, End and Space, and the arrows where there are no cards for them.
enum PageTurn: Equatable {
    case up, down, top, end, lineUp, lineDown

    init?(_ event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return nil }
        switch event.keyCode {
        case 116: self = .up
        case 121: self = .down
        case 115: self = .top
        case 119: self = .end
        case 49: self = event.modifierFlags.contains(.shift) ? .up : .down   // Space
        default: return nil
        }
    }
    init?(arrow event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return nil }
        switch event.keyCode {
        case 125: self = .lineDown
        case 126: self = .lineUp
        default: return nil
        }
    }
}

extension NSScrollView {
    /// How far the page is scrolled, clear of the toolbar.
    var pageOffset: CGFloat { contentView.bounds.minY + contentInsets.top }

    /// A page keeps a little of the last one: `keeping`, for a header pinned over its top, and 40 pt.
    func turn(_ turn: PageTurn, keeping: CGFloat = 0) {
        let step = max(80, contentView.bounds.height - contentInsets.top - contentInsets.bottom - keeping - 40)
        switch turn {
        case .up: scrollPage(to: pageOffset - step, animated: true)
        case .down: scrollPage(to: pageOffset + step, animated: true)
        case .lineUp: scrollPage(to: pageOffset - 60)
        case .lineDown: scrollPage(to: pageOffset + 60)
        case .top: scrollPage(to: 0)
        case .end: scrollPage(to: .greatestFiniteMagnitude)
        }
    }

    /// Never past either end.
    func scrollPage(to offset: CGFloat, animated: Bool = false) {
        guard let page = documentView else { return }
        let clip = contentView, inset = contentInsets.top
        let target = NSPoint(x: clip.bounds.minX, y: min(max(-inset, offset - inset), max(-inset, page.frame.height + contentInsets.bottom - clip.bounds.height)))
        // With nobody to see it (another Space, a locked screen) a glide may never run its course: go straight there.
        if animated, !Motion.reduced, window?.occlusionState.contains(.visible) == true {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.fadeSeconds
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clip.animator().setBoundsOrigin(target)
            }
        } else { clip.setBoundsOrigin(target) }
        reflectScrolledClipView(clip)
    }
}
