import AVFoundation
import AppKit
import Observation
import TubeCore

/// A floating window of our own for the same video, one host at a time. While it's up the inline
/// layer gives up the player, as it does when covered. On leaving the watch page it keeps playing.
/// Nothing runs while the pointer is away: tracking and the clock start on hover, and there are no timers.
/// Everything is AppKit because the window is rarely in the active app, where SwiftUI hover and first clicks can't be relied on.
@MainActor
final class FloatingPlayer: NSObject {
    let model: PlayerModel
    let clock: PlaybackClock
    private let showMain: () -> Void
    private(set) var panel: FloatingPanel?
    private(set) var stage: FloatingStageView?
    private var readyObservation: NSKeyValueObservation?
    private var screenObserver: NSObjectProtocol?
    private var sinkID: UUID?
    private var opening = false
    let hotKey = FloatingHotKey()
    /// Pushed past this edge, leaving a sliver and the sound.
    private(set) var tuckedEdge: FloatingEdge?
    private var tuckedAt: CFTimeInterval = 0
    private var untuckWork: DispatchWorkItem?
    // Get out of the way. Short-lived on purpose: a timer that exists only while click-through, and is what ends it.
    private var peekWatch: Timer?
    private var flagsMonitors: [Any] = []
    var peeking: Bool { peekWatch != nil }
    private var springLink: CADisplayLink?, springFrom = NSRect.zero, springTo = NSRect.zero, springStart: CFTimeInterval = 0, springEnded: (() -> Void)?

    // Remembered across launches: a place, a size and a screen. A display unplugged and back returns to its place.
    var spot: FloatingSpot = {
        let saved = UserDefaults.standard
        if saved.object(forKey: "floatingX") != nil { return FloatingSpot(x: saved.double(forKey: "floatingX"), y: saved.double(forKey: "floatingY")) }
        return FloatingSpot(corner: FloatingCorner(rawValue: saved.string(forKey: "floatingCorner") ?? "") ?? .bottomRight)
    }() { didSet { UserDefaults.standard.set(spot.x, forKey: "floatingX"); UserDefaults.standard.set(spot.y, forKey: "floatingY") } }
    var longSide: CGFloat = {
        let saved = UserDefaults.standard.double(forKey: "floatingLongSide")
        return saved > 0 ? saved : FloatingGeometry.sizes[1]
    }() { didSet { UserDefaults.standard.set(Double(longSide), forKey: "floatingLongSide") } }
    var screenID = UserDefaults.standard.string(forKey: "floatingScreen") { didSet { UserDefaults.standard.set(screenID, forKey: "floatingScreen") } }
    private var openedOn: String?

    var isOpen: Bool { panel != nil }
    /// A video dropped on the picture plays here; the app sets how, and how a link's video is found.
    var playDropped: ((FeedVideo) -> Void)?
    var resolveDropped: ((String) async throws -> FeedVideo)?

    init(model: PlayerModel, showMain: @escaping () -> Void) {
        self.model = model; self.showMain = showMain
        clock = PlaybackClock(model: model)
        clock.setVisible(true)
        super.init()
    }

    static func install(on model: PlayerModel, showMain: @escaping () -> Void) -> FloatingPlayer {
        let floating = FloatingPlayer(model: model, showMain: showMain)
        model.surfaces.floating = floating
        return floating
    }

    // MARK: Opening and closing

    func toggle() { if isOpen { returnToMain() } else { open() } }
    func show() { if !isOpen { open() } }

    func open() {
        guard panel == nil, model.hasSelection, !model.audioOnlyInstalled else { return }
        let stage = FloatingStageView(player: model.player, owner: self)
        stage.videoLayer.player = model.player
        let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 270), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = stage
        self.stage = stage; self.panel = panel
        openedOn = nil
        holdScreen()
        panel.setFrame(restingFrame(), display: false)
        sinkID = clock.addSink { [weak self] position, duration in self?.stage?.clockTicked(position: position, duration: duration) }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        // Up once the new layer has a picture, so it never flashes black; inline hands over then.
        opening = true
        let start: @MainActor @Sendable () -> Void = { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel, self.opening else { return }
            self.opening = false
            panel.orderFrontRegardless()   // never makes it key, never activates the app
            self.model.floatingPlayerChanged(open: true)
            self.observeAspect()
            self.observePlayback()
            self.syncHover()
            self.hotKey.register { [weak self] in self?.dodge() }
        }
        readyObservation = stage.videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            let item = layer.player?.currentItem
            Task { @MainActor [weak self] in
                start()
                guard let self, let item, self.model.player.currentItem === item, !self.model.hasFirstFrame else { return }
                self.model.firstFrameReady()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { start() }
    }

