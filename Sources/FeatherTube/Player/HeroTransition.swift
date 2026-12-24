import AppKit
import Observation
import QuartzCore
import SwiftUI

/// The picture moving between a card or the mini player and the watch page. It is one Core Animation layer
/// over the window, so the motion runs in the render server: SwiftUI building the destination page on the
/// main thread can't make it stutter.
@MainActor @Observable
final class HeroAnimator {
    @ObservationIgnored fileprivate weak var host: HeroHostView?
    /// Where a card on the page is now, in window points from the top left, if any of its picture shows.
    @ObservationIgnored var cardFrame: ((String) -> CGRect?)?
    /// A flight is heading for the stage: the stage shows no picture until it lands, or there'd be two of it.
    private(set) var headingForStage = false
    private(set) var canRevealReadyVideo = false
    @ObservationIgnored weak var miniStill: MiniStillView?

    func revealReadyVideo() {
        guard headingForStage, canRevealReadyVideo else { return }
        headingForStage = false
        host?.endFlight()
    }

    /// `contents` is a CGImage or IOSurface; `live`, a preview that plays on over it in flight. Rects are window points from the top left.
    func fly(contents: Any, live: CarriedPreview? = nil, from: CGRect, to: CGRect, fromRadius: CGFloat, toRadius: CGFloat, toStage: Bool = false, revealOnReady: Bool = false, gravity: CALayerContentsGravity = .resizeAspectFill) {
        guard !Motion.reduced, !from.isEmpty, !to.isEmpty, let host else { return }
        canRevealReadyVideo = toStage && revealOnReady
        if headingForStage != toStage { headingForStage = toStage }
        host.fly(contents: contents, live: live, from: from, to: to, fromRadius: fromRadius, toRadius: toRadius, gravity: gravity) { [weak self] in
            if toStage, self?.headingForStage == true { self?.headingForStage = false }
        }
    }
}

/// The frame you left, in the mini player, so the hero lands on the picture it carries and not on the video's thumbnail.
/// A layer set directly: asking SwiftUI would rebuild the mini player in the first frame of every Back.
struct MiniStill: NSViewRepresentable {
    let hero: HeroAnimator
    let videoID: String?
    func makeNSView(context: Context) -> MiniStillView {
        let view = MiniStillView()
        hero.miniStill = view
        return view
    }
    func updateNSView(_ view: MiniStillView, context: Context) {
        hero.miniStill = view
        if view.videoID != videoID { view.videoID = videoID; view.show(nil) }
    }
}

final class MiniStillView: NSView {
    var videoID: String?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.contentsGravity = .resizeAspect; setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    /// Holding a surface pins one decoded frame, so it's only held while the mini player is what's showing.
    func show(_ contents: Any?) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.contents = contents
        layer?.backgroundColor = contents == nil ? nil : NSColor.black.cgColor
        CATransaction.commit()
    }
}

struct HeroHost: NSViewRepresentable {
    let animator: HeroAnimator
    func makeNSView(context: Context) -> HeroHostView {
        let view = HeroHostView()
        animator.host = view
        return view
    }
    func updateNSView(_ view: HeroHostView, context: Context) { animator.host = view }
}

final class HeroHostView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; setAccessibilityElement(false) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The preview the hero is flying with, told when it's no longer on show here.
    private var live: CarriedPreview?

    func endFlight() {
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        live?.flightEnded(); live = nil
    }

    private func local(_ rect: CGRect) -> CGRect {
        // SwiftUI's global space is the window's content, from the top left; this view may not start there.
        guard let content = window?.contentView else { return rect }
        let originInContent = content.convert(bounds.origin, from: self)
        let topInContent = content.isFlipped ? originInContent.y : content.bounds.height - originInContent.y
        return rect.offsetBy(dx: -originInContent.x, dy: -topInContent)
    }

    /// `landed` runs when the flight has reached its place to the eye, well before the spring's numeric end.
    func fly(contents: Any, live: CarriedPreview? = nil, from: CGRect, to: CGRect, fromRadius: CGFloat, toRadius: CGFloat, gravity: CALayerContentsGravity, landed: @escaping @MainActor () -> Void) {
        endFlight()
        let start = local(from), end = local(to)
        let hero = CALayer()
        hero.contents = contents
        hero.contentsGravity = gravity
        hero.masksToBounds = true
        hero.backgroundColor = NSColor.black.cgColor
        hero.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.begin(); CATransaction.setDisableActions(true)
        hero.bounds = CGRect(origin: .zero, size: end.size)
        hero.position = CGPoint(x: end.midX, y: end.midY)
        hero.cornerRadius = toRadius
        layer?.addSublayer(hero)
        let video = live?.videoLayer(gravity == .resizeAspect ? .resizeAspect : .resizeAspectFill)
        if let live, let video {
            self.live = live; live.flightBegan()
            // At its final size from the start, scaled with the hero: a video layer doesn't follow an animated size.
            video.anchorPoint = .zero
            video.frame = CGRect(origin: .zero, size: end.size)
            hero.addSublayer(video)
        }
        CATransaction.commit()

        func spring(_ key: String, _ from: Any, _ to: Any) -> CASpringAnimation {
            let animation = Motion.hero.animation(key)
            animation.fromValue = from; animation.toValue = to
            return animation
        }
        let position = spring("position", NSValue(point: CGPoint(x: start.midX, y: start.midY)), NSValue(point: hero.position))
        let size = spring("bounds.size", NSValue(size: start.size), NSValue(size: end.size))
        let radius = spring("cornerRadius", fromRadius, toRadius)
        hero.add(position, forKey: "position")
        hero.add(size, forKey: "size")
        hero.add(radius, forKey: "radius")
        video?.add(spring("transform.scale.x", start.width / end.width, 1), forKey: "x")
        video?.add(spring("transform.scale.y", start.height / end.height, 1), forKey: "y")
        // Timed in the render server, so a busy first frame on the main thread can't end the flight early.
        // The picture under the layer is live: waiting for the spring's numeric end (about a second) leaves a frozen frame on it.
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak hero, weak self] in
            MainActor.assumeIsolated {
                // Replaced by a newer flight, which now owns the state.
                guard let hero, let self, hero.superlayer === self.layer else { return }
                landed()
                CATransaction.begin()
                CATransaction.setCompletionBlock { [weak hero, weak self] in
                    MainActor.assumeIsolated {
                        guard let self, let hero, hero.superlayer === self.layer else { return }
                        self.endFlight()
                    }
                }
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1; fade.toValue = 0; fade.duration = Motion.layerFade
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                hero.opacity = 0
                hero.add(fade, forKey: "fade")
                CATransaction.commit()
            }
        }
        let flight = CABasicAnimation(keyPath: "zPosition")
        flight.fromValue = 0; flight.toValue = 0; flight.duration = Motion.heroLanding
        hero.add(flight, forKey: "flight")
        CATransaction.commit()
    }
}
