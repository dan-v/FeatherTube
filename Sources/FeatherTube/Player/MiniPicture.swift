import AVFoundation
import AppKit
import SwiftUI
import TubeCore

/// The one small video surface in the window: what's playing while you browse, and the video in the corner once the watch
/// page's stage has scrolled away. Always in the same place, bottom right of the detail column, so going Back from a scrolled
/// watch page leaves it where it was. Its chrome is the Floating Player's (`CompactChromeView`), at these metrics in both.
enum MiniPictureMetrics {
    static let width: CGFloat = 320
    /// Close and return.
    static let cornerDisc: CGFloat = 26, cornerInset: CGFloat = 8
    /// −10, play, +10.
    static let skipDisc: CGFloat = 30, playDisc: CGFloat = 36, trioSpacing: CGFloat = 12
    static let scrimHeight: CGFloat = 96
    static let titleInset: CGFloat = 12
    /// The progress line at rest; up, it's the transport's track, 4 pt and 6 under the pointer.
    static let progress: CGFloat = 2
    static let returnSymbol = "arrow.up.left.and.arrow.down.right"

    static func height(aspect: CGFloat) -> CGFloat { (width / max(0.5, min(3, aspect))).rounded() }

    /// Its frame in window points (from the top left), for a detail column at `detail`.
    static func frame(in detail: CGRect, aspect: CGFloat, trailingInset: CGFloat = 0) -> CGRect {
        guard !detail.isEmpty else { return .zero }
        let height = height(aspect: aspect)
        return CGRect(x: detail.maxX - Space.float - trailingInset - width, y: detail.maxY - Space.float - height, width: width, height: height)
    }
}

/// Mounted for as long as a video is open and only faded and scaled in and out, so each Back doesn't build it.
struct MiniPictureLayer: View {
    @Environment(AppModel.self) private var app

    private var shown: Bool {
        let playback = app.playback
        guard playback.hasSelection, !playback.floatingPlayerOpen else { return false }
        if !app.expandedPlayer { return true }
        return app.stageScrolledAway && !playback.audioOnlyInstalled
    }

    var body: some View {
        let shown = shown
        MiniPicture(shown: shown)
            .padding(.trailing, Space.float).padding(.bottom, Space.float)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            // Opacity only: a scale-in as well cost about 6 ms of the first frame after Back (backbench), and on Back the
            // hero flight already carries the picture into this place.
            .opacity(shown ? 1 : 0)
            // Going back to the player, the hero lifts the picture out of here, so this goes at once rather than fading under it
            // (the fade redrew it on the main thread through the Show).
            .animation(app.hero.headingForStage ? nil : Motion.snappy, value: shown)
            // Hidden, it mustn't be reachable by Tab or VoiceOver either.
            .allowsHitTesting(shown).accessibilityHidden(!shown).disabled(!shown)
    }
}

private struct MiniPicture: View {
    let shown: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        let playback = app.playback
        let height = MiniPictureMetrics.height(aspect: playback.videoAspectRatio)
        let shape = Radius.shape(Radius.card)
        ZStack {
            // For VoiceOver and the keyboard; a pointer's click on the picture is the chrome's, which goes the same way.
            Button(action: app.returnToPlayer) { MiniPictureContent(shown: shown) }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to the video")
            MiniChromeLayer(app: app, shown: shown)
        }
        .frame(width: MiniPictureMetrics.width, height: height)
        .clipShape(shape)
        // Drawn on a picture: white on dark in either appearance. The elevation outside it follows the window.
        .environment(\.colorScheme, .dark)
        .elevation(.float, in: shape, opaque: true)
    }
}

extension AppModel {
    /// The mini picture's way back: to the top of the watch page if it's open under it, otherwise to the watch page.
    func returnToPlayer() {
        if expandedPlayer { watchTopRequest &+= 1 } else { showPlayer() }
    }
}

/// The compact chrome over the mini picture (`CompactChromeStyle.mini`), as the Floating Player has it. Built the first time the
/// picture shows, a turn after, so mounting the mini picture with each video costs an empty view and a Back's first frame
/// doesn't pay for building it; on screen only while the picture is.
private struct MiniChromeLayer: NSViewRepresentable {
    let app: AppModel
    let shown: Bool
    func makeNSView(context: Context) -> MiniChromeSlot { MiniChromeSlot(app: app) }
    func updateNSView(_ slot: MiniChromeSlot, context: Context) { slot.setShown(shown) }
    static func dismantleNSView(_ slot: MiniChromeSlot, coordinator: ()) { slot.dismantle() }
}

