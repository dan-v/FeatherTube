import AppKit
import AVFoundation
import CoreImage
import Observation
import SwiftUI

/// Ambient mode: the picture's own colours, soft and dim, spilling past the stage into the gutters. Off in Low Power Mode and under
/// Reduce Transparency. A view of its own, because what it follows (leaving and coming back, pausing, the window going out of sight)
/// shouldn't have the page built again.
struct AmbientGlow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage(AmbientSampler.settingKey) private var enabled = true
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var sampler = AmbientSampler()

    private enum Light { case off, still, changing }
    /// Only while the picture is here: in the Floating Player or full screen nothing would show it. It changes only while the picture does
    /// and someone can see it: paused or out of sight, the sampler rests and the glow stays.
    private var light: Light {
        let playback = app.playback
        guard enabled, !lowPower, !reduceTransparency, app.expandedPlayer,
              playback.hasFirstFrame, !playback.audioOnlyInstalled, !playback.fullScreenMode else { return .off }
        return playback.wantsToPlay && playback.playerWindowVisible && !app.stageScrolledAway ? .changing : .still
    }

    var body: some View {
        let light = light
        ZStack { if light != .off { AmbientGlowView(sampler: sampler) } }
            .onChange(of: light, initial: true) { _, light in
                switch light {
                case .off: sampler.detach()
                case .still: sampler.suspend()
                case .changing: sampler.attach(app.playback.player) { [surfaces = app.playback.surfaces] in surfaces.host?.displayedBuffer() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
    }
}

/// The colours: one 16×9 frame every 2 s, scaled by the media engine on the way out, is all it reads.
@MainActor @Observable
final class AmbientSampler {
    static let settingKey = "ambientMode"
    private(set) var image: CGImage?
    private(set) var revision = 0
    @ObservationIgnored private weak var player: AVPlayer?
    @ObservationIgnored private var output: AVPlayerItemVideoOutput?
    @ObservationIgnored private weak var outputItem: AVPlayerItem?
    @ObservationIgnored private var timer: Timer?
    /// One for every sampler, made on the first sample: the watch page (and with it a sampler) is made at launch and again
    /// on every rebuild, and each made its own GPU context that most never used.
    private static let context = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: false])
    private var context: CIContext { Self.context }

    /// The frame the stage's own layer is showing. Read every 2 s, it costs nothing between samples; a video output on the
    /// item (the fallback, when the layer can't say) has every decoded frame converted for it, 24 to 60 a second.
    @ObservationIgnored private var displayed: (() -> CVReadOnlyPixelBuffer?)?

    func attach(_ player: AVPlayer, displayed: @escaping () -> CVReadOnlyPixelBuffer?) {
        self.displayed = displayed
        guard self.player !== player || timer == nil else { return }
        detach()
        self.player = player
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sample()
    }

    func detach() {
        suspend()
        image = nil
    }

    /// Paused, or the window out of sight: no timer and no copy of each frame, and the glow stays as it is. `attach` resumes.
    func suspend() {
        timer?.invalidate(); timer = nil
        if let output, let outputItem { outputItem.remove(output) }
        output = nil; outputItem = nil; player = nil
    }

    private func sample() {
        guard let player else { detach(); return }
        guard let item = player.currentItem else { return }
        // A paused picture doesn't change; keep what's there.
        if player.rate == 0, image != nil { return }
        if let buffer = displayed?() {
            if let output, let outputItem { outputItem.remove(output) }
            output = nil; outputItem = nil
            if let small = Self.reduced(buffer.picture) { show(small) }
            return
        }
        if outputItem !== item {
            if let output, let outputItem { outputItem.remove(output) }
            let fresh = AVPlayerItemVideoOutput(pixelBufferAttributes: .init(pixelFormatTypes: [.init(rawValue: kCVPixelFormatType_32BGRA)],
                                                                             size: .init(width: 16, height: 9)))
            item.add(fresh)
            output = fresh; outputItem = item
            return   // a new output has nothing until the next frame is decoded
        }
        guard let output else { return }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.pixelBufferAndDisplayTime(forItemTime: time).pixelBuffer else { return }
        show(buffer.picture)
    }

    /// A frame of any size as 16×9, halved step by step (each a 2×2 average) so every cell is its part of the picture's
    /// colour; one jump would read a few pixels, and the glow would flicker with whatever they happened to be.
    static func reduced(_ picture: CIImage) -> CIImage? {
        guard picture.extent.width >= 16, picture.extent.height >= 9 else { return nil }
        var small = picture.transformed(by: CGAffineTransform(translationX: -picture.extent.minX, y: -picture.extent.minY)).samplingLinear()
        while small.extent.width > 32 {
            small = small.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5)).samplingLinear()
        }
        return small.transformed(by: CGAffineTransform(scaleX: 16 / small.extent.width, y: 9 / small.extent.height))
    }

    /// Soften and enlarge the 16×9 frame here, once, so the layer only ever stretches an already smooth image.
    private func show(_ picture: CIImage) {
        let picture = picture.cropped(to: CGRect(x: 0, y: 0, width: 16, height: 9))
        let soft = picture.clampedToExtent().applyingGaussianBlur(sigma: 1.6).cropped(to: picture.extent)
            .transformed(by: CGAffineTransform(scaleX: 4, y: 4))
        guard let cg = context.createCGImage(soft, from: soft.extent.integral) else { return }
        image = cg
        revision &+= 1
    }
}

