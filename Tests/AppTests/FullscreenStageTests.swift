import AVFoundation
import Testing
@testable import FeatherTube

/// A 14-inch MacBook Pro's screen, whose top 32 points hold the camera.
@MainActor @Suite struct FullscreenStageTests {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982), housing: CGFloat = 32

    @Test(arguments: [16.0 / 9, 2.35, 1.7]) func aWidePictureStaysInTheMiddle(aspect: Double) {
        #expect(FullscreenStageView.full(aspect: aspect, in: screen, housing: housing) == FullscreenStageView.fit(aspect: aspect, in: screen))
    }

    @Test(arguments: [9.0 / 16, 1, 4.0 / 3, 1.6]) func aTallPictureSitsWhollyBelowTheCamera(aspect: Double) {
        let picture = FullscreenStageView.full(aspect: aspect, in: screen, housing: housing)
        #expect(picture.maxY <= screen.maxY - housing && picture.minY >= 0 && abs(picture.width / picture.height - aspect) < 0.001)
        #expect(FullscreenStageView.full(aspect: aspect, in: screen, housing: 0) == FullscreenStageView.fit(aspect: aspect, in: screen), "no camera, all the height")
    }

    @Test(arguments: [9.0 / 16, 4.0 / 3, 16.0 / 9]) func fillingCoversTheWholeScreen(aspect: Double) {
        let stage = FullscreenStageView(player: AVPlayer())
        stage.frame = screen; stage.aspect = aspect; stage.housing = housing
        stage.layoutSubtreeIfNeeded()
        stage.setFill(1, animated: false)
        let filled = stage.videoLayer.frame
        #expect(filled.insetBy(dx: -0.01, dy: -0.01).contains(screen))
        #expect(abs(filled.midX - screen.midX) < 0.01 && abs(filled.midY - screen.midY) < 0.01)
        stage.setFill(0, animated: false)
        #expect(stage.videoLayer.frame == FullscreenStageView.full(aspect: aspect, in: screen, housing: housing))
    }
}
