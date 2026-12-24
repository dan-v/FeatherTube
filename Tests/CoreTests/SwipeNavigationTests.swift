import Testing
import TubeCore

@Suite struct SwipeNavigationTests {
    @Test func swipeNavigation() {
        func swipe(_ steps: [(Double, Double)], back: Bool = true, forward: Bool = true, ignore: Bool = false,
                   momentumAfter: Bool = false) -> (SwipeNavigation.Outcome?, Double) {
            var gesture = SwipeNavigation()
            _ = gesture.handle(phase: .began, dx: 0, dy: 0, canGoBack: back, canGoForward: forward)
            if ignore { gesture.ignoreThisGesture() }
            for (x, y) in steps { _ = gesture.handle(phase: .changed, dx: x, dy: y, canGoBack: back, canGoForward: forward) }
            let progress = gesture.progress(canGoBack: back, canGoForward: forward)
            let outcome = gesture.handle(phase: .ended, dx: 0, dy: 0, canGoBack: back, canGoForward: forward)
            if momentumAfter {
                #expect(gesture.handle(phase: .changed, momentum: true, dx: 500, dy: 0, canGoBack: back, canGoForward: forward) == nil)
            }
            return (outcome, progress)
        }
        let right = Array(repeating: (30.0, 1.0), count: 5)   // 150 pt to the right, nearly level
        #expect(swipe(right).0 == .back && swipe(right).1 == 1, "fingers right past the distance: Back")
        #expect(swipe(right.map { (-$0.0, $0.1) }).0 == .forward, "fingers left: Forward")
        #expect(swipe(Array(repeating: (20.0, 0.0), count: 3)).0 == nil, "60 pt springs back")
        let partway = swipe(Array(repeating: (20.0, 0.0), count: 3)).1
        #expect(abs(partway - 0.5) < 0.001, "progress is the share of the distance: \(partway)")
        #expect(swipe(Array(repeating: (10.0, 30.0), count: 8)).0 == nil, "mostly vertical is the page's scroll")
        #expect(swipe([(4, 3)] + right).0 == nil, "a diagonal start is decided against for the whole gesture")
        #expect(swipe(right, back: false).0 == nil && swipe(right, back: false).1 == 0, "nowhere to go back: no move, no indicator")
        #expect(swipe(right, ignore: true).0 == nil, "begun over the picture or a sideways list: left alone")
        #expect(swipe(right, momentumAfter: true).0 == .back, "the glide after lifting is never a second swipe")
        #expect(swipe([(2, 0), (2, 0)]).0 == nil, "resting fingers don't start one")
        // A swipe that goes right, then comes back left before lifting, doesn't move.
        #expect(swipe(right + Array(repeating: (-30.0, 0.0), count: 5)).0 == nil)
        // A wheel or a phaseless precise event is never a swipe.
        var wheel = SwipeNavigation()
        _ = wheel.handle(phase: .began, precise: false, dx: 0, dy: 0, canGoBack: true, canGoForward: true)
        for _ in 0..<5 { _ = wheel.handle(phase: .changed, precise: false, dx: 40, dy: 0, canGoBack: true, canGoForward: true) }
        #expect(wheel.handle(phase: .ended, precise: false, dx: 0, dy: 0, canGoBack: true, canGoForward: true) == nil)
    }
}