    /// The player goes; `pausing` for the close button, which means stop watching. The inline layer takes the video back.
    func close(pausing: Bool = false) {
        guard let panel else { return }
        hotKey.unregister()
        endPeek()
        stopWatchingModifiers()
        untuckWork?.cancel()
        tuckedEdge = nil
        cancelSpring()
        stage?.setHovered(false)
        readyObservation = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let sinkID { clock.removeSink(sinkID) }
        sinkID = nil; opening = false
        panel.orderOut(nil)
        stage?.videoLayer.player = nil
        self.panel = nil; stage = nil
        panel.contentView = nil
        panel.close()
        model.floatingPlayerChanged(open: false, pausing: pausing)
    }

    /// Back to the watch page in the main window, still playing. The one thing here that activates the app, since it was asked for.
    func returnToMain() {
        close()
        showMain()
        guard let window = MainWindow.window else {
            // The main window was closed while this played on: open it again, or the video would go on as sound alone.
            MainWindow.open?()
            NSApp.activate()
            return
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        #if DEV_HARNESS
        window.orderFrontRegardless()   // the harness never takes focus
        #else
        NSApp.activate(ignoringOtherApps: true)
        #endif
    }

    /// The close button. With no main window left this was the app's last window, and closing that quits, as it always has.
    func closeButton() {
        close(pausing: true)
        if !NSApp.isHidden, MainWindow.window.map({ !$0.isVisible && !$0.isMiniaturized }) ?? true { NSApp.terminate(nil) }
    }


    // MARK: Shortcuts

    /// ⌃⌥Space, from any app: back from a tuck, or else out from under the pointer.
    func dodge() {
        guard isOpen else { return }
        endPeek()
        guard tuckedEdge == nil else { untuck(); return }
        guard let visible = currentScreen?.visibleFrame, let panel else { return }
        send(to: FloatingGeometry.dodge(from: FloatingGeometry.nearestCorner(of: panel.frame, in: visible), pointer: NSEvent.mouseLocation, in: visible))
    }

    // MARK: Drops

    /// A video from the app's lists, or a link to one; never a channel.
    func acceptsDrop(_ pasteboard: NSPasteboard) -> Bool {
        if DragPayload.current != nil { return DragPayload.videos != nil }
        return !droppedIDs(pasteboard).isEmpty
    }

    func receiveDrop(_ pasteboard: NSPasteboard) -> Bool {
        if let video = DragPayload.videos?.first { DragPayload.end(); playDropped?(video); return true }
        guard let id = droppedIDs(pasteboard).first, let resolveDropped else { return false }
        Task { @MainActor [weak self] in
            do { let video = try await resolveDropped(id); self?.playDropped?(video) }
            catch is CancellationError {}
            catch { self?.model.error = FailureMessage.summary(error.localizedDescription) }
        }
        return true
    }

    private func droppedIDs(_ pasteboard: NSPasteboard) -> [String] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        return DroppedLinks.videoIDs(urls: urls, text: pasteboard.string(forType: .string), limit: 1)
    }

    func send(to corner: FloatingCorner) {
        if tuckedEdge != nil { clearTuck() }
        spot = FloatingSpot(corner: corner)
        settle(animated: true)
    }

    /// One of the three sizes, its shape kept; remembered, like a size dragged to.
    func setSize(longSide side: CGFloat) {
        if tuckedEdge != nil { clearTuck() }
        longSide = side
        settle(animated: true)
    }

    // MARK: Right click

