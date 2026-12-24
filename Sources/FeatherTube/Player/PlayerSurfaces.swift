import AVFoundation
import Observation
import TubeCore

/// What holds the watch page's video layer, and full screen's over it (`NativePlayer`).
@MainActor protocol VideoSurfaceHost: AnyObject {
    /// The page's layer takes the player, a still in its place, or nothing, as `PlayerSurfaces.pageLayer` says now.
    func syncLayer()
    /// Holds the picture on screen as a still while the stream is swapped underneath (a quality change). False: no picture to hold.
    func holdFrame() -> Bool
    func releaseFrame()
    /// The picture the page's layer shows, while it can be seen.
    func displayedBuffer() -> CVReadOnlyPixelBuffer?
    /// The picture as whichever surface shows it now.
    func framePixels() -> CVReadOnlyPixelBuffer?
    /// A still of the page's picture, for the shrink into the mini player (readable while paused).
    func currentStill() -> IOSurface?
    func toggleFullScreen()
}

/// Where the picture is: on the watch page, in the Floating Player or full screen, in a window that can be seen or not. From that,
/// whether a layer needs the player at all, when a picture left paused rests, and what leaving the page does.
@MainActor @Observable final class PlayerSurfaces {
    /// The watch page is showing, rather than a grid.
    var pageShows = false
    /// Our own floating window, which holds the only video layer while it's up (`FloatingPlayer`).
    var floatingOpen = false { didSet { if floatingOpen { goesElsewhere() }; changed() } }
    /// Open, but with nothing of the picture to see: sound alone, so no decoding and no holding the display awake.
    var floatingRests = false { didSet { changed() } }
    var fullScreen = false { didSet { if fullScreen { goesElsewhere() }; fullScreenCovered = false; changed() } }
    /// Nobody can see full screen's window, though they could: another app covers it, or this one is hidden.
    private(set) var fullScreenCovered = false
    /// The full-screen window is on screen, from the zoom in to the end of the zoom out; `fullScreen` changes as an exit begins.
    var fullScreenStageUp = false
    /// The main window can be seen: not covered, minimized or closed.
    private(set) var windowVisible = true
    /// Paused and untouched for `restsAfter`: the page's and the mini picture's layers let go of the player, which frees its decoded
    /// frames (`PictureRest`). Anything that could change the picture has them take it back first.
    private(set) var pictureRests = false

    /// The page's view, from when it's made until it goes. The last one bound counts.
    @ObservationIgnored weak var host: (any VideoSurfaceHost)?
    /// Kept alive here. Nil until the app makes it.
    @ObservationIgnored var floating: FloatingPlayer?
    /// False while the page's layer has no player and nothing else shows the picture: no layer will report a first frame.
    @ObservationIgnored var layerAttached = true
    @ObservationIgnored var restsAfter = Duration.seconds(60)
    @ObservationIgnored private var restTask: Task<Void, Never>?

    // What it asks and tells the player.
    /// The item playing is sound alone.
    @ObservationIgnored var listening: () -> Bool = { false }
    /// Paused or ended on a picture that nothing is about to change.
    @ObservationIgnored var pictureIsStill: () -> Bool = { false }
    /// Another window is taking the picture; said before the page's layer lets go.
    @ObservationIgnored var goesElsewhere: () -> Void = {}
    /// Where the picture is, or whether one is needed, may have changed; said once the page's layer has followed.
    @ObservationIgnored var settled: () -> Void = {}

    // MARK: Whether a layer is needed

    /// A picture is wanted somewhere, given the window's state; the Floating Player and full screen are windows of their own, and
    /// need it even when that one's covered.
    var pictureNeeded: Bool {
        if floatingOpen { return !floatingRests }
        if fullScreen { return !fullScreenCovered }
        return windowVisible && !listening()
    }
    /// The mini picture's layer: shown where it can be seen, and with motion to show. Paused on leaving the page, its still says as much.
    func miniLayerNeeded(shown: Bool, moves: Bool) -> Bool { shown && moves && windowVisible && !listening() }
    /// The picture is in a window of its own.
    var elsewhere: Bool { floatingOpen || fullScreen }
    /// The watch page is where the person is watching.
    var watchedOnPage: Bool { pageShows && !floatingOpen }

    enum PageLayer { case live, resting, off }
    /// What the page's layer holds. Nothing while the Floating Player is up: that window has the one layer, and reports first frames itself.
    var pageLayer: PageLayer {
        guard pictureNeeded, !floatingOpen else { return .off }
        return pictureRests ? .resting : .live
    }

    func windowChanged(visible: Bool) {
        guard windowVisible != visible else { return }
        windowVisible = visible
        changed()
    }

    /// Full screen's window, once it has been seen; until then it only looks covered, and its picture has to be there to lift out.
    func fullScreenChanged(visible: Bool) {
        guard fullScreen, fullScreenCovered == visible else { return }
        fullScreenCovered = !visible
        changed()
    }

    /// Something `pictureNeeded` goes by is different.
    func changed() {
        stir()
        host?.syncLayer()
        settled()
    }

    // MARK: Paused and left alone

    /// Starts the wait to rest, or ends it. Full screen and the Floating Player are there to be looked at, and have layers of their own.
    func restLater(pictureIsStill: Bool) {
        guard pictureIsStill, !elsewhere else { wake(); return }
        guard !pictureRests, restTask == nil else { return }
        restTask = Task { [weak self, restsAfter] in
            try? await Task.sleep(for: restsAfter)
            guard !Task.isCancelled, let self else { return }
            self.pictureRests = true
            self.host?.syncLayer()
        }
    }

    private func wake() {
        restTask?.cancel(); restTask = nil
        guard pictureRests else { return }
        pictureRests = false
        host?.syncLayer()
    }

    /// Touched, but still paused: the picture is live again, and its time starts over.
    func stir() {
        wake()
        restLater(pictureIsStill: pictureIsStill())
    }

    // MARK: Leaving

    /// Off the watch page, with the picture nowhere else, not sound alone and the setting off (`PlaybackPresence`): what leaving
    /// pauses, and where a retry waits for the person to come back instead of playing.
    func leavingPauses(continuesWhenLeaving: @autoclosure () -> Bool) -> Bool {
        PlaybackPresence.leavingPauses(showing: pageShows, floating: floatingOpen, fullScreen: fullScreen, listening: listening(),
                                       continuesWhenLeaving: continuesWhenLeaving())
    }

    /// Out of full screen now, whatever the zoom out still has to do.
    func leaveFullScreen() {
        guard fullScreen else { return }
        host?.toggleFullScreen()
        fullScreen = false
    }

    /// This page's view has gone. Another may have taken its place already.
    func remove(_ host: any VideoSurfaceHost) { if self.host === host { self.host = nil } }
}