/// Drawn behind the video stage, larger than it; the stage stays opaque black on top. A plain layer with a render-server
/// crossfade: nothing redraws between samples, and a change costs one composite.
struct AmbientGlowView: NSViewRepresentable {
    let sampler: AmbientSampler

    func makeNSView(context: Context) -> GlowView { GlowView() }

    func updateNSView(_ view: GlowView, context: Context) {
        view.show(sampler.image, revision: sampler.revision)
    }

    final class GlowView: NSView {
        private let picture = CALayer()
        private var shown = -1
        private let feather = CALayer()
        private var featherSize = CGSize.zero
        private static let maskContext = CIContext(options: [.cacheIntermediates: false])

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            picture.contentsGravity = .resize
            picture.magnificationFilter = .linear
            picture.minificationFilter = .linear
            picture.opacity = 0
            // Visible only where it spills past the stage, so the mask is solid inside and feathers out over the last
            // stretch of each edge (a radial falloff would fade exactly the part that shows). Rendered once per size.
            picture.mask = feather
            layer?.addSublayer(picture)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            picture.frame = bounds
            feather.frame = picture.bounds
            if bounds.size != featherSize, bounds.width > 80, bounds.height > 80 {
                featherSize = bounds.size
                feather.contents = Self.featherMask(bounds.size, edge: 36)
            }
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            shown = -1
            // Paused, nothing samples again to set it: the glow takes the new appearance's strength now.
            if picture.contents != nil { picture.opacity = Self.strength(dark: isDark) }
        }

        private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
        /// Stronger in Dark, where it reads as light spilling; softer in Light, where it reads as tint.
        private static func strength(dark: Bool) -> Float { dark ? 0.5 : 0.3 }

        /// White inside, clear at the border, blurred so the step is a ramp about `edge` points wide. Built at quarter
        /// size: the layer stretches it, and a mask needs no detail.
        private static func featherMask(_ size: CGSize, edge: CGFloat) -> CGImage? {
            let scale: CGFloat = 0.25
            let extent = CGRect(x: 0, y: 0, width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
            let inset = edge * scale
            let solid = CIImage(color: .white).cropped(to: extent.insetBy(dx: inset, dy: inset))
            let soft = solid.applyingGaussianBlur(sigma: Double(inset) / 2).cropped(to: extent)
            return maskContext.createCGImage(soft, from: extent)
        }

        func show(_ image: CGImage?, revision: Int) {
            guard image == nil ? picture.contents != nil : revision != shown else { return }
            shown = revision
            let target: Float = image == nil ? 0 : Self.strength(dark: isDark)
            let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if animate {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = Motion.breatheSeconds
                picture.add(fade, forKey: "contents")
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(animate ? 0.8 : 0)
            picture.contents = image
            picture.opacity = target
            CATransaction.commit()
        }
    }
}
