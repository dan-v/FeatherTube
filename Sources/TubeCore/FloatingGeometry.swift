import CoreGraphics

/// Where the floating player rests. Screen coordinates: y grows upward, as AppKit's do.
public enum FloatingCorner: String, CaseIterable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight

    public var opposite: FloatingCorner {
        switch self {
        case .topLeft: .bottomRight
        case .topRight: .bottomLeft
        case .bottomLeft: .topRight
        case .bottomRight: .topLeft
        }
    }
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    var isTop: Bool { self == .topLeft || self == .topRight }
}

/// A place on a screen: 0 to 1 across and up. Saved values may be anything, so they're held in range.
public struct FloatingSpot: Equatable, Sendable {
    public var x: Double, y: Double
    public init(x: Double, y: Double) {
        func held(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 1 }
        self.x = held(x); self.y = held(y)
    }
    public init(corner: FloatingCorner) { self.init(x: corner.isLeft ? 0 : 1, y: corner.isTop ? 1 : 0) }
}

public enum FloatingEdge: String, Sendable { case left, right, bottom }

/// What a press on the floating player starts. `x` and `y` say which side a resize moves (-1 left or bottom, 1 right or top).
public enum FloatingPress: Equatable, Sendable { case scrub, resize(x: Int, y: Int), move }

/// The arithmetic of the floating player, with no window in sight.
public enum FloatingGeometry {
    public static let margin: CGFloat = 16
    /// How close to an edge a dropped player lines up with it.
    static let magnet: CGFloat = 24
    /// Corners pull harder: a drop this close to both edges of one goes into it.
    static let cornerMagnet: CGFloat = 72
    /// How much of a tucked player stays on screen, enough to find with the pointer.
    public static let sliver: CGFloat = 14
    /// How far up from the bottom edge the progress line is pressed and hovered, though it's only a few points tall: as on a card's
    /// preview. The mini picture's too.
    public static let scrubBand: CGFloat = 24

    /// Hover and press ask the same question, so what lights up under the pointer is what a press does. `scrubs`: the line is
    /// showing. Then its band wins the whole bottom edge, where the line is, and only small corners of it still resize; the
    /// other edges resize as ever. From the bottom left, y up.
    public static func press(at point: CGPoint, in size: CGSize, scrubs: Bool) -> FloatingPress {
        let inBand = scrubs && point.y < scrubBand
        let corner: CGFloat = inBand ? 12 : 18, edge: CGFloat = 6
        let left = point.x < corner, right = point.x > size.width - corner, bottom = point.y < corner, top = point.y > size.height - corner
        if (left || right) && (bottom || top) { return .resize(x: left ? -1 : 1, y: bottom ? -1 : 1) }
        if inBand { return .scrub }
        if point.x < edge { return .resize(x: -1, y: 0) }
        if point.x > size.width - edge { return .resize(x: 1, y: 0) }
        if point.y < edge { return .resize(x: 0, y: -1) }
        if point.y > size.height - edge { return .resize(x: 0, y: 1) }
        return .move
    }

    /// The long side of the three sizes.
    public static let sizes: [CGFloat] = [320, 480, 720]
    public static let smallest: CGFloat = 240
    /// A drag that leaves this much of the player past a free screen edge tucks it.
    static let tuckFraction: CGFloat = 0.35

    /// The player's size for a long side, its shape kept, and never larger than the screen allows.
    public static func size(longSide: CGFloat, aspect: CGFloat, in visible: CGRect) -> CGSize {
        let aspect = aspect.isFinite && aspect > 0 ? aspect : 16 / 9
        var long = longSide.isFinite ? max(smallest, longSide) : sizes[1]
        let room = CGSize(width: max(1, visible.width - margin * 2), height: max(1, visible.height - margin * 2))
        let widest = min(room.width, room.height * aspect), tallest = min(room.height, room.width / aspect)
        long = min(long, max(widest, tallest))
        return aspect >= 1 ? CGSize(width: (long).rounded(), height: (long / aspect).rounded())
                           : CGSize(width: (long * aspect).rounded(), height: (long).rounded())
    }

    public static func longSide(of size: CGSize) -> CGFloat { max(size.width, size.height) }

    public static func frame(corner: FloatingCorner, size: CGSize, in visible: CGRect) -> CGRect {
        CGRect(x: corner.isLeft ? visible.minX + margin : visible.maxX - margin - size.width,
               y: corner.isTop ? visible.maxY - margin - size.height : visible.minY + margin,
               width: size.width, height: size.height)
    }

