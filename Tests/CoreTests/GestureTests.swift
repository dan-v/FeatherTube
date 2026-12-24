import Foundation
import Testing
import TubeCore

@Suite struct GestureTests {
    /// The trackpad gestures over the picture: which way a scroll is read, the volume's intent threshold, and pinch to fill.
    @Test func trackpadGestures() {
        func run(_ gesture: inout TrackpadGesture, _ steps: [(TrackpadGesture.Phase?, Double, Double)], momentum: Bool = false,
                 position: Double = 100, duration: Double = 600, volume: Float = 0.5) -> [TrackpadGesture.Output] {
            steps.map { gesture.handle(phase: $0.0, momentum: momentum, precise: true, dx: $0.1, dy: $0.2, position: position, duration: duration, volume: volume) }
        }

        // Sideways scrubs at 0.15 s a point, and seeks once, on lifting.
        var inline = TrackpadGesture(allowsVolume: false)
        let scrub = run(&inline, [(.began, 0, 0), (.changed, 40, 2), (.changed, 60, 0), (.ended, 0, 0)])
        #expect(scrub[0] == .pass && scrub[1] == .scrub(target: 106, from: 100) && scrub[2] == .scrub(target: 115, from: 100), "A sideways swipe scrubs: \(scrub)")
        #expect(scrub[3] == .commit(115), "Lifting seeks once")
        #expect(run(&inline, [(nil, 30, 0)], momentum: true) == [.consumed], "The glide after a scrub is swallowed")
        // Clamped at both ends, and long videos move faster.
        var back = TrackpadGesture(allowsVolume: false)
        #expect(run(&back, [(.began, -10, 0), (.changed, -2000, 0)]).last == .scrub(target: 0, from: 100), "Never before the start")
        #expect(TrackpadGesture.secondsPerPoint(duration: 600) == 0.15 && TrackpadGesture.secondsPerPoint(duration: 4 * 3600) == 3.6)

        // Another video opens under the fingers: with no length to move along it's still over when they lift, or its label would stay.
        var orphan = TrackpadGesture(allowsVolume: false)
        _ = run(&orphan, [(.began, 0, 0), (.changed, 40, 0)])
        #expect(run(&orphan, [(.changed, 10, 0), (.ended, 0, 0)], duration: 0) == [.consumed, .cancel])

        // Inline, up and down are the page's, from the first event to the glide.
        var page = TrackpadGesture(allowsVolume: false)
        let scrolled = run(&page, [(.began, 0, -3), (.changed, 1, -30), (.changed, 0, -40), (.ended, 0, 0)])
        #expect(scrolled.allSatisfy { $0 == .pass }, "Inline vertical scrolling goes to the page: \(scrolled)")
        #expect(run(&page, [(nil, 0, -20)], momentum: true) == [.pass], "And so does its glide")
        // A diagonal is nobody's: neither a scrub nor a volume change.
        var diagonal = TrackpadGesture(allowsVolume: true)
        #expect(run(&diagonal, [(.began, 10, 9), (.changed, 30, 30)]).allSatisfy { $0 == .pass }, "A diagonal does nothing")

        // Full screen: volume only after the intent threshold, and no jump when it engages.
        var full = TrackpadGesture(allowsVolume: true)
        let small = run(&full, [(.began, 0, 3), (.changed, 0, 4)])
        #expect(small.allSatisfy { $0 == .pass || $0 == .consumed }, "Resting fingers don't touch the volume: \(small)")
        let up = run(&full, [(.changed, 0, 3), (.changed, 0, 24)])
        #expect(up[0] == .consumed, "Still under the threshold at 10 points")
        guard case .volume(let raised) = up[1] else { Issue.record("Past the threshold the volume moves: \(up)"); return }
        #expect(abs(raised - (0.5 + 24 / 240)) < 0.0001, "Only travel past the threshold counts: \(raised)")
        var down = TrackpadGesture(allowsVolume: true)
        guard case .volume(let lowered) = run(&down, [(.began, 0, -2), (.changed, 0, -10), (.changed, 0, -48)]).last else { Issue.record("Down lowers"); return }
        #expect(lowered < 0.5, "Fingers down lower the volume")
        #expect(run(&down, [(nil, 0, -40)], momentum: true) == [.consumed], "The glide after a volume change is swallowed")
        // A sideways drift inside a volume gesture never scrubs.
        var drift = TrackpadGesture(allowsVolume: true)
        let drifted = run(&drift, [(.began, 0, 12), (.changed, 6, 12), (.changed, 20, 0)])
        #expect(!drifted.contains { if case .scrub = $0 { true } else { false } }, "Once vertical, always vertical")
        // A mouse wheel: a notch of volume in full screen, nothing inline.
        var wheel = TrackpadGesture(allowsVolume: true)
        #expect(wheel.handle(phase: nil, momentum: false, precise: false, dx: 0, dy: 1, position: 0, duration: 60, volume: 0.5) == .volume(0.55))
        #expect(page.handle(phase: nil, momentum: false, precise: false, dx: 0, dy: 1, position: 0, duration: 60, volume: 0.5) == .pass)

        // Pinch to fill follows the fingers and settles on the nearer state; a firm pinch in from fitting leaves full screen.
        #expect(PinchFill.live(from: 0, pinch: 0.2) == 0.5 && PinchFill.live(from: 1, pinch: 0.3) == 1)
        #expect(PinchFill.settle(from: 0, pinch: 0.15) == .fill && PinchFill.settle(from: 0, pinch: 0.05) == .fit)
        #expect(PinchFill.settle(from: 1, pinch: -0.15) == .fit && PinchFill.settle(from: 1, pinch: -0.05) == .fill)
        #expect(PinchFill.settle(from: 0, pinch: -0.3) == .leaveFullScreen && PinchFill.settle(from: 0, pinch: -0.1) == .fit)
        #expect(abs(PinchFill.fillScale(of: CGSize(width: 1440, height: 810), in: CGSize(width: 1440, height: 900)) - 1.1111) < 0.001, "16:9 on 16:10 fills at 1.11×")
        #expect(PinchFill.fillScale(of: CGSize(width: 1920, height: 1080), in: CGSize(width: 1920, height: 1080)) == 1)
    }
}
