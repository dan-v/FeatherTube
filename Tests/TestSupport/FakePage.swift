import AVFoundation
@testable import FeatherTube

/// The watch page's view, with no layer: what its layer would hold at each change, and what else it was told.
@MainActor final class FakePage: VideoSurfaceHost {
    private let surfaces: PlayerSurfaces
    private(set) var layers: [PlayerSurfaces.PageLayer] = [], toggles = 0
    init(_ surfaces: PlayerSurfaces) { self.surfaces = surfaces; surfaces.host = self }
    func syncLayer() { layers.append(surfaces.pageLayer) }
    func holdFrame() -> Bool { false }
    func releaseFrame() {}
    func displayedBuffer() -> CVReadOnlyPixelBuffer? { nil }
    func framePixels() -> CVReadOnlyPixelBuffer? { nil }
    func currentStill() -> IOSurface? { nil }
    func toggleFullScreen() { toggles += 1; surfaces.fullScreen.toggle() }
}
