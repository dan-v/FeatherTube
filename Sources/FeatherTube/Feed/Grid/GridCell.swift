import AppKit
import QuartzCore
import TubeCore

/// Where a cell's pieces go.
struct GridShape: Equatable {
    let size: CGSize, picture: CGRect, radius: CGFloat
    /// The words' left edge and width. A card's hang under its picture; a row's are centred beside it.
    let textLeft: CGFloat, textWidth: CGFloat
    /// The picture above its words; a playlist's numbered row; or, beside a video being watched, the picture beside its words.
    enum Kind { case card, row, beside }
    let kind: Kind
    let columnGap: CGFloat, rowGap: CGFloat

    init(cardWidth width: CGFloat) {
        picture = CGRect(x: 0, y: 0, width: width, height: (width * 9 / 16).rounded())
        size = CGSize(width: width, height: picture.height + GridMetrics.textHeight)
        radius = Radius.card; textLeft = 0; textWidth = width; kind = .card
        columnGap = GridMetrics.spacing; rowGap = GridMetrics.rowSpacing
    }
    static let number: CGFloat = 36, duration: CGFloat = 64
    /// A playlist's row: number, picture, words, length.
    /// A list row's picture, and its height with the row's own padding.
    static let listPicture = CGSize(width: 128, height: 72)
    static let listRow = listPicture.height + 2 * Space.s8
    init(rowWidth width: CGFloat) {
        let width = min(width, LibraryList.width)
        size = CGSize(width: width, height: Self.listRow)
        picture = CGRect(origin: CGPoint(x: Self.number + Space.s12, y: Space.s8), size: Self.listPicture)
        radius = Radius.control; textLeft = picture.maxX + Space.s12
        textWidth = max(1, width - textLeft - Space.s12 - Self.duration); kind = .row
        columnGap = 0; rowGap = Space.s4
    }
    /// The watch page's side column: the channel and the facts are on lines of their own (`CardWords.split`).
    init(besideWidth width: CGFloat) {
        picture = CGRect(x: 0, y: 0, width: WatchLayout.sidePicture, height: (WatchLayout.sidePicture * 9 / 16).rounded())
        size = CGSize(width: width, height: picture.height)
        radius = Radius.card; textLeft = picture.maxX + Space.s12; textWidth = max(1, width - textLeft); kind = .beside
        columnGap = 0; rowGap = Space.s16
    }
    func textTop(_ drawn: CardText.Drawn?) -> CGFloat {
        switch kind {
        case .card: picture.height + Space.cardText
        case .row: ((size.height - (drawn?.metaTop ?? 0) - CardText.metaLine) / 2).rounded()
        case .beside: 0
        }
    }
    var pixels: Int { kind != .card ? 320 : GridMetrics.thumbnailPixels(cardWidth: picture.width) }
}

/// Everything a card shows at rest.
struct GridCard: Equatable {
    var video: FeedVideo
    var words: CardWords
    var avatar: URL?
    var status = CardStatus()
    /// More uploads from this channel that day, folded under this card.
    var more: Int?
    /// Its place in a numbered list.
    var number: Int?
    /// While picking videos out: whether this one is. Nil otherwise.
    var picked: Bool?
}

/// Where cards get their pictures. The tests' own never reach the network.
@MainActor struct GridPictures {
    var cached: (URL, Int) -> CGImage? = { cachedArtwork($0, pixels: $1) }
    var load: (_ url: URL, _ fallback: URL?, _ pixels: Int) async -> CGImage? = { await loadPicture($0, fallback: $1, pixels: $2) }
    var prefetch: ([URL], Int) -> Void = { ArtworkPrefetch.prefetch($0, pixels: $1) }
}