    /// Where it sits, as a share of the room it has to move in, so it holds its place through a new size or another screen.
    public static func frame(spot: FloatingSpot, size: CGSize, in visible: CGRect) -> CGRect {
        CGRect(x: visible.minX + margin + spot.x * max(0, visible.width - 2 * margin - size.width),
               y: visible.minY + margin + spot.y * max(0, visible.height - 2 * margin - size.height),
               width: size.width, height: size.height)
    }

    /// Where a dropped player stays: exactly there, except that close to an edge it lines up with the edge, and close to a
    /// corner it goes into the corner.
    public static func spot(of frame: CGRect, in visible: CGRect) -> FloatingSpot {
        let roomX = visible.width - 2 * margin - frame.width, roomY = visible.height - 2 * margin - frame.height
        func corner(_ start: CGFloat, _ low: CGFloat, _ room: CGFloat) -> Double? {
            guard room > 0 else { return 0 }
            let offset = start - low - margin
            return offset < cornerMagnet ? 0 : offset > room - cornerMagnet ? 1 : nil
        }
        if let x = corner(frame.minX, visible.minX, roomX), let y = corner(frame.minY, visible.minY, roomY) { return FloatingSpot(x: x, y: y) }
        func share(_ start: CGFloat, _ low: CGFloat, _ room: CGFloat) -> Double {
            guard room > 0 else { return 0 }
            let offset = start - low - margin
            if offset < magnet { return 0 }
            if offset > room - magnet { return 1 }
            return Double(offset / room)
        }
        return FloatingSpot(x: share(frame.minX, visible.minX, roomX), y: share(frame.minY, visible.minY, roomY))
    }

    /// The corner a dropped player belongs to: the quadrant its centre landed in.
    public static func nearestCorner(of frame: CGRect, in visible: CGRect) -> FloatingCorner {
        let left = frame.midX < visible.midX, top = frame.midY >= visible.midY
        return top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
    }

    /// The corner farthest from the pointer. If that's where the player already is, the pointer isn't what's being avoided: the opposite corner.
    public static func dodge(from current: FloatingCorner, pointer: CGPoint, in visible: CGRect) -> FloatingCorner {
        let centre = CGPoint(x: visible.midX, y: visible.midY)
        let far: FloatingCorner = pointer.y >= centre.y ? (pointer.x < centre.x ? .bottomRight : .bottomLeft)
                                                        : (pointer.x < centre.x ? .topRight : .topLeft)
        return far == current ? current.opposite : far
    }

    /// The screen holding a point, or else the closest one.
    public static func nearestScreen(to point: CGPoint, in frames: [CGRect]) -> Int? {
        if let inside = frames.firstIndex(where: { $0.contains(point) }) { return inside }
        func distance(_ rect: CGRect) -> CGFloat {
            let dx = max(rect.minX - point.x, 0, point.x - rect.maxX), dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
            return dx * dx + dy * dy
        }
        return frames.indices.min { distance(frames[$0]) < distance(frames[$1]) }
    }

    /// Resizing from a grip. `x` and `y` say which side moves (-1 left or bottom, 1 right or top, 0 neither); the opposite
    /// side stays put, or the middle when neither moves. The larger of the pointer's two movements sets the size.
    public static func resized(_ start: CGRect, dx: CGFloat, dy: CGFloat, x: Int, y: Int, aspect: CGFloat, in visible: CGRect) -> CGRect {
        let aspect = aspect.isFinite && aspect > 0 ? aspect : 16 / 9
        let byWidth = start.width + dx * CGFloat(x), byHeight = (start.height + dy * CGFloat(y)) * aspect
        let width = x == 0 ? byHeight : y == 0 ? byWidth : max(byWidth, byHeight)
        let size = size(longSide: aspect >= 1 ? width : width / aspect, aspect: aspect, in: visible)
        let originX = x > 0 ? start.minX : x < 0 ? start.maxX - size.width : start.midX - size.width / 2
        let originY = y > 0 ? start.minY : y < 0 ? start.maxY - size.height : start.midY - size.height / 2
        return CGRect(origin: CGPoint(x: originX, y: originY), size: size)
    }

