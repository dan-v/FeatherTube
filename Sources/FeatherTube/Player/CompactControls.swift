import AppKit
import TubeCore

// The compact chrome's controls (`CompactChromeView`, in the Floating Player and the mini picture). AppKit, not SwiftUI: the
// Floating Player's window is usually in a background app, where SwiftUI taps and hover can't be relied on (see `FloatingPlayer`). What they say and do comes from the same lists the window's stage
// draws (`PlayerNotice`, `PlaybackFailureAction`, `SpeedMenu`), so only the drawing is here twice.

/// Something to press over the picture. A first click while another app is in front counts.
class CompactControl: NSView {
    var action: (() -> Void)?
    /// A right-click or Control-click on it, where it has more to offer (the captions button's languages).
    var menuAction: (() -> Void)?
    private let fill: NSColor, pressedFill: NSColor
    private var pressed = false { didSet { layer?.backgroundColor = (pressed ? pressedFill : fill).cgColor } }
    /// Off (±10 while a video opens): it still takes the press, so it doesn't reach the picture, but does nothing.
    var enabled = true { didSet { if enabled != oldValue { setAccessibilityEnabled(enabled); enabledChanged() } } }
    func enabledChanged() {}

    init(frame: NSRect, fill: NSColor, pressedFill: NSColor, label: String) {
        self.fill = fill; self.pressedFill = pressedFill
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = frame.height / 2
        layer?.backgroundColor = fill.cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { !isHidden && frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menuAction { menuAction(); return }
        pressed = enabled
    }
    override func rightMouseDown(with event: NSEvent) { if let menuAction { menuAction() } else { super.rightMouseDown(with: event) } }
    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
    override func accessibilityPerformPress() -> Bool {
        guard enabled else { return false }
        action?(); return true
    }
}

/// A symbol on a dark disc (`Surface.overVideo`, a little darker while pressed), readable on anything.
final class CompactButton: CompactControl {
    var symbol: String { didSet { if symbol != oldValue { updateImage() } } }
    private let image = NSImageView()
    private var glyph: CGFloat, weight: NSFont.Weight
    /// A spinner in place of the glyph: the video is still opening (the mini picture's play disc).
    var busy = false { didSet { if busy != oldValue { updateBusy() } } }
    private var spinner: NSProgressIndicator?

    init(symbol: String, size: CGFloat, glyph: CGFloat, weight: NSFont.Weight, label: String) {
        self.symbol = symbol; self.glyph = glyph; self.weight = weight
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size), fill: .black.withAlphaComponent(0.55), pressedFill: .black.withAlphaComponent(0.7), label: label)
        image.frame = bounds
        image.imageScaling = .scaleNone
        image.contentTintColor = .white
        addSubview(image)
        updateImage()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func updateImage() {
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: glyph, weight: weight))
    }

    /// The play disc's glyph: play and pause a size smaller and heavier than the others it can show (replay, a failure's).
    func setPlaySymbol(_ symbol: String) {
        let playOrPause = symbol == "play.fill" || symbol == "pause.fill"
        let size: CGFloat = playOrPause ? 16 : 14, weight: NSFont.Weight = playOrPause ? .semibold : .medium
        guard symbol != self.symbol || size != glyph || weight != self.weight else { return }
        glyph = size; self.weight = weight
        if symbol != self.symbol { self.symbol = symbol } else { updateImage() }
    }

    private func updateBusy() {
        if busy && spinner == nil {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isIndeterminate = true
            spinner.sizeToFit()
            spinner.setFrameOrigin(NSPoint(x: ((bounds.width - spinner.frame.width) / 2).rounded(), y: ((bounds.height - spinner.frame.height) / 2).rounded()))
            addSubview(spinner)
            self.spinner = spinner
        }
        image.isHidden = busy
        spinner?.isHidden = !busy
        if busy { spinner?.startAnimation(nil) } else { spinner?.stopAnimation(nil) }
    }
    /// Only the glyph dims, as on the mini picture's discs: the disc stays, so it still reads over a bright frame.
    override func enabledChanged() { image.alphaValue = enabled ? 1 : 0.45 }
}

