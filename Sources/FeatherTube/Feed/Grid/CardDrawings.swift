import AppKit
import CoreText

/// Drawn words, kept while there's room. Looking one up on the main thread draws it there on a miss (about 0.1 ms), so a card is
/// never without its title; `prepare` draws the ones about to scroll in on another thread, so a miss is rare.
final class CardDrawings: @unchecked Sendable {   // NSCache is thread-safe, and nothing else changes
    static let shared = CardDrawings()

    private final class Key: NSObject {
        let words: CardWords, width: CGFloat, ink: Int
        init(_ words: CardWords, _ width: CGFloat, _ ink: Int) { self.words = words; self.width = width; self.ink = ink }
        override var hash: Int { var hasher = Hasher(); hasher.combine(words); hasher.combine(width); hasher.combine(ink); return hasher.finalize() }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return width == other.width && ink == other.ink && words == other.words
        }
    }
    private final class Box { let drawn: CardText.Drawn; init(_ drawn: CardText.Drawn) { self.drawn = drawn } }
    private let cache = NSCache<Key, Box>()
    private let queue = DispatchQueue(label: "card words", qos: .userInitiated)

    init(megabytes: Int = 24) { cache.totalCostLimit = megabytes << 20 }

    func words(_ words: CardWords, width: CGFloat, ink: CardInk) -> CardText.Drawn? {
        let key = Key(words, width, ink.id)
        if let kept = cache.object(forKey: key) { return kept.drawn }
        guard let drawn = CardText.draw(words, width: width, ink: ink) else { return nil }
        cache.setObject(Box(drawn), forKey: key, cost: drawn.image.bytesPerRow * drawn.image.height)
        return drawn
    }

    func isReady(_ words: CardWords, width: CGFloat, ink: CardInk) -> Bool { cache.object(forKey: Key(words, width, ink.id)) != nil }

    func prepare(_ all: [CardWords], width: CGFloat, ink: CardInk) {
        let missing = all.filter { !isReady($0, width: width, ink: ink) }
        guard !missing.isEmpty else { return }
        queue.async { [self] in for one in missing { _ = words(one, width: width, ink: ink) } }
    }

    func removeAll() { cache.removeAllObjects() }
}

/// The small texts on a picture and a section's title: few different ones, so each is drawn once and kept for good.
@MainActor enum GridLabels {
    struct Label { let image: CGImage; let size: CGSize }
    enum Kind: Hashable {
        case chip, live, stack   // on a picture, on their own ground
        case header, quiet, liveWord
        var isBare: Bool { switch self { case .chip, .live, .stack: false; default: true } }
    }
    private struct Key: Hashable { let text: String, kind: Kind, ink: Int }
    private static var kept: [Key: Label] = [:]

    static func label(_ text: String, _ kind: Kind, ink: CardInk) -> Label? {
        let key = Key(text: text, kind: kind, ink: ink.id)
        if let label = kept[key] { return label }
        guard let label = draw(text, kind, ink: ink) else { return nil }
        if kept.count > 1500 { kept.removeAll(keepingCapacity: true) }   // durations: at most a few thousand different ones exist
        kept[key] = label
        return label
    }

    private static func draw(_ text: String, _ kind: Kind, ink: CardInk) -> Label? {
        let font = kind == .header
            ? NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize, weight: .bold)
            : NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: kind.isBare ? .regular : .semibold)
        let color = switch kind {
        case .header: ink.primary
        case .quiet: ink.secondary
        case .liveWord: NSColor(TubeStyle.accent).cgColor
        default: CGColor(gray: 1, alpha: 1)
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil)).rounded(.up)
        let across: CGFloat = kind.isBare ? 0 : kind == .stack ? 7 : 5, down: CGFloat = kind.isBare ? 0 : 2
        let size = CGSize(width: textWidth + 2 * across, height: (ascent + descent).rounded(.up) + 2 * down)
        guard textWidth > 0, let context = CGContext(data: nil, width: Int((size.width * ink.scale).rounded(.up)), height: Int((size.height * ink.scale).rounded(.up)),
                                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.scaleBy(x: ink.scale, y: ink.scale)
        if !kind.isBare {
            let radius = kind == .stack ? size.height / 2 : Radius.chip
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.setFillColor(NSColor(kind == .live ? TubeStyle.accent : Surface.overVideo).cgColor)
            context.fillPath()
        }
        context.textPosition = CGPoint(x: across, y: down + ((descent * ink.scale).rounded() / ink.scale))
        CTLineDraw(line, context)
        return context.makeImage().map { Label(image: $0, size: size) }
    }
}