    /// The frame unchanged if a usable part of it is on some screen; otherwise moved fully onto the nearest screen. Also shrinks to fit.
    public static func broughtBack(_ frame: CGRect, visibleFrames: [CGRect]) -> CGRect {
        guard !visibleFrames.isEmpty else { return frame }
        let finite = frame.origin.x.isFinite && frame.origin.y.isFinite && frame.width.isFinite && frame.height.isFinite && frame.width > 0 && frame.height > 0
        let safe = finite ? frame : CGRect(x: visibleFrames[0].minX, y: visibleFrames[0].minY, width: sizes[1], height: sizes[1] * 9 / 16)
        if visibleFrames.contains(where: { safe.intersection($0).width >= safe.width - 0.5 && safe.intersection($0).height >= safe.height - 0.5 }) { return safe }
        let index = nearestScreen(to: CGPoint(x: safe.midX, y: safe.midY), in: visibleFrames) ?? 0
        let visible = visibleFrames[index]
        let scale = min(1, visible.width / safe.width, visible.height / safe.height)
        let width = safe.width * scale, height = safe.height * scale
        return CGRect(x: min(max(safe.minX, visible.minX), visible.maxX - width),
                      y: min(max(safe.minY, visible.minY), visible.maxY - height), width: width, height: height)
    }

    /// Is the screen edge open, so something pushed past it really goes out of sight? Past an edge shared with another screen it would only appear there.
    public static func isFree(_ edge: FloatingEdge, of screen: CGRect, for frame: CGRect, others: [CGRect]) -> Bool {
        let beyond: CGRect
        switch edge {
        case .left: beyond = CGRect(x: screen.minX - frame.width, y: frame.minY, width: frame.width, height: frame.height)
        case .right: beyond = CGRect(x: screen.maxX, y: frame.minY, width: frame.width, height: frame.height)
        case .bottom: beyond = CGRect(x: frame.minX, y: screen.minY - frame.height, width: frame.width, height: frame.height)
        }
        return !others.contains { $0 != screen && $0.intersects(beyond) }
    }

    /// Which edge a tuck goes to: the nearer side, else the other, else the bottom. Nil when every one leads onto another screen.
    public static func tuckEdge(for frame: CGRect, screen: CGRect, allScreens: [CGRect]) -> FloatingEdge? {
        let sides: [FloatingEdge] = frame.midX < screen.midX ? [.left, .right, .bottom] : [.right, .left, .bottom]
        return sides.first { isFree($0, of: screen, for: frame, others: allScreens) }
    }

    /// The sliver: the player past the edge, except for a strip. Measured from the visible frame so the Dock doesn't cover the strip.
    public static func tucked(_ frame: CGRect, edge: FloatingEdge, visible: CGRect) -> CGRect {
        var result = frame
        switch edge {
        case .left: result.origin.x = visible.minX + sliver - frame.width
        case .right: result.origin.x = visible.maxX - sliver
        case .bottom: result.origin.y = visible.minY + sliver - frame.height
        }
        if edge != .bottom { result.origin.y = min(max(result.minY, visible.minY), visible.maxY - result.height) }
        else { result.origin.x = min(max(result.minX, visible.minX), visible.maxX - result.width) }
        return result
    }

    /// The free side edge a dropped player has been dragged past, if any. Sides only: past the bottom is where the Dock is, and nobody drags to the top.
    public static func draggedPast(_ frame: CGRect, screen: CGRect, visible: CGRect, allScreens: [CGRect]) -> FloatingEdge? {
        let past = frame.width * tuckFraction
        if visible.minX - frame.minX >= past, isFree(.left, of: screen, for: frame, others: allScreens) { return .left }
        if frame.maxX - visible.maxX >= past, isFree(.right, of: screen, for: frame, others: allScreens) { return .right }
        return nil
    }

    /// Progress of a soft spring from 0 toward 1 at a time in seconds; a little overshoot, as `dampingFraction` under 1 gives.
    public static func spring(at time: Double, response: Double = 0.42, dampingFraction: Double = 0.82) -> Double {
        guard time > 0 else { return 0 }
        let natural = 2 * Double.pi / response, damping = dampingFraction * natural
        let damped = natural * (1 - dampingFraction * dampingFraction).squareRoot()
        return 1 - exp(-damping * time) * (cos(damped * time) + damping / damped * sin(damped * time))
    }
    /// When the spring above has settled to within a fraction of a point.
    public static let springDuration = 0.8
}

/// Get out of the way: the player goes click-through only while all of this holds. It's checked on every change and,
/// while click-through, many times a second, because a window that stays click-through can't be reached to fix it.
public enum FloatingPeek {
    public static func shouldPeek(option: Bool, otherModifiers: Bool, pointerInside: Bool, available: Bool) -> Bool {
        option && !otherModifiers && pointerInside && available
    }
}
