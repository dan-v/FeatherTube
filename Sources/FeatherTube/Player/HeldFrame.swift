import AVFoundation
import QuartzCore

/// A still of the picture a player layer is showing, on top of it, so swapping the stream underneath never flashes
/// black. A sublayer, so it follows the video layer's size and fullscreen zoom. The frame is only readable while paused.
@MainActor
final class HeldFrame {
    private let still = CALayer()
    let surface: IOSurface

    init?(over videoLayer: AVPlayerLayer) {
        guard let surface = videoLayer.displayedSurface else { return nil }
        self.surface = surface
        CATransaction.begin(); CATransaction.setDisableActions(true)
        still.contents = surface
        still.contentsGravity = .resizeAspect
        // An HDR frame keeps its brightness.
        still.preferredDynamicRange = .high
        still.frame = videoLayer.bounds
        still.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        videoLayer.addSublayer(still)
        CATransaction.commit()
    }

    func release() {
        guard still.superlayer != nil, still.animation(forKey: "release") == nil else { return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [still] in still.removeFromSuperlayer(); still.contents = nil }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 0; fade.duration = Motion.layerFade
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        still.opacity = 0
        still.add(fade, forKey: "release")
        CATransaction.commit()
    }
}
