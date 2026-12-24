import AppKit
@preconcurrency import MediaPlayer
import Testing
@testable import FeatherTube

@Suite struct NowPlayingTests {
    /// As the system does it: this ended the app the first time a video's picture had loaded.
    @Test func theSystemCanAskForThePictureOffTheMainThread() async {
        nonisolated(unsafe) let artwork = NowPlaying.artwork(NSImage(size: NSSize(width: 480, height: 360)))
        let size = await withCheckedContinuation { answer in
            DispatchQueue.global().async { answer.resume(returning: artwork.image(at: CGSize(width: 100, height: 100))?.size) }
        }
        #expect(size == NSSize(width: 480, height: 360))
    }
}