/// One card on screen: layers with fixed frames, moved to another video rather than made again.
@MainActor final class GridCell {
    let root = CALayer(), picture = CALayer()
    private let words = CALayer(), avatar = CALayer(), chip = CALayer(), more = CALayer()
    // Made for the few cards that need them.
    private var number: CALayer?, bar: CALayer?, check: CALayer?, pickedRing: CALayer?, missing: CALayer?
    private(set) var card: GridCard?
    private(set) var drawn: CardText.Drawn?
    private var shape: GridShape?, ink: CardInk?, pointed = false
    private var pictureURL: URL?, avatarURL: URL?
    private var pictureLoad: Task<Void, Never>?, avatarLoad: Task<Void, Never>?

    private let pictures: GridPictures

    init(pictures: GridPictures) {
        self.pictures = pictures
        for layer in [root, picture, words, avatar, chip, more] { layer.delegate = StillLayers.shared }
        picture.cornerCurve = .continuous
        picture.masksToBounds = true; picture.contentsGravity = .resizeAspectFill
        avatar.cornerRadius = GridMetrics.metaLine / 2; avatar.masksToBounds = true; avatar.contentsGravity = .resizeAspectFill
        for layer in [picture, words, avatar, chip, more] { root.addSublayer(layer) }
    }
    deinit { pictureLoad?.cancel(); avatarLoad?.cancel() }   // they ask until they're told to stop

    // MARK: Showing a video

    func show(_ next: GridCard, shape: GridShape, ink: CardInk, paint: GridPaint, drawings: CardDrawings) {
        let anew = shape != self.shape || ink.id != self.ink?.id
        guard next != card || anew else { return }
        let old = card
        card = next; self.shape = shape; self.ink = ink
        let frame = shape.picture
        if anew {
            picture.frame = frame; picture.cornerRadius = shape.radius
            picture.backgroundColor = paint.placeholder; avatar.backgroundColor = paint.placeholder
        }
        if anew || next.words != old?.words {
            drawn = drawings.words(next.words, width: shape.textWidth, ink: ink)
            let top = shape.textTop(drawn)
            words.contents = drawn?.image; words.contentsScale = ink.scale
            words.frame = CGRect(x: shape.textLeft, y: top, width: CGFloat(drawn?.image.width ?? 0) / ink.scale, height: CGFloat(drawn?.image.height ?? 0) / ink.scale)
            avatar.isHidden = !next.words.avatar
            avatar.frame = CGRect(x: shape.textLeft, y: top + (drawn?.metaTop ?? 0), width: GridMetrics.metaLine, height: GridMetrics.metaLine)
        }
        if anew || next.video.duration != old?.video.duration || next.video.live != old?.video.live {
            let live = next.video.live == true, length = next.video.duration.map { PlaybackTime.format($0) }
            if shape.kind == .row {
                place(chip, (live ? "LIVE" : length).flatMap { GridLabels.label($0, live ? .liveWord : .quiet, ink: ink) }) {
                    CGPoint(x: shape.size.width - $0.width, y: ((shape.size.height - $0.height) / 2).rounded())
                }
            } else {
                place(chip, (live ? "LIVE" : length).flatMap { GridLabels.label($0, live ? .live : .chip, ink: ink) }) {
                    CGPoint(x: frame.maxX - $0.width - Space.chipInset, y: frame.maxY - $0.height - Space.chipInset)
                }
            }
        }
        if anew || next.more != old?.more {
            place(more, next.more.flatMap { GridLabels.label("+\($0)", .stack, ink: ink) }) { CGPoint(x: frame.maxX - $0.width - Space.chipInset, y: frame.minY + Space.chipInset) }
        }
        if anew || next.number != old?.number { showNumber(paint: paint) }
        if anew || next.status.progress != old?.status.progress { showProgress(next.status.progress, paint: paint) }
        if anew || next.picked != old?.picked { showPicked(next.picked, paint: paint) }
        loadPicture(next.video, pixels: shape.pixels, paint: paint)
        loadAvatar(next.words.avatar ? next.avatar : nil)
    }

    /// A row's number is a play glyph while the pointer or the ring is on it.
    func point(_ on: Bool, paint: GridPaint) {
        guard on != pointed else { return }
        pointed = on
        showNumber(paint: paint)
    }

