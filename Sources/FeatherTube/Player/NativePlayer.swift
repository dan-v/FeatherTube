import SwiftUI
import AVKit

/// The inline surface's native video layer, with its window, focus, keys and fullscreen hand-off.
struct NativePlayer: NSViewRepresentable {
    let model: PlayerModel
    let visible: Bool
    let carried: CarriedPreview?
    /// For full screen's end screen.
    let app: AppModel

    func makeNSView(context: Context) -> PlayerContainer {
        let container = PlayerContainer()
        container.videoLayer.player = model.player
        container.shown = visible
        container.carried = carried
        context.coordinator.attach(to: container, model: model)
        context.coordinator.app = app
        return container
    }

    func updateNSView(_ container: PlayerContainer, context: Context) {
        container.shown = visible
        container.carried = carried
        if !context.coordinator.layerDetached, container.videoLayer.player !== model.player { container.videoLayer.player = model.player }
        context.coordinator.bind(model, visible: visible)
        context.coordinator.app = app
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlayerContainer, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 640, height: proposal.height ?? 360)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleNSView(_ container: PlayerContainer, coordinator: Coordinator) {
        coordinator.detach()
        container.videoLayer.player = nil
    }

    @MainActor
    final class Coordinator: NSObject, VideoSurfaceHost {
        private weak var model: PlayerModel?
        weak var app: AppModel?
        private weak var container: PlayerContainer?
        private var readyObservation: NSKeyValueObservation?
        private weak var observedWindow: NSWindow?
        private var windowObservations: [NSObjectProtocol] = []
        private var visible = true
        private var focusedSelection: UUID?
        /// The video the keys were last given to it for: a switch of the same one doesn't take them from a text field.
        private var focusedVideo: String?
        private let fullscreen = VideoFullscreen()
        private var heldFrames: [HeldFrame] = []
        private var holdTimeout: Task<Void, Never>?
        var layerDetached = false
        private let rest = PictureRest()

        func attach(to container: PlayerContainer, model: PlayerModel) {
            self.container = container
            bind(model)
            container.windowChanged = { [weak self] window in
                self?.observeWindow(window)
                self?.focusPlayerIfNeeded()
            }
            container.clicked = { [weak self] count in
                guard let self, self.visible, let model = self.model else { return }
                model.togglePlayback()
                if count == 2 { model.toggleFullScreen() }
                else { model.flash(model.wantsToPlay ? "play.fill" : "pause.fill") }
            }
            container.pressedKey = { [weak self] event in self?.handleKey(event) ?? false }
            container.scrolled = { [weak self] event in
                guard let model = self?.model, self?.visible == true else { return false }
                return PlayerGestures.scroll(event, model: model)
            }
            container.pinched = { [weak self] event in
                guard let model = self?.model, self?.visible == true else { return }
                PlayerGestures.magnify(event, model: model)
            }
            container.pointerMoved = { [weak model] in
                if model?.keyboardControlsActive == true { model?.keyboardControlsActive = false }
                model?.videoInteraction?()
            }
            observeWindow(container.window)
            readyObservation = container.videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                let item = layer.player?.currentItem
                Task { @MainActor [weak self] in
                    guard let self, let model = self.model, let item,
                          model.player.currentItem === item else { return }
                    model.firstFrameReady()
                }
            }
        }

        func bind(_ model: PlayerModel, visible: Bool = true) {
            self.model = model
            self.visible = visible
            // Closed (or the watch page left): the next opening of the same video is a new one, and takes the keys.
            if !model.hasSelection || !model.showingPlayer { focusedVideo = nil }
            if !visible {
                focusedSelection = nil
                if let container, container.window?.firstResponder === container { container.window?.makeFirstResponder(nil) }
            }
            focusPlayerIfNeeded()
            model.surfaces.host = self
            fullscreen.handleKey = { [weak self] event in self?.handleKey(event) ?? false }
        }

