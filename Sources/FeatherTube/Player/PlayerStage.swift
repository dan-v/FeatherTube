import AppKit
import Observation
import SwiftUI
import TubeCore

struct PlayerBezelEvent: Equatable {
    enum Edge { case leading, center, trailing }
    let id = UUID()
    let symbol: String
    let text: String?
    let edge: Edge
}

/// The picture and everything over it. Reads playback state, so it's the part that changes during a video.
struct PlayerStage: View {
    let height: CGFloat
    let availableWidth: CGFloat
    @Environment(AppModel.self) private var app
    @State private var controls = ControlsAutoHide()

    var body: some View {
        let app = app, playback = app.playback
        // Beside a tall picture: the black of the frame it sits in, which the rounded stage reads as.
        let pictureWidth = min(availableWidth, height * playback.videoAspectRatio)
        ZStack {
            Color.black
            if playback.hasSelection { StagePicture() }
            // The card's picture stays until the video's first frame replaces it (the hero lands on this).
            // Listening: it stays, since no frame is coming.
            StageThumbnail(wanted: (!playback.hasFirstFrame && !playback.frameHeld && playback.carried == nil) || playback.audioOnlyInstalled)
            StageLandingCover()
            VideoOverlays(model: playback, back: { (app.navigator.backTitle, app.goBack) }, spinnerInSight: { app.expandedPlayer && playback.playerWindowVisible },
                          wideEndScreen: availableWidth >= 640,
                          // Inside the picture's own corners, even with bars beside it.
                          corners: EdgeInsets(top: Space.s16, leading: Space.s16, bottom: 0, trailing: Space.s16 + max(0, availableWidth - pictureWidth) / 2),
                          hudTop: Space.s16) {
                StageCaptions(controls: controls, height: height, availableWidth: availableWidth)
            } transport: {
                // Nothing it could do while failed: the failure says what can.
                if playback.hasSelection && playback.playbackFailure == nil {
                    // No narrower than the controls' compact row needs, beside a tall picture.
                    StageTransport(controls: controls, width: min(availableWidth, max(pictureWidth, 520)))
                }
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active: controls.poke()
            case .ended: controls.pointerLeft()
            }
        }
        .onAppear {
            playback.videoInteraction = { [controls] in controls.poke() }
            #if DEBUG || DEV_HARNESS
            // `controls [hide|hold]`: the floating controls up (for a pointer's rest), gone, or held up as under the pointer.
            // In full screen they're the full-screen window's.
            DevHarness.commands["controls"] = { [controls] args in
                if let fullScreen = DevHarness.fullScreenControls { return fullScreen(args) }
                controls.pointerOnControls = args.first == "hold"
                if args.first == "hide" { controls.pointerLeft() } else { controls.poke() }
                return "ok"
            }
            #endif
        }
        .onChange(of: playback.wantsToPlay, initial: true) { _, playing in controls.holdsOpen = !playing; controls.poke() }
        .modifier(PokesControlsOnReturn(controls: controls))
        .onChange(of: playback.selectionID) { _, _ in controls.poke() }
        .onChange(of: playback.fullScreenMode) { _, _ in controls.poke() }
    }
}

// Whether the page is showing changes on every Back and return, so what depends on it is in these small views: the stage
// reads playback state and rebuilding it, with the transport inside, was a large part of the first frame of each.

extension AppModel {
    /// The picture isn't in the stage yet: it's still in flight, or on the fullscreen window. What floats over it waits.
    fileprivate var picturePassing: Bool { playback.surfaces.fullScreenStageUp || hero.headingForStage }
    /// Whether the floating controls are up: always while paused or with VoiceOver, otherwise until the pointer rests.
    fileprivate func controlsShowing(_ controls: ControlsAutoHide, voiceOverEnabled: Bool) -> Bool {
        expandedPlayer && !picturePassing && (controls.visible || voiceOverEnabled || playback.keyboardControlsActive)
    }
}

private struct StagePicture: View {
    @Environment(AppModel.self) private var app
    var body: some View { NativePlayer(model: app.playback, visible: app.expandedPlayer, carried: app.playback.carried, app: app) }
}

