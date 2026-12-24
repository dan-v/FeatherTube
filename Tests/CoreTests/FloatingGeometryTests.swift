import CoreGraphics
import Testing
import TubeCore

@Suite struct FloatingGeometryTests {
    @Test func floatingGeometry() {
        typealias G = FloatingGeometry
        let visible = CGRect(x: 0, y: 80, width: 1440, height: 790)   // Dock below, menu bar above
        let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let size = CGSize(width: 480, height: 270)

        // Sizes keep the shape, respect the screen, and survive bad input.
        #expect(G.size(longSide: 480, aspect: 16 / 9, in: visible) == size)
        #expect(G.size(longSide: 320, aspect: 9 / 16, in: visible).height == 320, "the long side of a vertical video is its height")
        #expect(G.size(longSide: 100, aspect: 16 / 9, in: visible).width == G.smallest)
        let huge = G.size(longSide: 9000, aspect: 16 / 9, in: visible)
        #expect(huge.width <= visible.width - 32 && huge.height <= visible.height - 32)
        let tall = G.size(longSide: 9000, aspect: 9 / 16, in: visible)
        #expect(tall.height <= visible.height - 32 && tall.width <= visible.width - 32)
        #expect(G.size(longSide: .nan, aspect: 0, in: visible).width == 480)
        #expect(G.size(longSide: 480, aspect: .infinity, in: visible).height == 270)

        // Pressing: the progress line is on the bottom edge, so a press there scrubs, at any height in its band, rather than resizing.
        for y in [0, 2, 5, 6, 11, 18, 23] as [CGFloat] {
            #expect(G.press(at: CGPoint(x: 240, y: y), in: size, scrubs: true) == .scrub, "the line and its band scrub at \(y)")
        }
        #expect(G.press(at: CGPoint(x: 240, y: 24), in: size, scrubs: true) == .move)
        #expect(G.press(at: CGPoint(x: 13, y: 2), in: size, scrubs: true) == .scrub && G.press(at: CGPoint(x: 1, y: 13), in: size, scrubs: true) == .scrub, "close to its ends too")
        #expect(G.press(at: CGPoint(x: 4, y: 4), in: size, scrubs: true) == .resize(x: -1, y: -1) && G.press(at: CGPoint(x: 476, y: 4), in: size, scrubs: true) == .resize(x: 1, y: -1), "the corners still resize")
        // With no line to press (controls hidden, or playback failed) the bottom edge resizes like the others.
        #expect(G.press(at: CGPoint(x: 240, y: 2), in: size, scrubs: false) == .resize(x: 0, y: -1))
        #expect(G.press(at: CGPoint(x: 2, y: 135), in: size, scrubs: true) == .resize(x: -1, y: 0) && G.press(at: CGPoint(x: 479, y: 135), in: size, scrubs: true) == .resize(x: 1, y: 0))
        #expect(G.press(at: CGPoint(x: 240, y: 268), in: size, scrubs: true) == .resize(x: 0, y: 1) && G.press(at: CGPoint(x: 470, y: 260), in: size, scrubs: true) == .resize(x: 1, y: 1))
        #expect(G.press(at: CGPoint(x: 240, y: 135), in: size, scrubs: true) == .move)

        // Corners sit inside the visible frame, clear of Dock and menu bar.
        for corner in FloatingCorner.allCases {
            let frame = G.frame(corner: corner, size: size, in: visible)
            #expect(visible.contains(frame))
            #expect(G.nearestCorner(of: frame, in: visible) == corner)
        }
        #expect(G.frame(corner: .topLeft, size: size, in: visible).minX == 16)
        #expect(G.frame(corner: .bottomRight, size: size, in: visible).minY == 96)

        // The quadrant of the centre decides, even dropped partly off screen.
        #expect(G.nearestCorner(of: CGRect(x: 100, y: 700, width: 480, height: 270), in: visible) == .topLeft)
        #expect(G.nearestCorner(of: CGRect(x: 1300, y: 100, width: 480, height: 270), in: visible) == .bottomRight)
        #expect(FloatingCorner.topLeft.opposite == .bottomRight && FloatingCorner.bottomLeft.opposite == .topRight)

        // It stays where it's put, lines up near an edge, and holds its place through a new size.
        let put = CGRect(x: 600, y: 400, width: 480, height: 270)
        let held = G.spot(of: put, in: visible)
        #expect(abs(G.frame(spot: held, size: put.size, in: visible).minX - put.minX) < 0.5 && abs(G.frame(spot: held, size: put.size, in: visible).minY - put.minY) < 0.5, "a drop stays where it landed")
        for corner in FloatingCorner.allCases {
            #expect(G.frame(spot: FloatingSpot(corner: corner), size: size, in: visible) == G.frame(corner: corner, size: size, in: visible))
        }
        let nearEdge = G.frame(corner: .topLeft, size: size, in: visible).offsetBy(dx: 10, dy: -10)
        #expect(G.spot(of: nearEdge, in: visible) == FloatingSpot(corner: .topLeft), "close to an edge lines up with it")
        for corner in FloatingCorner.allCases {
            let frame = G.frame(corner: corner, size: size, in: visible)
            let near = frame.offsetBy(dx: corner.rawValue.hasSuffix("Left") ? 60 : -60, dy: corner.rawValue.hasPrefix("top") ? -60 : 60)
            #expect(G.spot(of: near, in: visible) == FloatingSpot(corner: corner), "close to a corner goes into it")
        }
        let alongTop = G.frame(corner: .topLeft, size: size, in: visible).offsetBy(dx: 200, dy: -10)
        let alongSpot = G.spot(of: alongTop, in: visible)
        #expect(alongSpot.y == 1 && alongSpot.x > 0 && abs(G.frame(spot: alongSpot, size: size, in: visible).minX - alongTop.minX) < 0.5, "along an edge, away from a corner, it stays")
        let larger = G.frame(spot: held, size: CGSize(width: 720, height: 405), in: visible)
        #expect(visible.contains(larger), "a new size stays on the screen")
        #expect(FloatingSpot(x: .nan, y: 9).x == 1 && FloatingSpot(x: .nan, y: 9).y == 1 && FloatingSpot(x: -3, y: .infinity).x == 0)

        // Dodge: farthest from the pointer, and it always moves.
        for corner in FloatingCorner.allCases {
            let frame = G.frame(corner: corner, size: size, in: visible)
            let onPlayer = CGPoint(x: frame.midX, y: frame.midY)
            #expect(G.dodge(from: corner, pointer: onPlayer, in: visible) == corner.opposite, "pointer on the player: straight across")
            for pointer in [CGPoint(x: 10, y: 90), CGPoint(x: 1430, y: 860), CGPoint(x: 720, y: 475)] {
                #expect(G.dodge(from: corner, pointer: pointer, in: visible) != corner, "a dodge that doesn't move looks broken")
            }
        }
        #expect(G.dodge(from: .topLeft, pointer: CGPoint(x: 10, y: 860), in: visible) == .bottomRight)
        #expect(G.dodge(from: .bottomLeft, pointer: CGPoint(x: 1430, y: 860), in: visible) == .topRight, "already farthest: the opposite")

        #expect(G.nearestScreen(to: CGPoint(x: 1500, y: 500), in: [visible, second]) == 1)
        #expect(G.nearestScreen(to: CGPoint(x: -500, y: 500), in: [visible, second]) == 0)
        #expect(G.nearestScreen(to: .zero, in: []) == nil)

        // Resize: the shape holds and the far corner stays put.
        let start = CGRect(x: 100, y: 100, width: 480, height: 270)
        let grown = G.resized(start, dx: 160, dy: 0, x: 1, y: 1, aspect: 16 / 9, in: visible)
        #expect(grown.width == 640 && grown.height == 360 && grown.minX == 100 && grown.minY == 100)
        let fromTopLeft = G.resized(start, dx: -160, dy: 90, x: -1, y: 1, aspect: 16 / 9, in: visible)
        #expect(fromTopLeft.width == 640 && fromTopLeft.maxX == start.maxX && fromTopLeft.minY == start.minY)
        let fromBottomRight = G.resized(start, dx: 0, dy: -90, x: 1, y: -1, aspect: 16 / 9, in: visible)
        #expect(fromBottomRight.height == 360 && fromBottomRight.maxY == start.maxY && fromBottomRight.minX == start.minX)
        let shrunk = G.resized(start, dx: -2000, dy: 0, x: 1, y: 0, aspect: 16 / 9, in: visible)
        #expect(shrunk.width == G.smallest && abs(shrunk.midY - start.midY) <= 1, "an edge keeps its middle, down to the smallest")
        let fromTop = G.resized(start, dx: 0, dy: 90, x: 0, y: 1, aspect: 16 / 9, in: visible)
        #expect(fromTop.height == 360 && fromTop.width == 640 && abs(fromTop.midX - start.midX) <= 1)
        let vertical = G.resized(CGRect(x: 0, y: 100, width: 180, height: 320), dx: 0, dy: 160, x: 1, y: 1, aspect: 9 / 16, in: visible)
        #expect(vertical.height == 480 && vertical.width == 270)
        let capped = G.resized(start, dx: 9000, dy: 9000, x: 1, y: 1, aspect: 16 / 9, in: visible)
        #expect(capped.width <= visible.width && capped.height <= visible.height)

        // Off screen is never left alone.
        #expect(G.broughtBack(start, visibleFrames: [visible]) == start)
        for gone in [CGRect(x: 3000, y: 300, width: 480, height: 270), CGRect(x: -2000, y: -2000, width: 480, height: 270), CGRect(x: 1200, y: 300, width: 480, height: 270)] {
            #expect(visible.contains(G.broughtBack(gone, visibleFrames: [visible])), "\(gone)")
        }
        #expect(G.broughtBack(CGRect(x: 2000, y: 300, width: 480, height: 270), visibleFrames: [visible, second]).minX == 2000, "still on the other screen")
        let oversized = G.broughtBack(CGRect(x: 5000, y: 0, width: 4000, height: 2250), visibleFrames: [visible])
        #expect(visible.contains(oversized.insetBy(dx: 0.5, dy: 0.5)))
        let nan = G.broughtBack(CGRect(x: CGFloat.nan, y: 0, width: 480, height: 270), visibleFrames: [visible])
        #expect(visible.intersects(nan))
        #expect(G.broughtBack(start, visibleFrames: []) == start)

        // Tuck: the sliver stays reachable, and never to an edge that leads onto another screen.
        let left = G.frame(corner: .topLeft, size: size, in: visible), right = G.frame(corner: .topRight, size: size, in: visible)
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(G.tuckEdge(for: left, screen: screen, allScreens: [screen]) == .left)
        #expect(G.tuckEdge(for: right, screen: screen, allScreens: [screen]) == .right)
        #expect(G.tuckEdge(for: right, screen: screen, allScreens: [screen, second]) == .left, "the right edge is shared")
        let leftScreen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        #expect(G.tuckEdge(for: right, screen: screen, allScreens: [leftScreen, screen, second]) == .bottom, "middle screen")
        let below = CGRect(x: 0, y: -900, width: 1440, height: 900)
        #expect(G.tuckEdge(for: right, screen: screen, allScreens: [leftScreen, screen, second, below]) == nil, "nowhere free: refuse")
        let raised = CGRect(x: 1440, y: 2000, width: 1920, height: 1080)
        #expect(G.tuckEdge(for: right, screen: screen, allScreens: [screen, raised]) == .right, "a screen beside but well above doesn't catch it")

        let tuckedLeft = G.tucked(left, edge: .left, visible: visible)
        #expect(tuckedLeft.maxX == visible.minX + G.sliver && tuckedLeft.size == size && tuckedLeft.minY == left.minY)
        let tuckedRight = G.tucked(right, edge: .right, visible: visible)
        #expect(tuckedRight.minX == visible.maxX - G.sliver)
        #expect(G.tucked(right, edge: .bottom, visible: visible).maxY == visible.minY + G.sliver)
        #expect(visible.intersection(tuckedRight).width == G.sliver)

        #expect(G.draggedPast(start, screen: screen, visible: visible, allScreens: [screen]) == nil)
        #expect(G.draggedPast(CGRect(x: -200, y: 300, width: 480, height: 270), screen: screen, visible: visible, allScreens: [screen]) == .left)
        #expect(G.draggedPast(CGRect(x: -100, y: 300, width: 480, height: 270), screen: screen, visible: visible, allScreens: [screen]) == nil, "a little over is a snap")
        #expect(G.draggedPast(CGRect(x: 1200, y: 300, width: 480, height: 270), screen: screen, visible: visible, allScreens: [screen]) == .right)
        #expect(G.draggedPast(CGRect(x: 1200, y: 300, width: 480, height: 270), screen: screen, visible: visible, allScreens: [screen, second]) == nil, "over onto the next screen isn't a tuck")

        // The spring leaves at 0, overshoots only softly, and has settled by its duration.
        #expect(G.spring(at: 0) == 0 && G.spring(at: -1) == 0)
        let samples = stride(from: 0.0, through: 2.0, by: 0.004).map { G.spring(at: $0) }
        #expect(samples.max()! > 1 && samples.max()! < 1.02, "soft: \(samples.max()!)")
        #expect(abs(G.spring(at: G.springDuration) - 1) < 0.001, "\(G.spring(at: G.springDuration))")

        // Click-through only while every condition holds; the shortcuts' own modifiers include Option and must not trigger it.
        #expect(FloatingPeek.shouldPeek(option: true, otherModifiers: false, pointerInside: true, available: true))
        #expect(!FloatingPeek.shouldPeek(option: false, otherModifiers: false, pointerInside: true, available: true))
        #expect(!FloatingPeek.shouldPeek(option: true, otherModifiers: true, pointerInside: true, available: true))
        #expect(!FloatingPeek.shouldPeek(option: true, otherModifiers: false, pointerInside: false, available: true))
        #expect(!FloatingPeek.shouldPeek(option: true, otherModifiers: false, pointerInside: true, available: false))
    }
}