/// Words in a capsule, as wide as the words: the speed pill, a notice's action, a failure's actions.
final class CompactPillButton: CompactControl {
    var title: String { didSet { if title != oldValue { text.stringValue = title; sizeToFit() } } }
    private let text = NSTextField(labelWithString: "")
    private let padding: CGFloat

    init(title: String, height: CGFloat, padding: CGFloat = Space.s12, font: NSFont = .systemFont(ofSize: 13, weight: .semibold),
         fill: NSColor, pressedFill: NSColor, label: String? = nil) {
        self.title = title; self.padding = padding
        super.init(frame: NSRect(x: 0, y: 0, width: height, height: height), fill: fill, pressedFill: pressedFill, label: label ?? title)
        text.font = font
        text.textColor = .white
        text.stringValue = title
        addSubview(text)
        sizeToFit()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func sizeToFit() {
        text.sizeToFit()
        let size = text.frame.size
        setFrameSize(NSSize(width: ceil(size.width) + padding * 2, height: frame.height))
        text.setFrameOrigin(NSPoint(x: padding, y: ((frame.height - size.height) / 2).rounded()))
    }
}

/// `NoticePill`, drawn here: the message on an `overVideo` capsule 28 high, its action on an inner `Fill.onVideoPill` capsule.
final class CompactNoticeView: NSView {
    let id: String
    private let label = NSTextField(labelWithString: "")
    let actionButton: CompactPillButton

    init(_ notice: PlayerNotice) {
        id = notice.id
        actionButton = CompactPillButton(title: notice.actionTitle, height: 20, padding: 10, fill: .white.withAlphaComponent(0.12), pressedFill: .white.withAlphaComponent(0.22))
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 28))
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = NSColor.white.withAlphaComponent(0.92)
        label.lineBreakMode = .byTruncatingTail
        label.stringValue = notice.text
        addSubview(label)
        actionButton.action = notice.action
        actionButton.setAccessibilityLabel(notice.actionTitle + ": " + notice.text)
        addSubview(actionButton)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    var text: String { label.stringValue }

    /// Sized to its words, never wider than `maxWidth`.
    func fit(maxWidth: CGFloat) {
        label.sizeToFit()
        let fixed = Space.s12 + Space.s8 + actionButton.frame.width + Space.s4
        let labelWidth = min(ceil(label.frame.width), max(20, maxWidth - fixed))
        let labelHeight = label.frame.height
        setFrameSize(NSSize(width: fixed + labelWidth, height: 28))
        label.frame = NSRect(x: Space.s12, y: ((28 - labelHeight) / 2).rounded(), width: labelWidth, height: labelHeight)
        actionButton.setFrameOrigin(NSPoint(x: Space.s12 + labelWidth + Space.s8, y: 4))
    }
}

/// The notices in the top right corner: the list the window's stage shows. Only their actions take the pointer.
final class CompactNoticeStack: NSView {
    private var views: [CompactNoticeView] = []
    private var signature: [String] = []
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit is CompactControl else { return nil }
        return hit
    }

    /// Changes only when what it says changes: a new notice fades in, a finished one fades out (at once under Reduce Motion).
    func update(_ notices: [PlayerNotice]) {
        let keys = notices.map { $0.id + "\u{1}" + $0.text }
        guard keys != signature else { return }
        signature = keys
        let duration = Motion.reduced ? 0 : Motion.fadeSeconds
        let next = notices.map { notice in
            views.first { $0.id == notice.id && $0.text == notice.text } ?? CompactNoticeView(notice)
        }
        for view in views where !next.contains(where: { $0 === view }) {
            NSAnimationContext.runAnimationGroup({ $0.duration = duration; view.animator().alphaValue = 0 }, completionHandler: {
                MainActor.assumeIsolated { view.removeFromSuperview() }
            })
        }
        for view in next where view.superview == nil {
            view.alphaValue = 0
            addSubview(view)
            NSAnimationContext.runAnimationGroup { $0.duration = duration; view.animator().alphaValue = 1 }
        }
        views = next
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var y: CGFloat = 0
        for view in views {
            view.fit(maxWidth: bounds.width)
            view.setFrameOrigin(NSPoint(x: bounds.width - view.frame.width, y: y))
            y += view.frame.height + Space.s8
        }
    }
}