    private func showNumber(paint: GridPaint) {
        guard let shape, let ink, let value = card?.number else { number?.isHidden = true; return }
        let layer = number ?? { let layer = CALayer(); layer.delegate = StillLayers.shared; root.addSublayer(layer); number = layer; return layer }()
        let label = pointed ? paint.play.image.map { GridLabels.Label(image: $0, size: paint.play.size) } : GridLabels.label(String(value), .quiet, ink: ink)
        place(layer, label) { CGPoint(x: GridShape.number - $0.width, y: ((shape.size.height - $0.height) / 2).rounded()) }
    }

    /// Off screen: lets go of the pictures, and of downloads nobody else waits for.
    func clear() {
        pictureLoad?.cancel(); avatarLoad?.cancel(); pictureLoad = nil; avatarLoad = nil
        picture.contents = nil; avatar.contents = nil; words.contents = nil
        pictureURL = nil; avatarURL = nil; card = nil; drawn = nil
        shape = nil; ink = nil; pointed = false
        missing?.isHidden = true
        picture.transform = CATransform3DIdentity
        root.isHidden = true
    }

    /// Where the "+N" is, in the cell: a click on it opens the stack.
    var moreFrame: CGRect? { more.isHidden ? nil : more.frame.insetBy(dx: -4, dy: -4) }
    /// The avatar and the channel's name, which open the channel.
    var channelFrame: CGRect? {
        guard let card, let drawn, let shape, card.words.channel != nil else { return nil }
        let left = card.words.avatar ? CardText.avatarInset : 0
        return CGRect(x: shape.textLeft, y: shape.textTop(drawn) + drawn.metaTop, width: left + drawn.channelWidth, height: CardText.metaLine)
    }

    private func place(_ layer: CALayer, _ label: GridLabels.Label?, at origin: (CGSize) -> CGPoint) {
        layer.isHidden = label == nil
        guard let label else { layer.contents = nil; return }
        layer.contents = label.image
        layer.frame = CGRect(origin: origin(label.size), size: label.size)
    }

    private func showProgress(_ fraction: Float?, paint: GridPaint) {
        guard let fraction else { bar?.isHidden = true; return }
        let track = bar ?? {
            let track = CALayer(), fill = CALayer()
            for layer in [track, fill] { layer.delegate = StillLayers.shared }
            track.backgroundColor = CGColor(gray: 0, alpha: 0.45); fill.backgroundColor = paint.progress
            track.addSublayer(fill); picture.addSublayer(track); bar = track
            return track
        }()
        let size = picture.bounds.size, height = CardProgressBar.height
        track.isHidden = false
        track.frame = CGRect(x: 0, y: size.height - height, width: size.width, height: height)
        track.sublayers?.first?.frame = CGRect(x: 0, y: 0, width: (size.width * CGFloat(min(1, max(0, fraction)))).rounded(), height: height)
    }

    private func showPicked(_ picked: Bool?, paint: GridPaint) {
        check?.isHidden = picked == nil; pickedRing?.isHidden = picked != true
        guard let picked else { return }
        let mark = check ?? { let mark = CALayer(); mark.delegate = StillLayers.shared; root.addSublayer(mark); check = mark; return mark }()
        let glyph = picked ? paint.checked : paint.unchecked
        mark.contents = glyph.image
        mark.isHidden = false
        mark.frame = CGRect(x: Space.chipInset, y: Space.chipInset, width: glyph.size.width, height: glyph.size.height)
        guard picked else { return }
        let ring = pickedRing ?? { let ring = GridPaint.ringLayer(); root.addSublayer(ring); pickedRing = ring; return ring }()
        ring.borderColor = paint.pickedRing
        ring.isHidden = false
        GridPaint.put(ring, around: picture.frame, radius: picture.cornerRadius)
    }