final class MiniChromeSlot: NSView, CompactChromeHost {
    private weak var app: AppModel?
    private(set) var chrome: CompactChromeView?
    private var shown = false

    init(app: AppModel) {
        self.app = app
        super.init(frame: NSRect(x: 0, y: 0, width: MiniPictureMetrics.width, height: 180))
        wantsLayer = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setShown(_ shown: Bool) {
        guard shown != self.shown else { return }
        self.shown = shown
        if let chrome { chrome.setOnScreen(shown); return }
        guard shown else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.shown, self.chrome == nil, let app = self.app else { return }
            let chrome = CompactChromeView(model: app.playback, style: .mini)
            chrome.host = self
            // Steps as −10 and +10 do, a sponsor segment behind included.
            chrome.voiceOverStep = { [weak app] direction in app?.playback.skip(by: direction * 10) }
            chrome.frame = self.bounds
            chrome.autoresizingMask = [.width, .height]
            self.addSubview(chrome)
            self.chrome = chrome
            chrome.setOnScreen(true)
        }
    }

    func dismantle() {
        setShown(false)
    }

    /// Nothing while hidden; on screen, whatever the chrome takes (every press on the picture).
    override func hitTest(_ point: NSPoint) -> NSView? { shown ? super.hitTest(point) : nil }
    override func accessibilityChildren() -> [Any]? { shown ? super.accessibilityChildren() : [] }

    var interacting: Bool { false }
    func close() { app?.playback.stop() }
    func returnToPlayer() { app?.returnToPlayer() }
    /// The disc on a failed video goes to the watch page, where the failure says what can be done.
    func showFailure() { app?.showPlayer() }
}

/// The picture: the video's thumbnail, the frame you left (`MiniStill`), and the live video over both while it plays.
private struct MiniPictureContent: View {
    let shown: Bool
    @Environment(AppModel.self) private var app
    /// Played in the mini picture since it was shown (see `live`).
    @State private var playedHere = false
    var body: some View {
        let playback = app.playback
        // Paused after Back, the still is that very frame; a live layer is only worth attaching while there's motion to show.
        let live = shown && !playback.audioOnlyInstalled && (app.expandedPlayer || playback.wantsToPlay || playedHere)
        ZStack {
            Color.black
            if let video = playback.currentVideo {
                Thumbnail(videoID: video.id, url: video.thumbnailURL, pixels: 640).aspectRatio(16 / 9, contentMode: .fit)
            }
            MiniStill(hero: app.hero, videoID: playback.currentVideo?.id)
            MiniVideoLayer(player: playback.player, attached: live, rests: playback.pictureRests, selection: playback.selectionID)
        }
        .contentShape(Rectangle())
        // Once it has played here, the layer stays while paused: it holds the paused frame (and draws a paused seek's), where
        // the still would be the frame from when you left the watch page. A paused layer decodes nothing.
        .onChange(of: playback.wantsToPlay, initial: true) { _, playing in if playing && shown { playedHere = true } }
        .onChange(of: shown, initial: true) { _, now in playedHere = now && playback.wantsToPlay }
        .onChange(of: playback.currentVideo?.id) { _, _ in playedHere = playback.wantsToPlay && shown }
    }
}

/// A second layer on the same player, so it costs a composite, not a second decode. Attached only while wanted, and a turn
/// after it's asked for, so a Back's first frame doesn't pay for it.
private struct MiniVideoLayer: NSViewRepresentable {
    let player: AVPlayer
    let attached: Bool
    let rests: Bool, selection: UUID
    func makeNSView(context: Context) -> LayerView { LayerView() }
    func updateNSView(_ view: LayerView, context: Context) { view.want(attached ? player : nil, rests: rests, selection: selection) }
    static func dismantleNSView(_ view: LayerView, coordinator: ()) { view.video.player = nil }

    final class LayerView: NSView {
        let video = AVPlayerLayer()
        private var wanted: AVPlayer?
        private let rest = PictureRest()
        private var rests = false, selection: UUID?
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            video.videoGravity = .resizeAspect
            layer?.addSublayer(video)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { nil }
        func want(_ player: AVPlayer?, rests: Bool, selection: UUID) {
            if selection != self.selection { self.selection = selection; rest.drop() }   // the still was another video's
            guard player !== wanted || rests != self.rests else { return }
            wanted = player; self.rests = rests
            DispatchQueue.main.async { [weak self] in
                guard let self, self.wanted === player, self.rests == rests else { return }
                if let player { if rests { self.rest.begin(self.video) } else { self.rest.end(self.video, player) } }
                else { self.rest.drop(); self.video.player = nil }
            }
        }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            video.frame = bounds
            CATransaction.commit()
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
