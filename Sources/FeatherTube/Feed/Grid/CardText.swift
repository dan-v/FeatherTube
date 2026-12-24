import AppKit
import CoreText

/// What a card says under its picture.
struct CardWords: Hashable, Sendable {
    var title: String
    /// Nil on a page that is one channel's own.
    var channel: String?
    /// After the channel, already in their order: views and date.
    var facts: [String] = []
    var queued = false
    var members = false
    /// Room for the channel's picture at the start of the line.
    var avatar = true
    /// The channel on a line of its own and the facts under it, where one line is too narrow for both.
    var split = false
}

/// Fonts, colours and the queue glyph, resolved once for an appearance on the main thread, so words can be drawn on any other.
struct CardInk: @unchecked Sendable {   // CTFont, CGColor and CGImage are immutable
    let title: CTFont, meta: CTFont, state: CTFont
    let primary: CGColor, secondary: CGColor, tertiary: CGColor, live: CGColor
    let queueGlyph: CGImage?
    let scale: CGFloat
    /// Tells one appearance's bitmaps from another's in the cache.
    let id: Int

    @MainActor init(appearance: NSAppearance, scale: CGFloat) {
        func font(_ style: NSFont.TextStyle, _ weight: NSFont.Weight) -> CTFont {
            NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: style).pointSize, weight: weight) as CTFont
        }
        title = font(.body, .semibold); meta = font(.callout, .regular); state = font(.subheadline, .semibold)
        var colors: [CGColor] = [], glyph: CGImage?
        appearance.performAsCurrentDrawingAppearance {
            let contrast = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]).map {
                $0 == .accessibilityHighContrastAqua || $0 == .accessibilityHighContrastDarkAqua
            } ?? false
            colors = [NSColor.labelColor, .secondaryLabelColor, contrast ? .secondaryLabelColor : .tertiaryLabelColor, NSColor(TubeStyle.liveWord)].map(\.cgColor)
            let symbol = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold).applying(.init(hierarchicalColor: .secondaryLabelColor)))
            var size = NSRect(origin: .zero, size: symbol?.size ?? .zero)
            glyph = symbol?.cgImage(forProposedRect: &size, context: nil, hints: [.ctm: AffineTransform(scale: scale)])
        }
        (primary, secondary, tertiary, live) = (colors[0], colors[1], colors[2], colors[3])
        queueGlyph = glyph; self.scale = scale
        var hasher = Hasher()
        hasher.combine(appearance.name.rawValue); hasher.combine(scale)
        colors.forEach { hasher.combine($0) }
        id = hasher.finalize()
    }
}

/// A card's words, drawn once into a bitmap away from the main thread: a scrolling frame then only moves layers. Two title lines
/// at most, the second cut with an ellipsis, and under them one line of channel and facts, in which only the channel's name is cut.
enum CardText {
    static let titleLine: CGFloat = 17, metaLine: CGFloat = 16, metaGap: CGFloat = 4, avatarInset: CGFloat = 22
    static let height: CGFloat = 2 * titleLine + metaGap + metaLine
    static func height(_ words: CardWords) -> CGFloat { words.split ? height + metaGap + metaLine : height }

    struct Drawn: @unchecked Sendable {
        let image: CGImage
        /// Where the line under the title starts: the avatar's top, and the channel's clickable name.
        let metaTop: CGFloat
        let channelWidth: CGFloat
    }

    static func draw(_ words: CardWords, width: CGFloat, ink: CardInk) -> Drawn? {
        let height = height(words)
        let pixels = CGSize(width: (width * ink.scale).rounded(.up), height: height * ink.scale)
        guard width >= 1, let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.scaleBy(x: ink.scale, y: ink.scale)
        // The Mac's heavier stems, as every other label in the window has them.
        context.setAllowsFontSmoothing(true); context.setShouldSmoothFonts(true)
        context.setShouldSubpixelPositionFonts(true); context.setAllowsFontSubpixelPositioning(true)
        /// A baseline measured from the top, on a whole pixel.
        func place(_ line: CTLine, x: CGFloat, baseline: CGFloat) {
            context.textPosition = CGPoint(x: x, y: height - (baseline * ink.scale).rounded() / ink.scale)
            CTLineDraw(line, context)
        }

        let lines = titleLines(words.title, width: width, ink: ink)
        for (index, line) in lines.enumerated() { place(line, x: 0, baseline: CGFloat(index) * titleLine + baseline(ink.title, in: titleLine - 1)) }

        let metaTop = CGFloat(max(1, lines.count)) * titleLine - 1 + metaGap
        var baseline = metaTop + baseline(ink.meta, in: metaLine)
        var x = words.avatar ? avatarInset : 0
        let channel = words.channel.flatMap { $0.isEmpty ? nil : $0 }
        let facts = factsLine(words, afterChannel: channel != nil && !words.split, ink: ink), factsWidth = facts.map(Self.width) ?? 0
        let state = stateWidth(words, ink: ink)
        var channelWidth: CGFloat = 0
        if let channel {
            let room = words.split ? width - x : max(0, width - x - factsWidth - state)
            if let line = fitted(string(channel, ink.meta, ink.secondary), room) {
                place(line, x: x, baseline: baseline); channelWidth = Self.width(line); x += channelWidth
            }
            if words.split { x = 0; baseline += metaLine + metaGap }
        }
        if let facts, let line = fitted(facts, max(0, width - x - state)) { place(line, x: x, baseline: baseline); x += Self.width(line) }
        drawState(words, x: x, baseline: baseline, height: height, ink: ink, context: context, place: place)
        guard let image = context.makeImage() else { return nil }
        return Drawn(image: image, metaTop: metaTop, channelWidth: channelWidth)
    }