    static let sizeNames = ["Small", "Medium", "Large"]
    static let cornerNames: [(String, FloatingCorner)] = [("Top Left", .topLeft), ("Top Right", .topRight), ("Bottom Left", .bottomLeft), ("Bottom Right", .bottomRight)]

    /// The right-click menu: the size presets, the corners, speed, tuck, back and close.
    func contextMenuEntries() -> [MenuEntry] {
        let sizes = zip(Self.sizeNames, FloatingGeometry.sizes).map { name, side in
            MenuEntry.check(name, on: abs(longSide - side) < 1) { [weak self] in self?.setSize(longSide: side) }
        }
        let corners = Self.cornerNames.map { name, corner in
            MenuEntry.check(name, on: spot == FloatingSpot(corner: corner)) { [weak self] in self?.send(to: corner) }
        }
        let captions: [MenuEntry] = CaptionMenu.available(model.captions) ? [.submenu("Captions", CaptionMenu.entries(model.captions))] : []
        return [.submenu("Size", sizes), .submenu("Move To", corners), .submenu("Speed", SpeedMenu.entries(model))] + captions + [.divider,
                .button("Copy Frame") { [weak self] in self?.model.copyFrame() },
                .button("Save Frame to Downloads") { [weak self] in self?.model.saveFrame() }, .divider,
                .button("Tuck Off the Edge", enabled: tuckedEdge == nil) { [weak self] in self?.tuck() }, .divider,
                .button("Return to Main Window") { [weak self] in self?.returnToMain() },
                .button("Close") { [weak self] in self?.closeButton() }]
    }

    /// With nothing of the picture to see, the layer lets go: AVFoundation stops decoding video and the sound carries on.
    private func updatePicture() {
        let rests = tuckedEdge != nil
        let player = rests ? nil : model.player
        if stage?.videoLayer.player !== player { stage?.videoLayer.player = player }
        if model.surfaces.floatingRests != rests { model.surfaces.floatingRests = rests }
    }

    // MARK: Tuck

    /// Off a free edge. Nothing happens when every edge leads onto another screen, since it would only appear there.
    func tuck(to edge: FloatingEdge? = nil) {
        guard let screen = currentScreen, tuckedEdge == nil else { return }
        guard let edge = edge ?? FloatingGeometry.tuckEdge(for: restingFrame(), screen: screen.frame, allScreens: NSScreen.screens.map(\.frame)) else { return }
        tuckedEdge = edge
        tuckedAt = CACurrentMediaTime()
        stage?.setHovered(false)
        stage?.setTucked(edge)
        settle(animated: true) { [weak self] in self?.updatePicture() }
    }

    func untuck() {
        guard tuckedEdge != nil else { return }
        clearTuck()
        settle(animated: true)
    }

    private func clearTuck() {
        untuckWork?.cancel()
        tuckedEdge = nil
        stage?.setTucked(nil)
        updatePicture()
    }

