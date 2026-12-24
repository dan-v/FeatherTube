import Foundation

/// What a two-finger scroll over the picture means, decided once per gesture from its first clear movement.
///
/// - Sideways scrubs: the target moves about 0.15 s per point (more on long videos, so a trackpad's width covers a few
///   minutes), and the seek happens once, on lifting.
/// - Up and down change the volume, but only where nothing else scrolls (full screen, the Floating Player), and only after
///   the fingers have travelled `volumeIntent` points mostly vertically: resting fingers and a sideways drift never touch it.
///   Inline, up and down always go to the watch page, which scrolls under the pointer.
/// - Diagonal movement, a mouse wheel's sideways tilt, and the glide after lifting do nothing here. The glide after a scrub or a
///   volume change is swallowed, so it can't scroll the page or keep moving the level.
///
/// Deltas are in the fingers' own direction: `dx` positive to the right, `dy` positive upward, whatever the scrolling
/// direction setting.
public struct TrackpadGesture: Sendable {
    public enum Phase: Sendable { case began, changed, ended, cancelled }
    enum Axis: Sendable, Equatable { case scrub, volume, other }
    public enum Output: Sendable, Equatable {
        /// Not ours: hand the event on (to the page).
        case pass
        /// Ours, nothing to show (a gesture still deciding, or its glide).
        case consumed
        /// The scrub's target so far, and where it started.
        case scrub(target: Double, from: Double)
        /// Lifted: seek here.
        case commit(Double)
        /// The scrub was cancelled: show the playhead again.
        case cancel
        /// The new volume, 0...1.
        case volume(Float)
    }

    /// Points of mostly vertical travel before the volume moves.
    static let volumeIntent = 10.0
    /// Volume per point of vertical travel: about a trackpad's height from silent to full.
    static let volumePerPoint: Float = 1 / 240
    /// One notch of a mouse wheel, where volume is allowed.
    static let volumePerNotch: Float = 0.05

    public var allowsVolume: Bool
    private(set) var axis: Axis?
    private var start = 0.0, target = 0.0, travelled = 0.0, pendingX = 0.0, pendingY = 0.0

    public init(allowsVolume: Bool) { self.allowsVolume = allowsVolume }

    public static func secondsPerPoint(duration: Double) -> Double { max(0.15, duration / 4000) }

    /// One scroll event. `precise` is false for a mouse wheel; `momentum` for the glide after lifting.
    public mutating func handle(phase: Phase?, momentum: Bool, precise: Bool, dx: Double, dy: Double,
                                position: Double, duration: Double, volume: Float) -> Output {
        if momentum { return axis == .scrub || axis == .volume ? .consumed : .pass }
        guard precise else {
            // A wheel notch: volume where it's allowed, nothing else. Never a scrub (a wheel can't say when it's done).
            guard allowsVolume, abs(dy) > abs(dx), dy != 0 else { return .pass }
            axis = nil
            return .volume(Self.clamp(volume + (dy > 0 ? Self.volumePerNotch : -Self.volumePerNotch)))
        }
        // A phaseless precise event (an old mouse's) can't say when it's done, so it's never a scrub or a volume change.
        guard let phase else { return .pass }
        if phase == .began { axis = nil; pendingX = 0; pendingY = 0; travelled = 0 }
        if axis == nil {
            guard phase == .began || phase == .changed else { return .pass }
            pendingX += dx; pendingY += dy
            let x = abs(pendingX), y = abs(pendingY)
            guard x + y > 2 else { return .pass }
            if x > y * 1.5 {
                axis = .scrub
                start = position.isFinite ? min(max(0, position), max(0, duration)) : 0
                target = start
                return scrub(dx: pendingX, phase: phase, duration: duration)
            }
            if y > x * 2, allowsVolume {
                axis = .volume
                travelled = 0
                return changeVolume(dy: pendingY, phase: phase, volume: volume)
            }
            axis = .other
            return .pass
        }
        switch axis {
        case .scrub: return scrub(dx: dx, phase: phase, duration: duration)
        case .volume: return changeVolume(dy: dy, phase: phase, volume: volume)
        default: return .pass
        }
    }

    private mutating func scrub(dx: Double, phase: Phase, duration: Double) -> Output {
        // No length to move along: the video changed under the fingers, whose end still takes down what they were showing.
        guard duration > 0, duration.isFinite else { return phase == .ended || phase == .cancelled ? .cancel : .consumed }
        target = min(duration, max(0, target + dx * Self.secondsPerPoint(duration: duration)))
        switch phase {
        case .ended: return .commit(target)   // `axis` stays set until the next gesture, so its glide is swallowed
        case .cancelled: return .cancel
        default: return .scrub(target: target, from: start)
        }
    }

    private mutating func changeVolume(dy: Double, phase: Phase, volume: Float) -> Output {
        let before = travelled
        travelled += abs(dy)
        if phase == .ended || phase == .cancelled { return .consumed }
        // Only the travel past the intent threshold counts, so the level never jumps when it engages.
        let counted = max(0, travelled - max(before, Self.volumeIntent))
        guard counted > 0 else { return .consumed }
        return .volume(Self.clamp(volume + Float(counted) * Self.volumePerPoint * (dy >= 0 ? 1 : -1)))
    }

    private static func clamp(_ value: Float) -> Float { min(1, max(0, value)) }
}

/// Pinching the full-screen picture between fitting the screen and filling it, following the fingers.
public enum PinchFill {
    /// How far a pinch has to travel, in summed magnification, to settle on the other state.
    static let decisive = 0.12
    /// Leaving full screen with a pinch in from a picture that already fits takes a firmer pinch.
    public static let leave = 0.25

    /// The fill amount (0 fit, 1 fill) while pinching, from where it started and the magnification so far.
    public static func live(from start: Double, pinch: Double) -> Double { min(1, max(0, start + pinch * 2.5)) }

    public enum Outcome: Sendable, Equatable { case fit, fill, leaveFullScreen }

    /// Where a pinch settles when the fingers lift.
    public static func settle(from start: Double, pinch: Double) -> Outcome {
        if start < 0.5 {
            if pinch > decisive { return .fill }
            return pinch < -leave ? .leaveFullScreen : .fit
        }
        return pinch < -decisive ? .fit : .fill
    }

    /// The scale that makes a picture this size cover `screen`, 1 when it already does.
    public static func fillScale(of picture: CGSize, in screen: CGSize) -> CGFloat {
        guard picture.width > 0, picture.height > 0, screen.width > 0, screen.height > 0 else { return 1 }
        return max(screen.width / picture.width, screen.height / picture.height)
    }
}
