import AVFoundation

/// A video layer that lets go of a player left paused, with a still of its picture in its place. The decoder keeps every frame it
/// had ready for as long as a layer might want them, about 230 MB for a 4K video, and gives them back as the last layer goes. The
/// item stays as it is, so coming back is one decode (about 30 ms, under the still) and no request.
@MainActor final class PictureRest {
    private var still: HeldFrame?
    private var ready: NSKeyValueObservation?

    /// Lets go of the player. Not with nothing to put in its place: then the layer keeps it.
    func begin(_ layer: AVPlayerLayer) {
        guard layer.player != nil, let frame = HeldFrame(over: layer) else { return }
        ready = nil; still?.release(); still = frame
        layer.player = nil
    }

    /// Takes the player back; the still goes once it shows a frame.
    func end(_ layer: AVPlayerLayer, _ player: AVPlayer) {
        if layer.player !== player { layer.player = player }
        guard still != nil, ready == nil else { return }
        ready = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor in self?.drop() }
        }
    }

    /// Another video, or a switch's own still over it: this one goes.
    func drop() { ready = nil; still?.release(); still = nil }

    /// What the layer shows while it rests.
    var surface: IOSurface? { still?.surface }
}