    /// Hovering the sliver brings it back, after a moment: pointers pass along screen edges all the time. Not straight after
    /// tucking either, as a drag past the edge ends with the pointer right there.
    func pointerEnteredSliver() {
        guard CACurrentMediaTime() - tuckedAt > 1 else { return }
        let work = DispatchWorkItem { [weak self] in self?.untuck() }
        untuckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func pointerLeftSliver() { untuckWork?.cancel() }

    // MARK: Get out of the way

    /// Modifier changes while the pointer is over the player; the monitors exist only then. If the system won't deliver these to a
    /// background app, the next pointer movement over the player notices Option just the same (`mouseMoved`).
    func startWatchingModifiers() {
        guard flagsMonitors.isEmpty else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] _ in self?.evaluatePeek() }) { flagsMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in self?.evaluatePeek(); return event }) { flagsMonitors.append(local) }
        evaluatePeek()
    }

    func stopWatchingModifiers() {
        flagsMonitors.forEach(NSEvent.removeMonitor)
        flagsMonitors = []
    }

    /// Reads the keys and pointer directly, so a missed event can't leave a stale answer.
    func evaluatePeek() {
        guard let panel, let stage else { endPeek(); return }
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let option = flags.contains(.maskAlternate), others = !flags.intersection([.maskCommand, .maskControl, .maskShift]).isEmpty, pointer = NSEvent.mouseLocation
        let wanted = FloatingPeek.shouldPeek(option: option, otherModifiers: others, pointerInside: panel.frame.contains(pointer),
                                             available: tuckedEdge == nil && !stage.interacting)
        if wanted { beginPeek() } else { endPeek() }
    }

    /// Nearly invisible and click-through. It ends on Option going up or the pointer leaving, checked here many times a second
    /// because no events reach a window that ignores the mouse, so this can't depend on any.
    func beginPeek() {
        guard let panel, peekWatch == nil else { return }
        panel.ignoresMouseEvents = true
        setPeekAlpha(0.08)
        let watch = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.evaluatePeek() } }
        RunLoop.main.add(watch, forMode: .common)
        peekWatch = watch
    }

    /// The only way back, and safe to call at any time.
    func endPeek() {
        peekWatch?.invalidate()
        let was = peekWatch != nil
        peekWatch = nil
        guard let panel else { return }
        panel.ignoresMouseEvents = false
        if was {
            setPeekAlpha(1)
            syncHover()
        }
    }

    private func setPeekAlpha(_ alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduced ? 0 : Motion.fastSeconds
            panel?.animator().alphaValue = alpha
        }
    }

    // MARK: Where it rests

    private func id(of screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    /// The remembered screen if it's here; if not, the one it opened on. The memory stays, for when it comes back.
    var currentScreen: NSScreen? {
        func screen(_ wanted: String?) -> NSScreen? { wanted.flatMap { wanted in NSScreen.screens.first { id(of: $0) == wanted } } }
        return screen(screenID) ?? screen(openedOn) ?? NSScreen.main ?? NSScreen.screens.first
    }
    /// Held while it's open: `NSScreen.main` is wherever you're typing, and the player isn't to follow you there.
    private func holdScreen() { openedOn = currentScreen.flatMap(id(of:)) }

    func restingFrame() -> NSRect {
        guard let visible = currentScreen?.visibleFrame else { return panel?.frame ?? .zero }
        let size = FloatingGeometry.size(longSide: longSide, aspect: model.videoAspectRatio, in: visible)
        let frame = FloatingGeometry.frame(spot: spot, size: size, in: visible)
        if let edge = tuckedEdge {
            // Its edge may now lead onto another screen, or the screen may be a different one.
            let screen = currentScreen?.frame ?? visible, all = NSScreen.screens.map(\.frame)
            let settled = FloatingGeometry.isFree(edge, of: screen, for: frame, others: all) ? edge : FloatingGeometry.tuckEdge(for: frame, screen: screen, allScreens: all) ?? edge
            if settled != edge { tuckedEdge = settled; stage?.setTucked(settled) }
            return FloatingGeometry.tucked(frame, edge: settled, visible: visible)
        }
        return FloatingGeometry.broughtBack(frame, visibleFrames: NSScreen.screens.map(\.visibleFrame))
    }

    /// A drag let go: it stays there, on the screen it's mostly on.
    func dropped(frame: NSRect) {
        let screens = NSScreen.screens
        guard let index = FloatingGeometry.nearestScreen(to: CGPoint(x: frame.midX, y: frame.midY), in: screens.map(\.frame)) else { return }
        screenID = id(of: screens[index])
        spot = FloatingGeometry.spot(of: frame, in: screens[index].visibleFrame)
        if let edge = FloatingGeometry.draggedPast(frame, screen: screens[index].frame, visible: screens[index].visibleFrame, allScreens: screens.map(\.frame)) { tuck(to: edge) }
        else { settle(animated: true) }
    }

    func resized(to frame: NSRect) {
        longSide = FloatingGeometry.longSide(of: frame.size)
        dropped(frame: frame)
    }

    func settle(animated: Bool, completion: (() -> Void)? = nil) { move(to: restingFrame(), animated: animated, completion: completion) }

    private func screensChanged() {
        guard isOpen else { return }
        // Mid-drag (or scrub, or resize) the panel stays where the pointer has it; it's settled against the screens as they
        // are once the interaction is over.
        guard stage?.interacting != true else {
            updatePicture()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.screensChanged() }
            return
        }
        cancelSpring()
        endPeek()
        holdScreen()   // the one it was on may have gone
        settle(animated: false)
        updatePicture()
    }

    private func observeAspect() {
        let opened = panel
        withObservationTracking { _ = model.videoAspectRatio } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                // The panel it was armed for: a close and reopen before a change would otherwise leave two chains running.
                guard let self, let opened, self.panel === opened else { return }
                if self.stage?.interacting != true { self.settle(animated: true) }
                self.observeAspect()
            }
        }
    }

    /// The failure and the notices, kept as the model has them. Observation, not a timer: nothing runs until something changes.
    private func observePlayback() {
        let opened = panel
        withObservationTracking { stage?.showPlaybackState() } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let opened, self.panel === opened else { return }
                self.observePlayback()
            }
        }
    }

    /// A control's menu (the speed pill's rates; the captions button's tracks): the
    /// transport's entries as an `NSMenu`, opened above it.
    func showMenu(_ entries: [MenuEntry], from view: NSView) {
        MenuEntries.menu(entries).popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
        syncHover()   // the menu took the pointer's events while it was open
    }

    func perform(_ action: PlaybackFailureAction) { action.perform(model: model, activating: true) }

    // MARK: Moving

    /// A short display-linked spring, since a window can't have a layer's; the link exists only while moving. Reduce Motion just goes there.
    func move(to target: NSRect, animated: Bool, completion: (() -> Void)? = nil) {
        guard let panel, let stage else { return }
        cancelSpring()
        guard animated, !Motion.reduced, panel.isVisible, panel.frame != target else {
            panel.setFrame(target, display: true)
            finishedMoving(completion)
            return
        }
        springFrom = panel.frame; springTo = target; springStart = CACurrentMediaTime(); springEnded = completion
        let link = stage.displayLink(target: self, selector: #selector(springStep))
        link.add(to: .main, forMode: .common)
        springLink = link
        // A display that has gone to sleep stops the link. It still has to arrive.
        DispatchQueue.main.asyncAfter(deadline: .now() + FloatingGeometry.springDuration + 0.2) { [weak self, weak link] in
            guard let self, let link, self.springLink === link else { return }
            self.finishSpring()
        }
    }

    @objc private func springStep() {
        guard let panel else { return }
        let elapsed = CACurrentMediaTime() - springStart
        guard elapsed < FloatingGeometry.springDuration else { finishSpring(); return }
        let progress = CGFloat(FloatingGeometry.spring(at: elapsed))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
        panel.setFrame(NSRect(x: mix(springFrom.minX, springTo.minX), y: mix(springFrom.minY, springTo.minY),
                              width: mix(springFrom.width, springTo.width), height: mix(springFrom.height, springTo.height)), display: true)
    }

    private func finishSpring() {
        let completion = springEnded
        springLink?.invalidate(); springLink = nil; springEnded = nil
        panel?.setFrame(springTo, display: true)
        finishedMoving(completion)
    }

    func cancelSpring() {
        guard springLink != nil else { return }
        springLink?.invalidate(); springLink = nil; springEnded = nil
    }

    private func finishedMoving(_ completion: (() -> Void)?) {
        panel?.invalidateShadow()
        syncHover()
        completion?()
    }

    /// A window that moves out from under a still pointer gets no exit event, which would leave the clock running.
    func syncHover() {
        guard let panel, let stage else { return }
        stage.setHovered(tuckedEdge == nil && panel.frame.contains(NSEvent.mouseLocation))
    }
}

/// Never key, never main, and doesn't wake the app when clicked.
final class FloatingPanel: NSPanel {
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backing, defer: flag)
        title = "Floating Player"
        isFloatingPanel = true
        level = .floating
        // Every Space, and over another app's fullscreen.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        canHide = false   // stays when the app is hidden, as a floating video should
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)   // the controls are always over a picture
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// A tucked player is meant to be mostly off screen.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