/// `PlaybackFailureView`, drawn here: the glyph, the stage's short title, its line when there's room, and the same actions as
/// pills, over the picture dimmed. Only the pills take the pointer, so the player still drags and resizes from anywhere else.
final class CompactFailureView: NSView {
    /// The room the hover chrome leaves: the corner discs above, the title and time below.
    var room = NSEdgeInsets() { didSet { needsLayout = true } }
    private let glyph = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private(set) var buttons: [CompactPillButton] = []
    private var current: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        glyph.contentTintColor = NSColor.white.withAlphaComponent(0.6)
        glyph.imageScaling = .scaleNone
        addSubview(glyph)
        for (field, font, color) in [(title, NSFont.systemFont(ofSize: 15, weight: .semibold), NSColor.white),
                                     (detail, NSFont.systemFont(ofSize: 13), TubeStyle.onVideo(0.6))] {
            field.font = font; field.textColor = color; field.alignment = .center
            field.maximumNumberOfLines = 2; field.lineBreakMode = .byTruncatingTail
            field.isSelectable = false
            addSubview(field)
        }
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let hit = super.hitTest(point), hit is CompactControl else { return nil }
        return hit
    }

    /// Nil hides it. `perform` runs a chosen action, so the player decides what each needs.
    func show(_ failure: String?, url: URL?, perform: @escaping (PlaybackFailureAction) -> Void) {
        guard failure != current else { return }
        current = failure
        isHidden = failure == nil
        buttons.forEach { $0.removeFromSuperview() }
        buttons = []
        guard let failure else { return }
        let kind = FailureMessage.Kind(message: failure), text = kind.stageText(message: failure)
        glyph.image = NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 28, weight: .medium))
        title.stringValue = text.title
        detail.stringValue = text.detail
        toolTip = failure
        setAccessibilityLabel([text.title, text.detail].filter { !$0.isEmpty }.joined(separator: ". "))
        buttons = PlaybackFailureAction.available(for: kind, url: url).map { action in
            let button = CompactPillButton(title: action.title, height: TubeStyle.controlHeight, fill: .white.withAlphaComponent(0.10), pressedFill: .white.withAlphaComponent(0.18))
            button.action = { perform(action) }
            addSubview(button)
            return button
        }
        needsLayout = true
    }

    /// Glyph, title, line and pills, centred as one block. A short player drops the line first, then the glyph.
    override func layout() {
        super.layout()
        let width = max(40, min(bounds.width - 2 * Space.s16, 360))
        let height = bounds.height - room.top - room.bottom
        let showsGlyph = height >= 150, showsDetail = height >= 210 && !detail.stringValue.isEmpty
        glyph.isHidden = !showsGlyph; detail.isHidden = !showsDetail
        let titleHeight = ceil(title.sizeThatFits(NSSize(width: width, height: 100)).height)
        let detailHeight = showsDetail ? ceil(detail.sizeThatFits(NSSize(width: width, height: 100)).height) : 0
        let glyphHeight: CGFloat = showsGlyph ? 34 : 0
        var total = glyphHeight + (showsGlyph ? Space.s8 : 0) + titleHeight
        if showsDetail { total += Space.s4 + detailHeight }
        if !buttons.isEmpty { total += Space.s12 + TubeStyle.controlHeight }
        // From the top of the block down; the view isn't flipped.
        var top = (room.bottom + (height + total) / 2).rounded()
        if showsGlyph {
            glyph.frame = NSRect(x: ((bounds.width - 40) / 2).rounded(), y: top - glyphHeight, width: 40, height: glyphHeight)
            top -= glyphHeight + Space.s8
        }
        title.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: top - titleHeight, width: width, height: titleHeight)
        top -= titleHeight
        if showsDetail {
            top -= Space.s4
            detail.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: top - detailHeight, width: width, height: detailHeight)
            top -= detailHeight
        }
        top -= Space.s12
        let rowWidth = buttons.reduce(0) { $0 + $1.frame.width } + CGFloat(max(0, buttons.count - 1)) * Space.s8
        var x = ((bounds.width - rowWidth) / 2).rounded()
        for button in buttons {
            button.setFrameOrigin(NSPoint(x: x, y: top - TubeStyle.controlHeight))
            x += button.frame.width + Space.s8
        }
    }
}