/// The card's picture over the stage. Follows `wanted` from a state of its own with an explicit animation: as a condition in the
/// stage under `.animation(value:)` it left in one frame going from audio only back to video (cause not pinned down), a cut.
private struct StageThumbnail: View {
    let wanted: Bool
    @Environment(AppModel.self) private var app
    @State private var shown = false
    var body: some View {
        let playback = app.playback
        ZStack {
            if shown, let video = playback.currentVideo, playback.playbackFailure == nil {
                Thumbnail(videoID: video.id, url: video.thumbnailURL)
                    .aspectRatio(16 / 9, contentMode: .fit).allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .onChange(of: wanted, initial: true) { _, wanted in withAnimation(Motion.fade) { shown = wanted } }
    }
}

/// While the hero flies in, the page around the stage fades up but the stage stays empty, so the picture isn't there twice.
private struct StageLandingCover: View {
    @Environment(AppModel.self) private var app
    private var motionSample: UUID? {
        guard StartupProbe.isOn, app.expandedPlayer, !app.picturePassing,
              app.playback.readyForStageHandoff else { return nil }
        return app.playback.selectionID
    }

    var body: some View {
        let ready = app.hero.headingForStage && app.hero.canRevealReadyVideo && app.expandedPlayer && app.playback.readyForStageHandoff
        Color.clear
        .background { if app.hero.headingForStage { TubeStyle.canvas } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: motionSample) {
            guard motionSample != nil else { return }
            await app.playback.sampleInlineStartupMotion {
                app.expandedPlayer && !app.picturePassing && app.playback.readyForStageHandoff
            }
        }
        .onChange(of: ready, initial: true) { _, ready in
            if ready { app.hero.revealReadyVideo() }
        }
    }
}

private struct StageCaptions: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// Switch Control, like VoiceOver, needs the controls to stay: hidden, they left the accessibility tree too.
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    private var voiceOverEnabled: Bool { voiceOver || switchControl }
    let controls: ControlsAutoHide
    let height: CGFloat
    let availableWidth: CGFloat
    @Environment(AppModel.self) private var app
    var body: some View {
        let playback = app.playback, showing = app.controlsShowing(controls, voiceOverEnabled: voiceOverEnabled)
        CaptionOverlay(captions: playback.captions, height: app.expandedPlayer ? height : 0)
            // Within the picture, not across pillarbox bars on 4:3 or vertical video.
            .frame(maxWidth: max(200, min(availableWidth, height * playback.videoAspectRatio) * 0.9))
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, showing ? 112 : 18)
            .padding(.horizontal, 40)
            .opacity(app.picturePassing ? 0 : 1)
            // Slides clear of the controls as they come and back down as they go, on the same settle as other moves.
            .animation(Motion.settle, value: showing)
            .animation(Motion.fade, value: app.picturePassing)
    }
}

private struct StageTransport: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// Switch Control, like VoiceOver, needs the controls to stay: hidden, they left the accessibility tree too.
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    private var voiceOverEnabled: Bool { voiceOver || switchControl }
    let controls: ControlsAutoHide
    /// The picture's width: the controls belong to it, not to bars beside it.
    let width: CGFloat
    @Environment(AppModel.self) private var app
    var body: some View {
        let showing = app.controlsShowing(controls, voiceOverEnabled: voiceOverEnabled)
        StageTransportBar(controls: controls, shown: showing, width: width)
            .opacity(showing ? 1 : 0).allowsHitTesting(showing).accessibilityHidden(!showing)
            // Leaving the page it goes at once, under the hero that starts right over it: fading it redrew its menu labels on the
            // main thread every frame, about 5 ms each, when the page's own fade and the hero were all anyone could see.
            .animation(app.expandedPlayer ? Motion.fade : nil, value: showing)
    }
}

private struct StageTransportBar: View {
    let controls: ControlsAutoHide
    @State private var visibility = TransportVisibility()
    let shown: Bool
    let width: CGFloat
    @Environment(AppModel.self) private var app
    /// Eased rather than linear, so the shade has no visible top edge over a bright picture.
    private static let scrim = LinearGradient(stops: [
        .init(color: .black.opacity(0), location: 0), .init(color: .black.opacity(0.12), location: 0.35),
        .init(color: .black.opacity(0.38), location: 0.65), .init(color: .black.opacity(0.72), location: 1)
    ], startPoint: .top, endPoint: .bottom)

    var body: some View {
        TransportControls(model: app.playback, visibility: visibility)
            .frame(maxWidth: width)
            .onHover { controls.pointerOnControls = $0 }
            .frame(maxWidth: .infinity)
            .background(alignment: .bottom) { Self.scrim.frame(height: 150).allowsHitTesting(false) }
            .onChange(of: shown, initial: true) { _, shown in visibility.shown = shown }
    }
}

private struct PokesControlsOnReturn: ViewModifier {
    let controls: ControlsAutoHide
    @Environment(AppModel.self) private var app
    func body(content: Content) -> some View {
        content.onChange(of: app.expandedPlayer) { _, shown in if shown { controls.poke() } }
    }
}