    /// The little give of a pressed card.
    func press(_ down: Bool) {
        let scale = down ? Motion.press(Motion.pressTile) : 1
        let from = picture.presentation()?.transform ?? picture.transform
        picture.transform = CATransform3DMakeScale(scale, scale, 1)
        guard !Motion.reduced else { return }
        let give = CABasicAnimation(keyPath: "transform")
        give.fromValue = from; give.duration = Motion.fastSeconds
        picture.add(give, forKey: "press")
    }

    // MARK: Pictures

    private func loadPicture(_ video: FeedVideo, pixels: Int, paint: GridPaint) {
        let url = Thumbnail.primaryURL(videoID: video.id, listing: video.thumbnailURL)
        guard url != pictureURL || (picture.contents == nil && pictureLoad == nil) else { return }
        pictureLoad?.cancel(); pictureLoad = nil
        pictureURL = url; missing?.isHidden = true
        let fallback = CardArtwork.fallback(videoID: video.id, primary: url)
        guard let url else { picture.contents = nil; return }
        let ready = pictures.cached(url, pixels)
        picture.contents = ready ?? fallback.flatMap { pictures.cached($0, pixels) }
        guard ready == nil else { return }
        pictureLoad = Task { [weak self, load = pictures.load] in
            let image = await load(url, fallback, pixels)
            guard !Task.isCancelled, let self, self.pictureURL == url else { return }
            self.pictureLoad = nil
            guard let image else { if self.picture.contents == nil { self.showMissing(paint) }; return }
            if self.picture.contents == nil { Self.settle(self.picture) }
            self.picture.contents = image
        }
    }

    private func loadAvatar(_ url: URL?) {
        let url = url.flatMap { ChannelAvatar.sized($0, 64) }
        guard url != avatarURL || (avatar.contents == nil && avatarLoad == nil && url != nil) else { return }
        avatarLoad?.cancel(); avatarLoad = nil; avatarURL = url
        avatar.contents = url.flatMap { pictures.cached($0, 64) }
        guard let url, avatar.contents == nil else { return }
        avatarLoad = Task { [weak self, load = pictures.load] in
            let image = await load(url, nil, 64)
            guard !Task.isCancelled, let self, self.avatarURL == url else { return }
            self.avatarLoad = nil
            self.avatar.contents = image
        }
    }

    /// A picture arriving from the network or disk fades in; one from memory is simply there.
    private static func settle(_ layer: CALayer) {
        guard !Motion.reduced else { return }
        let fade = CATransition()
        fade.type = .fade; fade.duration = Motion.fastSeconds
        layer.add(fade, forKey: "arrive")
    }

    /// Neither picture exists (a private or removed video): says so, rather than looking as if it still loads.
    private func showMissing(_ paint: GridPaint) {
        let mark = missing ?? { let mark = CALayer(); mark.delegate = StillLayers.shared; picture.addSublayer(mark); missing = mark; return mark }()
        mark.contents = paint.missing.image
        mark.isHidden = false
        mark.frame = CGRect(x: ((picture.bounds.width - paint.missing.size.width) / 2).rounded(), y: ((picture.bounds.height - paint.missing.size.height) / 2).rounded(),
                            width: paint.missing.size.width, height: paint.missing.size.height)
    }
}

/// Layers that never animate by themselves: a scrolled or refilled card must be right at once.
final class StillLayers: NSObject, CALayerDelegate, @unchecked Sendable {   // holds nothing
    static let shared = StillLayers()
    nonisolated func action(for layer: CALayer, forKey event: String) -> (any CAAction)? { NSNull() }
}

/// What an appearance looks like, worked out once for every page: drawing its glyphs takes longer than laying out a page's cards.
@MainActor struct GridLook {
    /// The colours are in it because a new accent colour arrives under the same appearance's name.
    struct Key: Hashable { let appearance: NSAppearance.Name, scale: CGFloat, colors: [CGColor] }
    let key: Key, ink: CardInk, paint: GridPaint
    private static var known: [Key: GridLook] = [:]

