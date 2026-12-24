import AppKit
import SwiftUI
import TubeCore

/// The Floating Player's controls: also mute, captions and speed, what went wrong with the way out of it, the notices, and the signs
/// that a picture is on its way. Its stage has the pointer and says when they're up (`FloatingStageView`).
final class FloatingChromeView: CompactChromeView {
    private weak var owner: FloatingPlayer?
    private let captionLift: FloatingCaptionLift
    /// Bottom right, the transport's sound and speed: the speaker mutes (a swipe up or down sets the level), the pill opens the speed menu.
    let muteButton = CompactButton(symbol: "speaker.wave.3.fill", size: MiniPictureMetrics.cornerDisc, glyph: 11, weight: .medium, label: "")
    /// Beside the speaker when the video has captions: a click turns them on or off (C over the player), a right-click picks the language.
    let captionsButton = CompactButton(symbol: "captions.bubble", size: MiniPictureMetrics.cornerDisc, glyph: 11, weight: .medium, label: "")
    let speedButton = CompactPillButton(title: "1×", height: MiniPictureMetrics.cornerDisc, padding: Space.s8, font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                                         fill: .black.withAlphaComponent(0.55), pressedFill: .black.withAlphaComponent(0.7), label: "")
    /// What went wrong, and what just happened (a sponsor skipped, a resume), with Undo: as on the stage.
    private let failureView = CompactFailureView(), notices = CompactNoticeStack()
    private let busyRing = CompactBusyRing(), opening = CompactOpeningPill()
    private var busyDelay: Task<Void, Never>?

    init(owner: FloatingPlayer, captionLift: FloatingCaptionLift) {
        self.owner = owner; self.captionLift = captionLift
        super.init(controls: PlayerControls(model: owner.model, surface: .floating), clock: owner.clock)
        for view in [failureView, notices, opening, busyRing] { addSubview(view, positioned: .below, relativeTo: bar) }
        for button in [captionsButton, muteButton, speedButton] { bar.addSubview(button, positioned: .below, relativeTo: preview) }
        closeButton.action = { [weak owner] in owner?.closeButton() }
        returnButton.action = { [weak owner] in owner?.returnToMain() }
        muteButton.action = { [weak self] in self?.press(\.mute) }
        speedButton.action = { [weak self] in self?.showMenu(self?.controls.speed, from: self?.speedButton) }
        captionsButton.action = { [weak self] in self?.controls.captions?.perform() }
        captionsButton.menuAction = { [weak self] in self?.showMenu(self?.controls.captions, from: self?.captionsButton) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func showMenu(_ control: ControlSpec?, from button: NSView?) {
        if let menu = control?.menu, let button { owner?.showMenu(menu(), from: button) }
    }

    /// Only its controls take the pointer; the stage underneath has the rest.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }

    /// The panel's corners still resize.
    override func scrubs(at point: NSPoint) -> Bool { FloatingGeometry.press(at: point, in: bounds.size, scrubs: scrubs) == .scrub }

    // MARK: Layout

    override var labelsEnd: CGFloat { (captionsButton.isHidden ? muteButton : captionsButton).frame.minX - Space.s8 }

    override func layout() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Speed at the right edge, the speaker beside it, level with the title line; the labels stop short of them.
        let m = MiniPictureMetrics.self, foot = m.titleInset + 2
        speedButton.setFrameOrigin(NSPoint(x: bounds.width - m.titleInset - speedButton.frame.width, y: foot))
        muteButton.setFrameOrigin(NSPoint(x: speedButton.frame.minX - Space.s6 - m.cornerDisc, y: foot))
        captionsButton.setFrameOrigin(NSPoint(x: muteButton.frame.minX - Space.s6 - m.cornerDisc, y: foot))
        titleLabel.isHidden = bounds.height < 150
        super.layout()
        busyRing.setFrameOrigin(NSPoint(x: playButton.frame.midX - CompactBusyRing.size / 2, y: playButton.frame.midY - CompactBusyRing.size / 2))
        failureView.frame = bounds
        layoutNotices()
        CATransaction.commit()
        layoutFailure()
        liftCaptions()
    }

    /// Clear of the corner discs and the title and time while they're up; 8 in otherwise.
    private func layoutFailure() {
        let m = MiniPictureMetrics.self
        failureView.room = shown ? NSEdgeInsets(top: m.cornerInset + m.cornerDisc, left: 0, bottom: labelsTop, right: 0)
                                 : NSEdgeInsets(top: m.cornerInset, left: 0, bottom: m.cornerInset, right: 0)
    }

    /// Top right, 8 in; below the return disc while that's up.
    private func layoutNotices() {
        let m = MiniPictureMetrics.self, top = shown ? m.cornerInset + m.cornerDisc + Space.s8 : m.cornerInset
        notices.frame = CGRect(x: m.cornerInset, y: bounds.height - top - 92, width: max(0, bounds.width - 2 * m.cornerInset), height: 92)
        opening.place(at: NSPoint(x: m.cornerInset, y: bounds.height - top - 24), maxWidth: bounds.width - 2 * m.cornerInset)
    }

    /// Captions stand clear of the title and time while they're up, 8 off the bottom edge without them.
    private func liftCaptions() {
        let bottom = shown ? max(labelsTop, MiniPictureMetrics.titleInset) + 6 : 8
        if captionLift.bottom != bottom { withAnimation(Motion.settle) { captionLift.bottom = bottom } }
    }

    // MARK: What the model says, and up or down

    /// `FloatingPlayer.observePlayback` runs it again.
    override func showPlaybackState() {
        super.showPlaybackState()
        // Failed, the transport goes, as on the stage: there's nothing it could do, and the failure says what can.
        let failure = model.playbackFailure, failed = failure != nil
        failureView.show(failure, url: model.currentURL) { [weak self] in self?.owner?.perform($0) }
        for view in [backButton, playButton, forwardButton, muteButton, speedButton, track] { view.isHidden = failed }
        let mute = controls.mute, captions = controls.captions, speed = controls.speed, rate = speed.value ?? ""
        muteButton.symbol = mute.symbol
        say(mute.words, on: muteButton)
        let hidesCaptions = failed || captions == nil
        if captionsButton.isHidden != hidesCaptions { captionsButton.isHidden = hidesCaptions; needsLayout = true }
        if let captions {
            captionsButton.symbol = captions.symbol
            say(captions.words, on: captionsButton)
        }
        if speedButton.title != rate { speedButton.title = rate; needsLayout = true }
        say(speed.words, on: speedButton)
        speedButton.setAccessibilityValue(rate)
        notices.update(PlayerNotice.current(model))
        let pending = model.loading && model.player.currentItem != nil && model.pendingTitle != model.title ? model.pendingTitle : nil
        if opening.title != pending { opening.title = pending; layoutNotices() }
        setBusy(!failed && model.waitsForPicture)
    }

    /// After 450 ms, as on the stage: an ordinary start or seek is over by then.
    private func setBusy(_ busy: Bool) {
        guard busy else { busyDelay?.cancel(); busyDelay = nil; busyRing.show(false); return }
        guard busyDelay == nil else { return }
        busyDelay = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            self?.busyRing.show(true)
        }
    }

    /// The clock runs only while they're up.
    override func setShown(_ on: Bool) {
        guard on != shown else { return }
        if on { clock.start() } else { clock.stop() }
        super.setShown(on)
        liftCaptions()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduced ? 0 : Motion.fadeSeconds
            context.allowsImplicitAnimation = true
            layoutNotices()
        }
        layoutFailure()
    }
}
