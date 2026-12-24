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

    /// The furthest down it goes.
    var lastOffset: CGFloat { max(0, (documentView?.frame.height ?? 0) + contentInsets.top + contentInsets.bottom - contentView.bounds.height) }

    /// The part of a view in the page that's on screen, clear of the toolbar, in that view's coordinates.
    func sight(of view: NSView) -> CGRect {
        var rect = view.convert(contentView.bounds, from: contentView)
        let inset = min(rect.height, contentInsets.top)
        rect.origin.y += inset; rect.size.height -= inset
        return rect
    }

    /// A page keeps a little of the last one: `keeping`, for a header pinned over its top, and 40 pt. Answers as `scrollPage` does.
    @discardableResult
    func turn(_ turn: PageTurn, keeping: CGFloat = 0) -> CGFloat? {
        let step = max(80, contentView.bounds.height - contentInsets.top - contentInsets.bottom - keeping - 40)
        return switch turn {
        case .up: scrollPage(to: pageOffset - step, animated: true)
        case .down: scrollPage(to: pageOffset + step, animated: true)
        case .lineUp: scrollPage(to: pageOffset - 60)
        case .lineDown: scrollPage(to: pageOffset + 60)
        case .top: scrollPage(to: 0)
        case .end: scrollPage(to: .greatestFiniteMagnitude)
        }
    }

    /// Never past either end. Answers where a glide it started will end; nil when the page is there already.
    @discardableResult
    func scrollPage(to offset: CGFloat, animated: Bool = false) -> CGFloat? {
        let clip = contentView, end = min(max(0, offset), lastOffset)
        let target = NSPoint(x: clip.bounds.minX, y: end - contentInsets.top)
        // With nobody to see it (another Space, a locked screen) a glide may never run its course: go straight there.
        let glides = animated && !Motion.reduced && window?.occlusionState.contains(.visible) == true
        if glides {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.fadeSeconds
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clip.animator().setBoundsOrigin(target)
            }
        } else { clip.setBoundsOrigin(target) }
        reflectScrolledClipView(clip)
        return glides ? end : nil
    }
}

extension CGRect {
    /// Top to bottom, as `GridLayout` takes a view of the page.
    var rows: ClosedRange<CGFloat> { minY...max(minY, maxY) }
}