        func holdFrame() -> Bool {
            // A second switch before the first settled: the still that's up is the right one. What's under it hasn't got there yet.
            if heldFrames.isEmpty {
                heldFrames = [container?.videoLayer, fullscreen.videoLayer, floatingLayer].compactMap { $0.flatMap(HeldFrame.init(over:)) }
            }
            // Never left over a live picture if the new stream can't settle; the player stops waiting on it too.
            holdTimeout?.cancel()
            holdTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, let self else { return }
                releaseFrame()
                model?.frameHoldTimedOut()
            }
            return !heldFrames.isEmpty
        }

        private var floatingLayer: AVPlayerLayer? { model?.surfaces.floating?.stage?.videoLayer }

        func displayedBuffer() -> CVReadOnlyPixelBuffer? {
            guard let container, container.shown, container.window?.occlusionState.contains(.visible) == true else { return nil }
            return container.videoLayer.displayedReadOnlyPixelBuffer()
        }

        func framePixels() -> CVReadOnlyPixelBuffer? {
            [fullscreen.videoLayer, floatingLayer, container?.videoLayer].lazy.compactMap { $0?.displayedReadOnlyPixelBuffer() }.first
        }

        func currentStill() -> IOSurface? { container?.videoLayer.displayedSurface ?? rest.surface }

        func toggleFullScreen() {
            guard let model else { return }
            if model.fullScreenMode || fullscreen.isActive {
                model.surfaces.fullScreen = false
                fullscreen.exit()
            } else {
                guard let container, container.window != nil, let app, !model.audioOnlyInstalled else { return }
                model.surfaces.floating?.close()
                model.showingPlayer = true
                model.surfaces.fullScreen = true
                fullscreen.enter(model: model, app: app, from: container)
            }
        }

        func releaseFrame() {
            holdTimeout?.cancel(); holdTimeout = nil
            heldFrames.forEach { $0.release() }; heldFrames = []
            rest.drop()
        }

        private func focusPlayerIfNeeded() {
            guard visible, let model, model.showingPlayer,
                  focusedSelection != model.selectionID, let container, let window = container.window,
                  window.attachedSheet == nil else { return }
            let selection = model.selectionID, video = model.currentVideo?.id
            let sameVideo = video != nil && video == focusedVideo
            focusedSelection = selection; focusedVideo = video
            // SwiftUI restores its previous focus as sheets dismiss. Apply a new
            // playback focus after that transaction, without intercepting text input.
            DispatchQueue.main.async { [weak self, weak container, weak window] in
                guard let self, let model = self.model, let container, let window,
                      self.visible, model.showingPlayer,
                      model.selectionID == selection else { return }
                guard window.attachedSheet == nil else { self.focusedSelection = nil; return }
                // The same video opened again (a quality switch, a recovery) while you type somewhere: the
                // keys stay in the field, or the next letters would be player commands.
                if sameVideo, let text = window.firstResponder as? NSTextView, text.isEditable || text.isFieldEditor { return }
                window.makeFirstResponder(container)
            }
        }

        private func handleKey(_ event: NSEvent) -> Bool {
            guard visible, let model else { return false }
            return PlayerKeyboard.handle(event, model: model)
        }

        private func observeWindow(_ window: NSWindow?) {
            // Fullscreen reparenting may temporarily detach the content view. Keep
            // ownership and notification subscriptions until a real window replaces it.
            guard let window, observedWindow !== window else { return }
            windowObservations.forEach { NotificationCenter.default.removeObserver($0) }
            windowObservations = []
            observedWindow = window
            updateWindowVisibility(window)
            for name in [NSWindow.willCloseNotification, NSWindow.didEndSheetNotification, NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                         NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                let observer = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window, self.observedWindow === window else { return }
                        switch name {
                        case NSWindow.willCloseNotification:
                            self.model?.surfaces.windowChanged(visible: false)
                            if self.model?.continuesWithoutWindow != true { self.model?.stop() }
                        case NSWindow.didEndSheetNotification:
                            DispatchQueue.main.async { [weak self] in self?.focusPlayerIfNeeded() }
                        case NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification:
                            self.updateWindowVisibility(window)
                        default:
                            // The app window itself entering or leaving fullscreen (green button): keep player focus.
                            DispatchQueue.main.async { [weak self] in self?.focusPlayerIfNeeded() }
                        }
                    }
                }
                windowObservations.append(observer)
            }
        }

        private func updateWindowVisibility(_ window: NSWindow) {
            // Initial attachment can occur inside a SwiftUI view update. Publish after
            // that update, and read the latest state rather than a stale notification.
            Task { @MainActor [weak self, weak window] in
                guard let self, let window, self.observedWindow === window else { return }
                let shown = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
                self.model?.surfaces.windowChanged(visible: shown)
                self.syncLayer()
            }
        }

        /// With no visible layer AVFoundation stops decoding video; sound carries on. Full screen needs the layer's session.
        func syncLayer() {
            guard let container, let model else { return }
            switch model.surfaces.pageLayer {
            case .live: rest.end(container.videoLayer, model.player)
            case .resting: rest.begin(container.videoLayer)
            case .off: container.videoLayer.player = nil
            }
            // Full screen's goes with it, and is left alone on the way out, when it's the only one with the picture.
            if model.surfaces.fullScreen, let layer = fullscreen.videoLayer {
                let player = model.surfaces.pictureNeeded ? model.player : nil
                if layer.player !== player { layer.player = player }
            }
            layerDetached = container.videoLayer.player == nil
            model.surfaces.layerAttached = model.surfaces.pictureNeeded
            if !model.surfaces.layerAttached { model.noteNoVideoSurface() }
        }

        func detach() {
            model?.surfaces.remove(self)
            fullscreen.exit()
            readyObservation?.invalidate(); readyObservation = nil
            windowObservations.forEach { NotificationCenter.default.removeObserver($0) }
            windowObservations = []
            observedWindow = nil
            container?.windowChanged = nil
            container?.clicked = nil
            container?.pressedKey = nil
            container?.scrolled = nil
            container?.pinched = nil
            model = nil
            container = nil
        }
    }
}