    // MARK: Pieces

    private static func string(_ text: String, _ font: CTFont, _ color: CGColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                      NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
    }
    private static func width(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)).rounded(.up) }
    private static func width(_ text: NSAttributedString) -> CGFloat { width(CTLineCreateWithAttributedString(text)) }
    /// Centres a font's ascent and descent in a line of this height.
    private static func baseline(_ font: CTFont, in line: CGFloat) -> CGFloat {
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        return (line - ascent - descent) / 2 + ascent
    }

    private static func titleLines(_ title: String, width: CGFloat, ink: CardInk) -> [CTLine] {
        let text = string(title, ink.title, ink.primary)
        guard text.length > 0 else { return [] }
        let setter = CTTypesetterCreateWithAttributedString(text)
        var first = CTTypesetterSuggestLineBreak(setter, 0, Double(width))
        // One word alone on the second line takes the one before it along, as AppKit's and SwiftUI's own text does.
        let words = title as NSString
        if first < words.length, !words.substring(from: first).trimmingCharacters(in: .whitespaces).contains(" ") {
            let head = words.substring(to: first).trimmingCharacters(in: .whitespaces) as NSString
            let space = head.range(of: " ", options: .backwards)
            if space.location != NSNotFound, head.range(of: " ").location < space.location { first = space.location + 1 }
        }
        let top = CTTypesetterCreateLine(setter, CFRange(location: 0, length: first))
        guard first < text.length else { return [top] }
        let rest = NSAttributedString(attributedString: text.attributedSubstring(from: NSRange(location: first, length: text.length - first)))
        return [top] + (fitted(rest, width).map { [$0] } ?? [])
    }

    /// The text on one line, its end cut with an ellipsis when it's too long.
    private static func fitted(_ text: NSAttributedString, _ width: CGFloat) -> CTLine? {
        guard text.length > 0, width > 0 else { return nil }
        let line = CTLineCreateWithAttributedString(text)
        guard CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) > width + 0.5 else { return line }
        let ellipsis = NSAttributedString(string: "\u{2026}", attributes: text.attributes(at: 0, effectiveRange: nil))
        return CTLineCreateTruncatedLine(line, Double(width), .end, CTLineCreateWithAttributedString(ellipsis))
    }

    private static func factsLine(_ words: CardWords, afterChannel: Bool, ink: CardInk) -> NSAttributedString? {
        guard !words.facts.isEmpty else { return nil }
        let line = NSMutableAttributedString()
        for (index, fact) in words.facts.enumerated() {
            if index > 0 || afterChannel { line.append(string(" · ", ink.meta, ink.tertiary)) }
            line.append(string(fact, ink.meta, ink.secondary))
        }
        return line
    }

    // MARK: Queued and Members, at the end of the line

    private static let stateGap: CGFloat = 6
    private static func stateWidth(_ words: CardWords, ink: CardInk) -> CGFloat {
        (words.queued ? stateGap + CGFloat(ink.queueGlyph?.width ?? 0) / ink.scale : 0)
            + (words.members ? stateGap + width(string("Members", ink.state, ink.secondary)) : 0)
    }
    private static func drawState(_ words: CardWords, x: CGFloat, baseline: CGFloat, height: CGFloat, ink: CardInk, context: CGContext, place: (CTLine, CGFloat, CGFloat) -> Void) {
        var x = x
        if words.queued, let glyph = ink.queueGlyph {
            let size = CGSize(width: CGFloat(glyph.width) / ink.scale, height: CGFloat(glyph.height) / ink.scale)
            x += stateGap
            context.draw(glyph, in: CGRect(x: x, y: height - baseline + (CTFontGetCapHeight(ink.meta) - size.height) / 2, width: size.width, height: size.height))
            x += size.width
        }
        if words.members { place(CTLineCreateWithAttributedString(string("Members", ink.state, ink.secondary)), x + stateGap, baseline) }
    }
}