    static func of(_ appearance: NSAppearance, scale: CGFloat) -> GridLook {
        var colors: [CGColor] = []
        appearance.performAsCurrentDrawingAppearance { colors = [NSColor.labelColor, .controlAccentColor].map(\.cgColor) }
        let key = Key(appearance: appearance.name, scale: scale, colors: colors)
        if let look = known[key] { return look }
        if known.count >= 6 { known = [:] }
        let look = GridLook(key: key, ink: CardInk(appearance: appearance, scale: scale), paint: GridPaint(appearance: appearance, scale: scale))
        known[key] = look
        return look
    }
}

/// The grid's colours and glyphs for one appearance.
@MainActor struct GridPaint {
    struct Glyph { let image: CGImage?; let size: CGSize }
    let placeholder: CGColor, canvas: CGColor, progress: CGColor, ring: CGColor, pickedRing: CGColor, edge: CGColor
    /// Behind a day's heading while cards pass under it.
    let heading: CGColor?
    let shadowOpacity: Float
    let checked: Glyph, unchecked: Glyph, missing: Glyph, play: Glyph
    let wash: CGColor

    init(appearance: NSAppearance, scale: CGFloat) {
        var made: GridPaint?
        appearance.performAsCurrentDrawingAppearance { made = MainActor.assumeIsolated { GridPaint(current: appearance, scale: scale) } }
        self = made!
    }

    private init(current appearance: NSAppearance, scale: CGFloat) {
        func color(_ color: NSColor) -> CGColor { color.usingColorSpace(.sRGB)?.cgColor ?? color.cgColor }
        func glyph(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight, _ tints: [NSColor], disc: CGFloat? = nil) -> Glyph {
            guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: weight).applying(.init(paletteColors: tints))) else { return Glyph(image: nil, size: .zero) }
            let box = disc.map { CGSize(width: $0, height: $0) } ?? symbol.size
            guard let context = CGContext(data: nil, width: Int((box.width * scale).rounded(.up)), height: Int((box.height * scale).rounded(.up)), bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Glyph(image: nil, size: .zero) }
            context.scaleBy(x: scale, y: scale)
            if disc != nil { context.setFillColor(CGColor(gray: 0, alpha: 0.55)); context.fillEllipse(in: CGRect(origin: .zero, size: box)) }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            symbol.draw(in: CGRect(x: (box.width - symbol.size.width) / 2, y: (box.height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height))
            NSGraphicsContext.restoreGraphicsState()
            return Glyph(image: context.makeImage(), size: box)
        }
        placeholder = color(NSColor(TubeStyle.placeholder))
        canvas = color(NSColor(TubeStyle.canvas))
        heading = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? canvas : canvas.copy(alpha: 0.94)
        progress = color(NSColor(TubeStyle.progress))
        // In full: the system's focus colour is the accent at half strength, too faint beside a picture. A picked card has its tick too.
        ring = color(.controlAccentColor)
        pickedRing = color(.controlAccentColor.withAlphaComponent(0.55))
        edge = color(NSColor(TubeStyle.edge))
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        shadowOpacity = Float(dark ? Elevation.lift.opacity : Elevation.lift.opacity / 2)
        checked = glyph("checkmark.circle.fill", 20, .semibold, [.black.withAlphaComponent(0.8), .white], disc: 32)
        unchecked = glyph("circle", 20, .semibold, [.white], disc: 32)
        play = glyph("play.fill", 11, .medium, [.labelColor])
        wash = color(NSColor(Fill.hover))
        missing = glyph("photo.badge.exclamationmark", 18, .regular, [.tertiaryLabelColor])
    }

    /// The ring sits 4 pt outside the picture, its corners concentric with it.
    static func ringFrame(around picture: CGRect) -> CGRect { picture.insetBy(dx: -4, dy: -4) }
    static func put(_ ring: CALayer, around picture: CGRect, radius: CGFloat) { ring.frame = ringFrame(around: picture); ring.cornerRadius = radius + 4 }
    static func ringLayer() -> CALayer {
        let ring = CALayer()
        ring.delegate = StillLayers.shared
        ring.borderWidth = 2.5; ring.cornerCurve = .continuous
        return ring
    }
}
