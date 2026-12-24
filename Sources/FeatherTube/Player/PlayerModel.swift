import AVFoundation
import AppKit
import Observation
import TubeCore

@MainActor @Observable
final class PlayerModel {
    typealias Phase = PlayerPhase
    let player = AVPlayer()
    private(set) var currentURL: URL?
    private(set) var currentVideo: FeedVideo?
    private(set) var pendingTitle: String?
    /// The description, the chapters and the suggestions, in their own time (`WatchDetails`).
    @ObservationIgnored private let details: WatchDetails
    var info: WatchInfo? { details.info }
    var related: [RelatedVideo] { details.related.videos }
    /// False until this video's suggestions request has finished, so the panel can say "Finding…" rather than "None".
    var relatedLoaded: Bool { details.related.loaded }
    /// The request failed (rather than found nothing): the page says so, with Try Again.
    var relatedFailed: Bool { details.related == .failed }
    func retryRelated() { details.retryRelated() }
    @ObservationIgnored private(set) lazy var captions = CaptionPlayback(player: player, defaults: preferences)
    @ObservationIgnored private let watchReports: WatchReporter
    /// YouTube is still being told of something that was watched.
    var reportsWatch: Bool { watchReports.unsent > 0 }
    /// Whether to tell it was switched. Steady playback says nothing by itself, and what plays while that's off isn't for YouTube.
    func historySettingChanged() { publish() }
    /// A watch finished by the app's rule: the end, or left in the outro. The position is where it stopped.
    @ObservationIgnored var onWatchFinished: ((_ video: FeedVideo, _ reachedEnd: Bool, _ position: Double) -> Void)?
    @ObservationIgnored private var sessionChanging = false
    @ObservationIgnored private var warmingAudio = false
    /// Stands in for YouTube in the tests; nil resolves for real.
    @ObservationIgnored let streamLoader: (@MainActor (URL) async throws -> Stream)?
    private(set) var phase: Phase = .idle
    /// What the player has decided or been told (`PlayerState`). Only `change` changes it. The observed values from here to
    /// `qualityOverride`, and `audioOverride`, `audioOnly` and `audioOnlyInstalled`, are its projections, for views and the menus.
    @ObservationIgnored private var state = PlayerState()
    private(set) var playbackFailure: String?
    private(set) var wantsToPlay = false
    private(set) var loading = false
    private(set) var hasSelection = false
    private(set) var hasFirstFrame = false
    private var hasDisplayFrame = false
    /// A seek is on its way.
    private var seeking = false
    /// A quality change is resolving; the current stream keeps playing until the new one takes over (`SourceSwitch.preparing`).
    private(set) var switchingQuality = false
    /// The held still is up: the new stream is getting ready underneath (the pill shows progress, not the picture). `SourceSwitch.covered`.
    private(set) var frameHeld = false
    /// This video's own quality, chosen in the player; the default above applies again from the next video.
    private(set) var qualityOverride: Int?

    /// Something happened: the state takes it, and the observed values follow, each written only if it changed. What the state says
    /// to do about it is the caller's. Audio Only's is last: going on, it closes the Floating Player, after a switch's frame is held.
    @discardableResult
    private func change<Result>(_ event: (inout PlayerState) -> Result) -> Result {
        let result = event(&state)
        if playbackFailure != state.failure { playbackFailure = state.failure }
        if wantsToPlay != state.wantsToPlay { wantsToPlay = state.wantsToPlay }
        if loading != state.loading { loading = state.loading }
        if hasSelection != state.selected { hasSelection = state.selected }
        if hasFirstFrame != state.hasFirstFrame { hasFirstFrame = state.hasFirstFrame }
        if hasDisplayFrame != state.hasDisplayFrame { hasDisplayFrame = state.hasDisplayFrame }
        if seeking != state.seek.seeking { seeking = state.seek.seeking }
        if switchingQuality != state.source.preparing { switchingQuality = state.source.preparing }
        if frameHeld != state.source.covered { frameHeld = state.source.covered }
        if qualityOverride != state.source.wanted.quality { qualityOverride = state.source.wanted.quality }
        if audioOverride != state.source.wanted.audio { audioOverride = state.source.wanted.audio }
        if audioOnly != state.source.wanted.listening { audioOnly = state.source.wanted.listening }
        if audioOnlyInstalled != state.source.installed.listening { audioOnlyInstalled = state.source.installed.listening }
        return result
    }
    var isBusy: Bool { phase.isBusy }
    /// The clicked card's preview, which is the picture until this video's own player has caught up with it.
    private(set) var carried: CarriedPreview?
    /// Nothing new to see until the network answers: no picture yet, or a stall. A held frame (a quality switch) has its own sign.
    var waitsForPicture: Bool { carried == nil && phase.waitsForPicture(hasItem: player.currentItem != nil, frameHeld: frameHeld) }
    @ObservationIgnored private let preferences: UserDefaults
    /// Where the player's own settings are kept. A backup carries them by these names (`BackupPreferences`).
    private struct Saved {
        let maxHeight: Int, volume: Float, sponsorBlock: Bool, skips: Set<String>
        init(_ preferences: UserDefaults) {
            maxHeight = preferences.object(forKey: PreferenceKey.maxHeight) as? Int ?? 1080
            volume = (preferences.object(forKey: PreferenceKey.volume) as? NSNumber).map { min(1, max(0, $0.floatValue)) } ?? 1
            sponsorBlock = preferences.bool(forKey: PreferenceKey.sponsorBlockEnabled)
            skips = Set(preferences.stringArray(forKey: PreferenceKey.skipCategories) ?? ["sponsor"])
        }
    }
    /// A restore changed them underneath: what's here follows, or the next choice would save the old ones over the restored. The
    /// captions read theirs with each video.
    func reloadPreferences() {
        let saved = Saved(preferences)
        if maxHeight != saved.maxHeight { maxHeight = saved.maxHeight }
        if volume != saved.volume { setVolumeKeepingMute(saved.volume) }
        if sponsorBlockEnabled != saved.sponsorBlock { sponsorBlockEnabled = saved.sponsorBlock }
        if skipCategories != saved.skips { skipCategories = saved.skips }
        queueAhead.reload()
        speeds = PlaybackSpeeds(preferences)
        applyChannelRate()
    }
    var maxHeight: Int { didSet { preferences.set(maxHeight, forKey: PreferenceKey.maxHeight) } }
    /// The stream playing and all that came with it, replaced whole; nil with no item in, or a file's.
    private(set) var installed: InstalledStream? { didSet { playingTier = installed?.openingTier } }
    /// The tier on screen now, which Auto moves up and down.
    private(set) var playingTier: Int?
    var qualityTiers: [Int] { installed?.qualityTiers ?? [] }
    var premiumTiers: Set<Int> { installed?.premiumTiers ?? [] }
    var playingPremium: Bool { installed?.playingPremium == true }
    var premiumSummary: String? { installed?.premiumSummary }
    var adaptiveVariantCount: Int { installed?.variantCount ?? 1 }
    var audioChoices: [Stream.AudioChoice] { installed?.audioChoices ?? [] }
    private(set) var audioOverride: String?
    var playingAudioID: String? { audioOverride ?? installed?.requestedAudioID }
    func setAudio(_ id: String) {
        guard id != audioOverride, audioChoices.contains(where: { $0.id == id }), let url = currentURL, pipeline.requestedURL == url, player.currentItem != nil else { return }
        change { $0.choose(audio: id) }
        reopen(url, video: currentVideo, trigger: .audio, continuing: true)
    }
    /// Prefer AV1 where the hardware decodes it (about half the data at equal CPU); H.264 otherwise.
    func allowsAV1(_ url: URL) -> Bool {
        Resolver.hardwareAV1 && recovery.allowsAV1(videoID: VideoLink.videoID(in: url))
    }
    var muted = false {
        didSet {
            player.isMuted = muted
            if muted != oldValue, let carried, !carried.handedOver { carried.player.isMuted = muted }   // the sound is still that one's
            if !muted && volume == 0 { volume = 0.5 }   // unmuting a slider at zero would still be silent
        }
    }
    /// The app's own volume, on top of the system's, remembered across launches. Raising it unmutes.
    var volume: Float {
        didSet {
            applyVolume()
            preferences.set(volume, forKey: PreferenceKey.volume)
            if volume > 0 && muted && !keepsMute { muted = false }
        }
    }
    /// A loud video is turned down to the others' level (`Loudness`), under the volume you set, which stays what it says.
    @ObservationIgnored private var loudnessGain: Float = 1 { didSet { applyVolume() } }
    private func applyVolume() {
        player.volume = volume * loudnessGain
        carried?.player.volume = player.volume
    }
    @ObservationIgnored private var keepsMute = false
    private func setVolumeKeepingMute(_ level: Float) { keepsMute = true; volume = level; keepsMute = false }
    /// Up unmutes; down while muted lowers the level it'll come back at, and stays muted.
    func changeVolume(by step: Float) {
        let level = min(1, max(0, (volume * 20).rounded() / 20 + step))
        if step < 0 { setVolumeKeepingMute(level) } else { volume = level }
    }
    /// Going on through Up Next, and stopping there (`QueueAhead`).
    @ObservationIgnored private let queueAhead: QueueAhead
    var continuesQueue: Bool { get { queueAhead.continues } set { queueAhead.continues = newValue } }
    var stopsAfterThisVideo: Bool { get { queueAhead.stopsAfterThis } set { queueAhead.stopsAfterThis = newValue } }
    var stopAfterQueuedID: String? { get { queueAhead.stopsAfterID } set { queueAhead.stopsAfterID = newValue } }
    var playbackRate: Float {
        didSet {
            if !rateIsntAChoice { speeds.chose(playbackRate, for: currentVideo?.channelID) }
            player.defaultRate = playbackRate
            if wantsToPlay { if let carried, !carried.handedOver { carried.play(at: playbackRate) } else { player.rate = playbackRate } }
            updateNowPlaying(force: true)
        }
    }
    private(set) var title = "Ready when you are"
    var error: String?
    /// Leaving the watch page pauses inline playback unless the floating player, Audio Only or the setting keeps it going.
    /// Going back to browse keeps the sound going, the mini player carrying on, instead of pausing there.
    static let continueWhenLeavingKey = "continueWhenLeaving"
    private var leavingPauses: Bool { surfaces.leavingPauses(continuesWhenLeaving: preferences.bool(forKey: Self.continueWhenLeavingKey)) }

    // MARK: Where the picture is

    /// The watch page, the Floating Player, full screen and the window, and what the video layers do about each (`PlayerSurfaces`).
    @ObservationIgnored let surfaces = PlayerSurfaces()
    var floatingPlayerOpen: Bool { surfaces.floatingOpen }
    var fullScreenMode: Bool { surfaces.fullScreen }
    var playerWindowVisible: Bool { surfaces.windowVisible }
    var pictureRests: Bool { surfaces.pictureRests }
    func toggleFullScreen() { surfaces.host?.toggleFullScreen() }
    func toggleFloatingPlayer() { surfaces.floating?.toggle() }
    /// Opens the Floating Player, or brings it back if it's hidden; never sends it back to the main window.
    func showFloatingPlayer() { surfaces.floating?.show() }
    private func closeFloatingPlayer() { surfaces.floating?.close() }
    /// Closing the window leaves this playing: a picture held elsewhere, or Audio Only that's playing, as a Mac media app does after ⌘W.
    var continuesWithoutWindow: Bool { floatingPlayerOpen || (audioOnlyInstalled && wantsToPlay) }
    /// The watch page is showing. Leaving it may pause; coming back plays what leaving paused.
    var showingPlayer: Bool {
        get { surfaces.pageShows }
        set {
            let changed = surfaces.pageShows != newValue
            surfaces.pageShows = newValue
            details.visible = surfaces.watchedOnPage
            guard changed, hasSelection else { return }
            surfaces.stir()
            if !newValue { dropCarried() }
            if newValue, floatingPlayerOpen { closeFloatingPlayer() }
            // Sound alone is what browsing while listening is for.
            if wantsToPlay && leavingPauses {
                pauseForLeaving()
            } else if newValue {
                comeBack()
            }
        }
    }
    private func comeBack() {
        guard change({ $0.comeBack(hasItem: player.currentItem != nil, atEnd: itemAtEnd) }) == .play else { return }
        if player.currentItem != nil, !renewExpiredStream() { player.playImmediately(atRate: playbackRate) }
        publish()
    }
    private func pauseForLeaving() {
        saveProgress(); change { $0.leave() }; player.pause()   // the clock is read first: it can block for 10-20 ms after a pause
        publish()
    }
    func floatingPlayerChanged(open: Bool, pausing: Bool = false) {
        if open {
            surfaces.leaveFullScreen()
            surfaces.floatingOpen = true
            if hasSelection { showingPlayer = false }
            // Asking for the floating player from the paused mini player means carrying on watching.
            comeBack()
        } else {
            surfaces.floatingRests = false
            surfaces.floatingOpen = false
            if pausing && !showingPlayer && wantsToPlay && hasSelection { pauseForLeaving() }
        }
    }
    private(set) var isPlaying = false
    private(set) var videoAspectRatio: CGFloat = 16 / 9
    /// What a sponsor skip jumped over, with Undo.
    @ObservationIgnored private let skipNotice = BriefNotice<String>()
    var skippedSponsor: Bool { skipNotice.value != nil }
    var skippedLabel: String { skipNotice.value ?? "segment" }
    /// Where a video was picked up, so the resume is seen and can be undone. `fromAccount`: the account's position (`AccountResume`),
    /// since this Mac had none.
    private struct Resumed: Equatable { let position: Double; var fromAccount = false }
    @ObservationIgnored private let resumeNotice = BriefNotice<Resumed>()
    var resumedAt: Double? { resumeNotice.value?.position }
    var resumedFromAccount: Bool { resumeNotice.value?.fromAccount == true }
    /// Signed in, where the account would resume a video, as its last player answer said (`AccountPlayback`).
    @ObservationIgnored var accountStart: (String) -> Double? = { AccountPlayback.startSeconds(for: $0) }
    var sponsorBlockEnabled: Bool {
        didSet {
            preferences.set(sponsorBlockEnabled, forKey: PreferenceKey.sponsorBlockEnabled)
            if let video = sponsoredVideo { sponsors.start(videoID: video.id, duration: currentDuration) }
            else { sponsors.reset(); skipNotice.show(nil) }
        }
    }
    /// A live stream is playing (the stream, its item or its card says so): links at the current time leave the time out.
    private(set) var isLiveStream = false
    var keyboardControlsActive = false
    @ObservationIgnored private var interactionMonitor: Any?
    /// Escape on the video: goes through the app so the picture can shrink into the mini player.
    @ObservationIgnored var leaveWatchPage: (() -> Void)?
    /// Something over the window takes the keys (the cheat sheet, the palette): the video underneath doesn't hear them.
    @ObservationIgnored var overlayOpen: () -> Bool = { false }
    /// ?: the cheat sheet, from the watch page as from the grid.
    @ObservationIgnored var showShortcuts: () -> Void = {}
    /// U and /: Up Next and the search field, likewise.
    @ObservationIgnored var toggleUpNext: () -> Void = {}
    @ObservationIgnored var focusSearch: () -> Void = {}
    /// A failure only signing in gets past; true for a session that YouTube no longer takes.
    @ObservationIgnored var signIn: () -> Void = {}
    @ObservationIgnored var signedIn: () -> Bool = { PremiumSession.read() != nil }
    /// Pointer movement, clicks and keys on the video surface (reveals the controls).
    @ObservationIgnored var videoInteraction: (() -> Void)?
    /// The pointer moved or pressed over the picture, on the page or in full screen: Tab no longer holds the controls up.
    func pointerOverPicture() { if keyboardControlsActive { keyboardControlsActive = false } }
    @ObservationIgnored weak var library: PlaybackLibrary? {
        didSet {
            oldValue?.onQueueChange = nil
            library?.onQueueChange = { [weak self] in
                self?.updateNowPlaying(force: true)
                self?.queueAhead.refresh()
            }
            queueAhead.refresh()
        }
    }
    /// The brief mark in the middle of the picture confirming a key press or click: pause, skip, volume, speed.
    private(set) var bezel: PlayerBezelEvent?
    func flash(_ symbol: String, _ text: String? = nil, edge: PlayerBezelEvent.Edge = .center) { bezel = PlayerBezelEvent(symbol: symbol, text: text, edge: edge) }
    /// A two-finger sideways swipe over the picture, in progress: the scrubber and its preview show the target instead
    /// of the playhead. `lifted` once the fingers are up and the seek is on its way.
    struct GestureScrub: Equatable { var target: Double; var from: Double; var lifted = false }
    var gestureScrub: GestureScrub?
    /// The volume level is over the picture: a moment, after a scroll, a key or M (`VolumeHUD`).
    @ObservationIgnored private let volumeNotice = BriefNotice<Bool>(lasting: .milliseconds(900))
    var volumeShows: Bool { volumeNotice.value == true }
    func showVolume() { volumeNotice.show(true) }
    /// Made with the first video: it registers the media keys and Control Center's handlers, which do nothing with no video,
    /// and launch made it with nothing selected (the player's first state, a queue load).
    @ObservationIgnored private var nowPlayingCenter: NowPlaying?
    /// Off in tests, which shouldn't take the media keys from whatever you're listening to.
    @ObservationIgnored private let takesMediaKeys: Bool
    private func updateNowPlaying(force: Bool = false) {
        guard takesMediaKeys, hasSelection || nowPlayingCenter != nil else { return }
        let center = nowPlayingCenter ?? NowPlaying(model: self)
        nowPlayingCenter = center
        center.update(force: force)
    }
    /// The open in flight: its ticket, task and resolver, the video it asked for, and what's kept between opens (`OpenPipeline`).
    @ObservationIgnored private let pipeline = OpenPipeline()
    /// What's watched on the installed item, for as long as it's installed (`PlayerItemObservers`).
    @ObservationIgnored private var itemObservers: PlayerItemObservers?
    @ObservationIgnored private var playbackObservation: NSKeyValueObservation?
    @ObservationIgnored private var rateObservation: NSObjectProtocol?
    /// The recoveries each video has had, AV1's failures, the item that failed, and what waits for the network or out of a
    /// stall (`PlaybackRecovery`). `cancelResolution` lets go of the waiting.
    @ObservationIgnored private let recovery: PlaybackRecovery
    @ObservationIgnored private var sessionObserver: NSObjectProtocol?
    /// Renewed by every open, a switch or a recovery included, and by Stop and a file (`OpenTicket`); views key on it.
    var selectionID: UUID { pipeline.ticket.selectionID }
    /// Moves on with each thing a person chooses: a video, the next one, a playlist, or to close the player. Not with where Up Next or a
    /// recovery goes by itself. A playlist that took a while to read sees by it that something else was chosen since.
    @ObservationIgnored private(set) var choice = 0
    @discardableResult func noteChoice() -> Int { choice &+= 1; return choice }
    /// The length YouTube gave, or a file's card, for while the item doesn't know its own.
    private var currentDuration: Double? { installed.map(\.stream.duration) ?? currentVideo?.duration }
    @ObservationIgnored private var mediaResources: ManifestServer.Served?
    var readyForStageHandoff: Bool {
        PlayerFacts.readyForStageHandoff(hasDisplayFrame: hasDisplayFrame, seeking: seeking, loading: loading, audioOnlyInstalled: audioOnlyInstalled)
    }
    /// Where the seek on its way is going: where playback is, for everything that asks, until it lands.
    var seekTarget: Double? { state.seek.target }
    let startup = StartupTrace()
    @ObservationIgnored private lazy var startupProbe = StartupProbe(startup, player: player)
    /// Sponsor segments of the current video, for the scrubber.
    private(set) var sponsorSpans: [SponsorSpan] = []
    private(set) var communityMarks = CommunityMarks.none
    /// What the scrubber and the time show: the creator's, or else SponsorBlock's.
    var chapters: VideoChapters { communityMarks.chapters(preferring: info?.chapters) }
    /// What gets skipped. "sponsor" alone unless you add more in Settings.
    var skipCategories: Set<String> {
        didSet {
            preferences.set(skipCategories.sorted(), forKey: PreferenceKey.skipCategories)
            // Undo choices are per merged range, and these ranges just changed.
            if let video = sponsoredVideo { sponsors.reset(keepingMarks: true); sponsors.start(videoID: video.id, duration: currentDuration) }
        }
    }
    /// The video to ask SponsorBlock about: none with it off, or for a file.
    private var sponsoredVideo: FeedVideo? { sponsorBlockEnabled && currentURL?.isFileURL != true ? currentVideo : nil }
    @ObservationIgnored private lazy var sponsors: SponsorBlock = {
        let block = SponsorBlock(player: player, seek: { [weak self] seconds, completion in
            guard let self else { return }
            let landing = self.loop.landing(skippingFrom: self.seekTarget ?? self.player.currentTime().seconds, to: seconds)
            self.seek(to: landing, keepingRewindCaptions: self.captions.rewindLasts(to: landing), completion: completion)
        }) { [weak self] label in self?.skipNotice.show(label) }
        block.categories = { [weak self] in self?.skipCategories ?? ["sponsor"] }
        block.position = { [weak self] in self.map { $0.seekTarget ?? $0.player.currentTime().seconds } ?? .nan }
        block.keepsPlaying = { [weak self] segment in self?.loop.keepsPlaying(segment) ?? false }
        block.spansChanged = { [weak self] spans in if self?.sponsorSpans != spans { self?.sponsorSpans = spans } }
        block.marksChanged = { [weak self] marks in if self?.communityMarks != marks { self?.communityMarks = marks } }
        return block
    }()
    /// Only ever on request. An ordinary seek, so a loop and the skips treat it as one.
    func jumpToHighlight() {
        guard let highlight = communityMarks.highlight, player.currentItem != nil else { return }
        seek(to: highlight)
        flash("flag.fill", "Highlight")
    }
    /// The previous or next chapter (see `VideoChapters.navigationTarget`). False when there's no such chapter.
    func jumpChapter(forward: Bool) -> Bool {
        guard player.currentItem != nil,
              let target = chapters.navigationTarget(from: seekTarget ?? player.currentTime().seconds, forward: forward) else { return false }
        seek(to: target)
        return true
    }

    /// The chapter title under the playhead, for the jump's confirmation.
    var chapterTitleAtPlayhead: String? {
        chapters.index(at: seekTarget ?? player.currentTime().seconds).map { chapters.chapters[$0].title }
    }

    init(details: WatchDetails? = nil, streamLoader: (@MainActor (URL) async throws -> Stream)? = nil, watchReports: WatchReporter? = nil,
         recovery: PlaybackRecovery? = nil, sessions: NotificationCenter = .default, preferences: UserDefaults = .standard, takesMediaKeys: Bool = true) {
        let speeds = PlaybackSpeeds(preferences), saved = Saved(preferences)
        self.preferences = preferences; self.speeds = speeds; queueAhead = QueueAhead(preferences)
        maxHeight = saved.maxHeight; volume = saved.volume; playbackRate = speeds.usual
        sponsorBlockEnabled = saved.sponsorBlock; skipCategories = saved.skips
        self.recovery = recovery ?? PlaybackRecovery()
        self.details = details ?? WatchDetails(); self.streamLoader = streamLoader; self.takesMediaKeys = takesMediaKeys
        self.watchReports = watchReports ?? WatchReporter()
        self.details.channelNamed = { [weak self] id, title in self?.nameChannel(title, of: id) }
        surfaces.listening = { [weak self] in self?.audioOnlyInstalled == true }
        surfaces.pictureIsStill = { [weak self] in self.map { $0.pictureIsStill($0.facts()) } ?? false }
        surfaces.goesElsewhere = { [weak self] in self?.dropCarried() }
        surfaces.settled = { [weak self] in
            guard let self else { return }
            self.details.visible = surfaces.watchedOnPage
            player.preventsDisplaySleepDuringVideoPlayback = surfaces.pictureNeeded   // listening with the window hidden shouldn't hold the display awake
        }
        queueAhead.facts = { [weak self] in self?.queueFacts() ?? .init() }
        queueAhead.prepare = { [weak self] in self?.prefetch($0, intent: .queue) != nil }
        // Tab keeps the controls up for keyboard navigation; the next click or pointer move on the video ends that.
        interactionMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.showingPlayer else { return }
                let active = event.type == .keyDown && (event.keyCode == GridKey.Code.tab || self.keyboardControlsActive)
                if self.keyboardControlsActive != active { self.keyboardControlsActive = active }
            }
            return event
        }
        sessionObserver = sessions.addObserver(forName: .sessionChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessionChanging = true; self?.stop(); self?.sessionChanging = false }
        }
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            powerObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyPowerCap() }
            })
        }
        // Items are loopback HLS manifests (ManifestServer), which an AirPlay receiver can't fetch; AirPlay audio routes still work.
        player.allowsExternalPlayback = false
        player.automaticallyWaitsToMinimizeStalling = true
        // The app draws captions itself (`CaptionPlayback`). Left to the system, a live stream's own could come on by themselves.
        player.appliesMediaSelectionCriteriaAutomatically = false
        player.preventsDisplaySleepDuringVideoPlayback = true
        player.volume = volume
        player.defaultRate = playbackRate
        playbackObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let item = player.currentItem
            let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? player.reasonForWaitingToPlay?.rawValue : nil
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                if let waiting {
                    self.startup.noteWait(waiting)
                    // Tracks that end apart leave AVPlayer waiting for good on the last frame: that's the end.
                    if let item, PlaybackEnd.stalledAtLastFrame(time: item.currentTime().seconds, duration: item.duration.seconds) { self.itemReachedEnd(item) }
                }
                self.publish()
                self.noteStallChange()
            }
        }
        let reasonKey = AVPlayer.rateDidChangeReasonKey
        rateObservation = NotificationCenter.default.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main) { [weak self] note in
            let reason = note.userInfo?[reasonKey] as? String
            MainActor.assumeIsolated {
                guard let self, self.player.currentItem != nil, reason == AVPlayer.RateDidChangeReason.setRateCalled.rawValue else { return }
                let playing = self.player.rate > 0
                switch self.change({ $0.rateSet(playing: playing, atEnd: self.itemAtEnd) }) {
                case .pause: self.saveProgress()
                case .restart: self.seek(to: 0)
                case .play, .none: break
                }
                self.publish()
            }
        }
    }

    @ObservationIgnored private var powerObservers: [NSObjectProtocol] = []
    /// Low Power Mode or a hot Mac: adaptive playback stops climbing above 1080p, without reopening the video. After it, up to the
    /// stream's own ceiling again.
    private func applyPowerCap() {
        let process = ProcessInfo.processInfo
        let constrained = process.isLowPowerModeEnabled || process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        guard let ceiling = installed?.ceiling else { return }
        let cap = VideoQuality.ceiling(width: ceiling.width, height: ceiling.height, constrained: constrained)
        player.currentItem?.preferredMaximumResolution = CGSize(width: cap.width, height: cap.height)
    }

    /// What the player is doing now, as one snapshot (`PlayerFacts`): AVPlayer's item, status and wait, and the model's own state.
    /// No clock reads: right after a pause one can block for 10-20 ms.
    private func facts() -> PlayerFacts {
        var facts = PlayerFacts(state)
        if let item = player.currentItem {
            let status = item.status
            facts.hasItem = true; facts.itemReady = status == .readyToPlay; facts.itemFailed = status == .failed || item === recovery.failedItem
        }
        switch player.timeControlStatus {
        case .playing: facts.av = .playing
        case .waitingToPlayAtSpecifiedRate: facts.av = .waiting(Self.waiting(player.reasonForWaitingToPlay))
        default: facts.av = .paused
        }
        return facts
    }

    private static func waiting(_ reason: AVPlayer.WaitingReason?) -> PlayerFacts.Waiting? {
        guard let reason else { return nil }
        if reason == .toMinimizeStalls { return .minimizeStalls }
        if reason == .evaluatingBufferingRate { return .evaluatingRate }
        return .other
    }

    /// Brings what views read up to date with the player: the phase (`PlayerPhase.derive`), playing or not, and what follows
    /// from them (watch reporting, history, Now Playing). Writes only what changed.
    private func publish() {
        let facts = facts()
        let playing = facts.av == .playing
        if isPlaying != playing { isPlaying = playing; itemObservers?.bufferWidening?.playing = playing }
        watchReports.sync(playing: playing && !facts.seeking, wanted: facts.wantsToPlay, position: player.currentTime().seconds)
        let next = facts.phase
        if phase != next { phase = next }
        if playing && facts.wantsToPlay && !facts.seeking && !state.watchRecorded,
           facts.itemReady, let video = currentVideo, let library {
            change { $0.recordWatch() }
            let seconds = player.currentTime().seconds
            library.recordWatch(video, seconds: seconds.isFinite ? max(0, seconds) : 0, settled: false)
        }
        if playing, facts.itemReady, let item = player.currentItem {
            startup.record("playing", of: item)
            if warmingAudio { warmingAudio = false; AudioWarmup.end() }
        }
        if hasSelection || phase == .idle { updateNowPlaying() }
        surfaces.restLater(pictureIsStill: pictureIsStill(facts))
        assert(!frameHeld || player.currentItem != nil, "A frame is held only over an item going in")
    }

    func openVideo(_ video: FeedVideo, revealPlayer: Bool = true, trigger: OpenTrigger = .user, startAt: Double? = nil, preview: CarriedPreview? = nil, origin: StartOrigin = StartOrigin()) {
        if trigger == .user { noteChoice() }
        if isUp(video.id) {
            if revealPlayer && !floatingPlayerOpen { showingPlayer = true }
            if trigger == .queue { playAgain(video.id) } else if let startAt { seek(to: startAt) }
            preview?.stop()
            return
        }
        startOpen(video.url.absoluteString, video: video, revealPlayer: revealPlayer, trigger: trigger, startAt: startAt, preview: preview, origin: origin, continuing: false)
    }

    /// Next, and what comes next is what plays: put in Up Next to be seen again. It leaves there and starts over, as another watch.
    private func playAgain(_ id: String) {
        library?.confirmQueuedPlayback(id: id)
        watchReports.ended(position: player.currentTime().seconds)
        change { $0.play() }
        startOver()
    }

    /// This video is in and fine: neither over nor failed, with nothing opening over it. Asked for again by hand, it's only shown.
    private func isUp(_ id: String?) -> Bool {
        id != nil && currentVideo?.id == id && player.currentItem?.status == .readyToPlay && !itemIsFailed && !state.ended && !loading
    }

    // MARK: Listening

    /// Audio only is wanted: from now on, and for the queue, until turned off. Not remembered across launches.
    private(set) var audioOnly = false
    /// The item playing has no picture. Differs from the wish above while a switch is on its way.
    private(set) var audioOnlyInstalled = false { didSet { if audioOnlyInstalled != oldValue { if audioOnlyInstalled { closeFloatingPlayer() }; surfaces.changed() } } }

    /// Swaps the stream underneath at the same position, like a quality change.
    func setAudioOnly(_ on: Bool) {
        guard on != audioOnly else { return }
        change { $0.choose(listening: on) }
        guard let url = currentURL, pipeline.requestedURL == url, player.currentItem != nil else { return }   // the next open picks it up
        if on {
            if fullScreenMode { toggleFullScreen() }
            closeFloatingPlayer()
        }
        reopen(url, video: currentVideo, revealPlayer: !on || showingPlayer, trigger: .listening, continuing: true)
    }

    /// `patience`: how long to wait for the files' indexes.
    private func prepareMedia(_ stream: Stream, patience: TimeInterval) async throws -> PreparedMedia {
        let sound = audioOnly ? stream.listeningAudio : nil
        let prepared = if let sound { try await NativeMedia.audioOnlyItem(sound, duration: stream.duration) }
            else { try await NativeMedia.item(for: stream, adaptive: qualityOverride == nil, patience: patience) }
        // Audio Only was switched while it was made: once more, as it's wanted now.
        guard (audioOnly && stream.listeningAudio != nil) == (sound != nil) else { return try await prepareMedia(stream, patience: patience) }
        return prepared
    }

    // MARK: A-B loop

    /// The section repeating in this video, kept through a quality switch and dropped with the video.
    private(set) var loop = ABLoop()
    @ObservationIgnored private var loopBoundary: Any?

    /// R on the video: start, end, off.
    func markLoop() {
        let time = seekTarget ?? player.currentTime().seconds
        loop.mark(at: time)
        applyLoop()
        if let range = loop.range { flash("repeat", PlaybackTime.format(range.lowerBound) + " – " + PlaybackTime.format(range.upperBound)) }
        else if let start = loop.start { flash("repeat", PlaybackTime.format(start) + " –") }
        else { flash("repeat", "Off") }
    }
    func setLoopStart(_ seconds: Double) { loop.setStart(seconds); applyLoop() }
    func setLoopEnd(_ seconds: Double) { loop.setEnd(seconds); applyLoop() }
    func clearLoop() { loop = ABLoop(); applyLoop() }

    /// One boundary observer at the end of the section; seeking elsewhere is free, and past the end it stops looping.
    private func applyLoop() {
        if let loopBoundary { player.removeTimeObserver(loopBoundary); self.loopBoundary = nil }
        guard let range = loop.range else { return }
        loopBoundary = player.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: range.upperBound, preferredTimescale: 600))], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.wrapLoop() }
        }
        // The end was just set at or before where playback is.
        if player.currentTime().seconds >= range.upperBound { wrapLoop() }
    }

    private func wrapLoop() {
        guard let range = loop.range, player.currentItem != nil else { return }
        seek(to: range.lowerBound)
    }

    /// Switches the current video to a fixed quality, or nil for native adaptation up to Settings' ceiling.
    func setQuality(_ height: Int?) {
        guard height != qualityOverride, !audioOnlyInstalled, let url = currentURL, pipeline.requestedURL == url, player.currentItem != nil,
              !qualityTiers.isEmpty else { return }
        change { $0.choose(quality: height) }
        // Even at the same displayed resolution, Auto and fixed quality need different manifests.
        reopen(url, video: currentVideo, trigger: .quality, continuing: true)
    }

    // MARK: Opening a video

    /// Where the video is: where a seek on its way is going, or else the player's clock.
    private var place: Double { state.seek.carryPosition(current: player.currentTime().seconds) }

    func saveProgress(completed: Bool = false, settled: Bool = true) {
        guard let video = currentVideo, let item = player.currentItem else { return }
        // A live stream goes in history at its start: a position in a moving window is nothing to resume to later. An item still
        // loading has no length either, and hasn't reached its resume position: what's saved already stands.
        if item.duration.isIndefinite {
            if item.status == .readyToPlay { library?.recordWatch(video, seconds: 0, settled: false) }
            return
        }
        let seconds = place
        guard seconds.isFinite, seconds >= 1 || completed else { return }
        // Stopped there by a failure, not by the person: near the end, that isn't watched.
        library?.recordWatch(video, seconds: seconds, completed: completed, settled: settled && !itemIsFailed)
    }

    /// Opens a video this app already holds again, for a switch or a recovery rather than a person's choice. `continuing`: it
    /// carries on the installed item (its position, play or pause, its frame held over the swap), as a switch does.
    /// `recoveryReason`: what led to a network recovery (a stream that couldn't be prepared, a playing item that failed with its
    /// last error codes, the network back or a stall), for the startup log.
    private func reopen(_ url: URL, video: FeedVideo?, revealPlayer: Bool = true, trigger: OpenTrigger, continuing: Bool, recoveryReason: String? = nil) {
        startOpen(url.absoluteString, video: video, revealPlayer: revealPlayer, trigger: trigger,
                  startAt: startAskedFor(url), continuing: continuing, recoveryReason: recoveryReason)
    }

    /// The start this video was asked for with, while it still holds (`OpenPlan.reopenStart`).
    private func startAskedFor(_ url: URL) -> Double? {
        OpenPlan.reopenStart(url, currentURL: currentURL, hasItem: player.currentItem != nil, openingStart: pipeline.openingStart)
    }

    /// The same open again, after it failed: what it asked for still holds, its start and the play or pause it answers to. The page was
    /// shown the first time, and may have been left since.
    private func openAgain(_ request: OpenRequest, trigger: OpenTrigger, recoveryReason: String? = nil, answering revision: UInt64? = nil) {
        startOpen(request.url.absoluteString, video: request.video, revealPlayer: false, trigger: trigger,
                  startAt: request.linkStart, continuing: request.switching, recoveryReason: recoveryReason,
                  answering: revision ?? request.revision, fromQueue: request.fromQueue)
    }

    func open(_ text: String, video: FeedVideo? = nil, revealPlayer: Bool = true, trigger: OpenTrigger = .user, startAt: Double? = nil) {
        if trigger == .user { noteChoice() }
        startOpen(text, video: video, revealPlayer: revealPlayer, trigger: trigger, startAt: startAt, continuing: false)
    }

    private func startOpen(_ text: String, video: FeedVideo?, revealPlayer: Bool, trigger: OpenTrigger, startAt: Double?, preview: CarriedPreview? = nil,
                           origin: StartOrigin = StartOrigin(), continuing: Bool, recoveryReason: String? = nil, answering: UInt64? = nil,
                           fromQueue: Bool = false) {
        guard let url = VideoLink.canonicalURL(text) else { preview?.stop(); error = "Enter a YouTube video link or video ID. Shorts links are disabled."; return }
        let plan = OpenPlan.make(trigger: trigger, continuing: continuing, switchUnderway: switchingQuality, url: url, currentURL: currentURL,
                                 hasItem: player.currentItem != nil, sameVideoReady: isUp(VideoLink.videoID(in: url)),
                                 linkTime: startAt ?? VideoLink.startTime(text), floatingOpen: floatingPlayerOpen)
        let resolve: OpenPlan.Resolve
        switch plan {
        case .seekInPlace(let position):
            // A link to the video already playing only moves to its time.
            preview?.stop()
            if let currentVideo { openVideo(currentVideo, revealPlayer: revealPlayer, startAt: position) }
            return
        case .resolve(let plan): resolve = plan
        }
        AudioWarmup.begin(); warmingAudio = true
        if trigger.keepsOpeningStart { pipeline.openingStart = (startAt ?? VideoLink.startTime(text)).map { (url, $0) } }
        let switching = resolve.switching, revision = takeSelection(of: url, resolve) ?? answering
        if let preview { carry(preview, video) }
        beginStartup(origin, trigger: trigger, recoveryReason: recoveryReason)
        showOpening(url, video: video, revealPlayer: revealPlayer)
        let request = makeOpenRequest(url, text: text, video: video, trigger: trigger, startAt: startAt, switching: switching, revision: revision,
                                      fromQueue: fromQueue || trigger == .queue)
        pipeline.start { await self.load(request) }   // up to its first suspension now, before the watch page renders
    }

    /// Takes the player for this open, as its plan says: any earlier open stops, and a different video lets go of what belonged
    /// to the old one. Returns the selection revision this open answers to, if it has one of its own.
    private func takeSelection(of url: URL, _ plan: OpenPlan.Resolve) -> UInt64? {
        cancelResolution()
        // What the playing video has, before the new one's defaults replace it. A click after a click that's still opening finds those.
        if plan.keepsFloatingSelection, let currentURL, pipeline.requestedURL == currentURL || pipeline.keptSelection?.url != currentURL {
            pipeline.keptSelection = (currentURL, qualityOverride, audioOverride)
        }
        change { $0.take(switching: plan.switching, newVideo: plan.newVideo) }; pipeline.requestedURL = url
        if plan.newVideo {
            // A two-finger scrub left half-done (its fingers' end never came) isn't the next video's.
            if gestureScrub != nil { gestureScrub = nil }
            endCarried(); clearLoop()
        }
        if plan.forgetsRecoveries { recovery.forgetRecoveries() }
        // Switching videos clears the old one at once instead of leaving its frame and details up while the
        // new one resolves. The floating player keeps playing until the switch, so its window never goes blank.
        if plan.releasesItem { releaseCurrentItem(preservingPreparationFor: url) }
        return change { $0.request(plan.revision) }
    }

    /// Starts this open's startup trace with what led to it.
    private func beginStartup(_ origin: StartOrigin, trigger: OpenTrigger, recoveryReason: String?) {
        beginStartup(path: "", inputTime: origin.inputTime)
        startup.details["trigger"] = trigger.rawValue
        // Why a recovery started, for the startup log (no IDs or URLs).
        if trigger == .networkRecovery, let recoveryReason { startup.details["recovery_reason"] = recoveryReason }
        if let position = origin.hoverPreviewPosition { startup.details["hover_preview_position"] = position }
        if let hovered = origin.hoverSeconds { startup.details["feed_hover_seconds"] = hovered }
        if let lead = origin.pressLeadSeconds { startup.details["press_preparation_lead_seconds"] = lead }
    }

    private func beginStartup(path: String, inputTime: TimeInterval? = nil) {
        startup.begin(path: path, inputTime: inputTime)
        startupProbe.begin(onStage: !surfaces.elsewhere)
    }

    /// The player says it's opening this video straight away, before anything resolves.
    private func showOpening(_ url: URL, video: FeedVideo?, revealPlayer: Bool) {
        change { $0.opening() }; pendingTitle = video?.title ?? "video"; error = nil; pipeline.failedSelection = nil
        if revealPlayer && !floatingPlayerOpen { showingPlayer = true }
        if player.currentItem == nil {
            currentURL = url; currentVideo = video
            isLiveStream = video?.live == true && video?.duration == nil
            title = video?.title ?? "Opening video…"
        }
        publish()
    }

    /// Fixes what this open asked for, under the current ticket. The new resolver is the pipeline's, so cancelling stops it, and
    /// a stream prefetched for this video is claimed for it.
    private func makeOpenRequest(_ url: URL, text: String, video: FeedVideo?, trigger: OpenTrigger, startAt: Double?,
                                 switching: Bool, revision: UInt64?, fromQueue: Bool) -> OpenRequest {
        let height = qualityOverride ?? maxHeight, resolver = pipeline.makeResolver(), av1 = allowsAV1(url)
        let linkStart = startAt ?? VideoLink.startTime(text)   // a shared link's timestamp wins over the saved position
        let selection = OpenSelection(url: url, video: video, av1: av1, linkStart: linkStart, switching: switching, revision: revision, ticket: pipeline.ticket)
        let releasePrefetch = switching ? nil : PlaybackPrefetch.claimForPlayback(
            Resolver.playbackCacheKey(url, height: height, av1: av1)
        )
        return OpenRequest(selection: selection, trigger: trigger, height: height, resolver: resolver, fromQueue: fromQueue,
                           releasePrefetch: releasePrefetch)
    }

    /// The open's work from its task: resolve, prepare and install, or recover from the failure. Only the open still
    /// current gets to the end, where loading stops.
    private func load(_ request: OpenRequest) async {
        var progress = OpenProgress()
        defer { request.releasePrefetch?() }
        do {
            guard try await loadStream(request, &progress) else { return }
        } catch {
            guard handleOpenFailure(error, request, progress) else { return }
        }
        guard pipeline.isCurrent(request.ticket) else { return }
        openEnded()
    }

    private func openEnded() {
        change { $0.openEnded() }; pendingTitle = nil; pipeline.finished()
        publish()
        noteStallChange()
    }

    /// Resolves the stream, prepares its item and installs it. False when a newer open took over.
    private func loadStream(_ request: OpenRequest, _ progress: inout OpenProgress) async throws -> Bool {
        startup.record("task_started")
        let resolution = try await resolveStream(request)
        let height = request.height, av1 = request.av1
        var stream = resolution.stream
        if let audioOverride, let selected = stream.selecting(height: height, av1: av1, audioID: audioOverride) { stream = selected }
        guard !Task.isCancelled, pipeline.isCurrent(request.ticket) else { return false }
        noteResolved(stream, source: resolution.source, request, &progress)
        guard let prepared = try await prepareItem(&stream, source: resolution.source, request, &progress) else { return false }
        guard !Task.isCancelled, pipeline.isCurrent(request.ticket) else { return false }
        adopt(stream, prepared, for: request.selection)
        return true
    }

    /// The stream for this open: picked from the one already resolved for a switch, or resolved afresh.
    private func resolveStream(_ request: OpenRequest) async throws -> Resolution {
        if request.switching, !request.trigger.isRecovery, let local = installed?.stream.selecting(height: request.height, av1: request.av1, audioID: audioOverride) {
            return (stream: local, source: .cache)
        } else if let streamLoader {
            return (stream: try await streamLoader(request.url), source: .resolved)
        } else {
            return try await request.resolver.playbackWithSource(request.url, height: request.height, av1: request.av1)
        }
    }

    /// Records the resolved stream in the startup trace and takes what the player needs from it before there is an item.
    private func noteResolved(_ stream: Stream, source: Resolver.PlaybackSource, _ request: OpenRequest, _ progress: inout OpenProgress) {
        startup.details["resolution"] = source.rawValue
        if !request.resolver.playbackTimings.isEmpty { startup.details["resolver_timing"] = request.resolver.playbackTimings }
        if PremiumSession.devFlag("--trace-resolver-requests") {
            startup.details["caption_tracks"] = stream.captionTracks.count
            startup.details["storyboard_sheets"] = stream.storyboard?.sheets.count ?? 0
        }
        startup.details["index_at_resolution"] = IndexedMedia.startupIndexState(stream)
        startup.indexReads = { IndexedMedia.reads(for: stream) }
        progress.codec = stream.vcodec ?? ""
        startup.path = "preparing"   // the prepared item says how it plays
        noteFormats(stream)
        startup.record("resolved")
        pendingTitle = stream.title(orOpenedAs: pendingTitle)
    }

    /// For the startup log, where losing Premium's formats would show.
    private func noteFormats(_ stream: Stream) {
        startup.media = ["video_codec": stream.vcodec ?? "unknown", "audio_codec": stream.acodec ?? "unknown",
                        "audio_format": stream.requested_formats?.first { $0.vcodec == "none" }?.format_id ?? "unknown",
                        "video_format": stream.requested_formats?.first { $0.vcodec != "none" }?.format_id ?? "unknown",
                        "fps": stream.fps ?? 0, "width": stream.width ?? 0, "height": stream.height ?? 0]
    }

    /// Prepares the stream's item, resolving once more when a reused stream can't be prepared, and when a source's files are refused
    /// (`refusals` so far): the next source answers then. Nil when a newer open took over.
    private func prepareItem(_ stream: inout Stream, source: Resolver.PlaybackSource,
                             _ request: OpenRequest, _ progress: inout OpenProgress, refusals: Int = 0) async throws -> PreparedMedia? {
        let url = request.url, height = request.height, av1 = request.av1, resolver = request.resolver
        // Slow servers are given up on early while there's another try to come. The last one, or the only one, as over a picture that
        // plays on, waits as long as a read may take.
        let patience = recovery.canClaim(url.absoluteString) && failureFacts(request).waitsForNetwork ? IndexedMedia.startLimit : IndexedMedia.readLimit
        do { return try await prepareMedia(stream, patience: patience) }
        catch where !(error is CancellationError) && !FailureMessage.isConnectionFailure(error) {
            // One size refused while another plays isn't its source's doing.
            let refused = refusals < 2 && error as? FragmentIndex.Failure == .refused && (!request.switching || request.trigger.isRecovery)
                && NativePremium.refusedAtStart(stream)
            guard refused || source.reusesStream else { throw error }
            try Task.checkCancellation()
            guard pipeline.isCurrent(request.ticket) else { return nil }
            Resolver.evictPlayback(url, height: height, av1: av1)
            if refused { startup.details["refused_source"] = stream.source } else {
                // Cached and joined streams may have expired or be bound to a previous network.
                startup.details["reuse_failed"] = true
                recovery.noteRecovery(url.absoluteString)
            }
            startup.record("reuse_retry_started")
            stream = try await resolver.playback(url, height: height, av1: av1)
            try Task.checkCancellation()
            guard pipeline.isCurrent(request.ticket) else { return nil }
            if !resolver.playbackTimings.isEmpty { startup.details["resolver_timing"] = resolver.playbackTimings }
            startup.record("reuse_retry_resolved")
            if let audioOverride, let selected = stream.selecting(height: height, av1: av1, audioID: audioOverride) { stream = selected }
            progress.codec = stream.vcodec ?? ""
            noteFormats(stream)
            return try await prepareItem(&stream, source: .resolved, request, &progress, refusals: refused ? refusals + 1 : refusals)
        }
    }

    /// What's in can't play on: it failed, or its addresses ran out.
    private var itemIsFailed: Bool { player.currentItem.map { $0 === recovery.failedItem } == true }

    /// What a failure of this open would find the player doing (`FailureRoute.open`).
    private func failureFacts(_ request: OpenRequest) -> FailureRoute.OpenFailure {
        var facts = FailureRoute.OpenFailure()
        facts.switching = request.switching
        facts.keptSelectionPlaysOn = pipeline.keptSelection.map { $0.url == currentURL && $0.url != request.url } == true && player.currentItem != nil
        facts.hasItem = player.currentItem != nil
        facts.itemIsFailed = itemIsFailed
        facts.ended = state.ended; facts.wantsToPlay = wantsToPlay; facts.queue = request.fromQueue
        facts.superseded = request.revision != state.intent.revision
        return facts
    }

    /// A failed open retries with H.264, resolves once more, or waits for the network, and otherwise says why.
    /// False when the open doesn't end here: a newer one took over, a retry replaced it, or the network is asked first.
    private func handleOpenFailure(_ error: Error, _ request: OpenRequest, _ progress: OpenProgress) -> Bool {
        let url = request.url, video = request.video, resolvedCodec = progress.codec
        guard !Task.isCancelled, pipeline.isCurrent(request.ticket) else { return false }
        change { $0.openFailed() }
        if case .lengths(let picture, let sound)? = error as? IndexedPlaylists.Failure {
            startup.details["mismatched_lengths"] = ["picture": picture, "sound": sound]
        }
        var failure = failureFacts(request)
        failure.decoding = PlaybackRecovery.isDecodeFailure(error)
        failure.av1Retryable = recovery.canRetryWithoutAV1(codec: resolvedCodec, url: url)
        failure.connectionFailure = FailureMessage.isConnectionFailure(error)
        failure.refused = FailureMessage.Kind(message: FailureMessage.summary(error.localizedDescription)).videoSpecific
        failure.resolved = !resolvedCodec.isEmpty
        let route = FailureRoute.open(failure, claimable: recovery.canClaim(url.absoluteString))
        if !request.resolver.playbackTimings.isEmpty { startup.details["resolver_timing"] = request.resolver.playbackTimings }
        switch route {
        case .retryWithoutAV1:
            // An AV1 stream that resolved but could not be prepared: this video retries once with H.264.
            giveUpAV1(url)
            openAgain(request, trigger: .codecFallback)
            return false
        case .reresolve:
            recovery.noteRecovery(url.absoluteString)
            evictStream(url, height: request.height)
            openAgain(request, trigger: .networkRecovery, recoveryReason: "prepare: " + FailureMessage.logReason(error.localizedDescription))
            return false
        case .show(let shown):
            showOpenFailure(error, unreachable: !failure.decoding && failure.connectionFailure, shown, url: url, video: video)
            return true
        case .waitForNetwork(let shown):
            // Still opening until the answer, which takes milliseconds.
            waitForNetwork(url, video: video, again: request) { [weak self] in
                self?.showOpenFailure(error, unreachable: true, shown, url: url, video: video)
                self?.openEnded()
            }
            return false
        }
    }

    /// An open's failure on screen, and what goes with it (`FailureRoute.Shown`): the menus rolled back or given back, and a
    /// failed item paused.
    private func showOpenFailure(_ error: Error, unreachable: Bool, _ shown: FailureRoute.Shown, url: URL, video: FeedVideo?) {
        var description = unreachable ? FailureMessage.unreachable : error.localizedDescription
        // The helper's "requires payment" names no one; the card knows whose broadcast it is.
        if !unreachable, case let said = FailureMessage.summary(description), FailureMessage.Kind(message: said) == .paid {
            description = FailureMessage.naming(said, channel: video?.channelTitle, live: video?.live == true)
        }
        let summary = FailureMessage.summary(description, signedIn: signedIn())
        if change({ $0.showOpenFailure(summary, shown, hasItem: player.currentItem != nil) }) == .pause { player.pause() }
        // Another video's click failed while this one plays on: it has its selection back.
        if shown.restoresKept, let kept = pipeline.keptSelection {
            pipeline.requestedURL = kept.url; change { $0.choose(quality: kept.quality); $0.choose(audio: kept.audio) }
            pipeline.keptSelection = nil
        }
        startup.fail(description)
        self.error = summary
        pipeline.failedSelection = (url, video)
        // The stage says what went wrong; the title under it stays the video's, or nothing when it isn't known.
        if player.currentItem == nil { title = video?.title ?? "" }
        if playbackFailure != nil { endCarried() }
        if let video, FailureMessage.Kind(message: summary).videoSpecific { library?.noteRefused(id: video.id) }
        // Up Next goes on past it, unless that's the one to stop after.
        if shown.goesOn, let video, !queueAhead.stops(at: video.id), let next = library?.nextVideo {
            openVideo(next, revealPlayer: false, trigger: .queue)
            if self.error == nil { self.error = FailureMessage.skipped(DockMenu.short(video.title), because: summary) }
        }
    }

    private typealias Resolution = (stream: Stream, source: Resolver.PlaybackSource)

    /// The stream is ready: it becomes the current video and its item goes in, in one turn, with nothing to wait for.
    private func adopt(_ stream: Stream, _ prepared: PreparedMedia, for selection: OpenSelection) {
        let switching = selection.switching, incoming = InstalledStream(stream, prepared, av1: selection.av1)
        startup.path = prepared.path
        startup.details["adaptive_variants"] = prepared.variantCount
        startup.details["quality_mode"] = qualityOverride == nil ? "auto" : "fixed"
        startup.record("prepared")
        saveProgress(settled: !switching)   // a switch carries on: near the end, that isn't stopping there
        if !switching { watchLeft() }   // the floating player holds the last video until now
        sponsors.stop(preservingChoices: switching); skipNotice.show(nil)
        currentURL = selection.url; title = stream.title(orOpenedAs: selection.video?.title)
        let id = VideoLink.videoID(in: selection.url), video = selection.video
        // Live by the answer itself (a live manifest, no duration); a card's LIVE only while the answer has no duration either,
        // since a stream that has ended plays as a video.
        let live = stream.isLiveManifest || (stream.duration == nil && video?.live == true)
        let resolvedChannel = stream.channel_id.flatMap { Channel.isValidID($0) ? $0 : nil } ?? ""
        // What the card said, and the stream's word where it knows better or the card said nothing.
        currentVideo = id.map { id in
            var opened = video ?? FeedVideo(id: id, title: title, channelID: "", channelTitle: "", duration: nil, timestamp: nil)
            opened.title = title; opened.live = live
            if let duration = stream.duration { opened.duration = duration }
            if opened.channelID.isEmpty { opened.channelID = resolvedChannel }
            if opened.channelTitle.isEmpty { opened.channelTitle = stream.channel ?? stream.uploader ?? (stream.lean ? "" : "YouTube") }
            return opened
        }
        // A live stream that's over comes back as its recording. That has its own times, and nothing says when the broadcast began: it
        // starts from the beginning, where the end of the stream would have counted as watched.
        let continuing = switching && live == isLiveStream
        if isLiveStream != live { isLiveStream = live }
        if !switching {
            pipeline.openingStart = nil; pipeline.keptSelection = nil
            queueAhead.opened(currentVideo?.id) { library?.isQueued($0) == true }
        }
        installed = incoming
        // The manifest enforces the ceiling. Match its actual aspect ratio for external HLS too.
        if let ceiling = incoming.ceiling { prepared.item.preferredMaximumResolution = ceiling }
        applyChannelRate()
        // Saved progress resumes a few seconds early for context; a link's own timestamp is exact.
        // A quality switch carries on from exactly where the old stream is, playing or paused as it was.
        // Signed in and with no position here, where the account would resume it (the TV answer the start came from says so).
        let resume = selection.linkStart == nil && !switching ? currentVideo.flatMap { video in
            AccountResume.start(localResume: library?.resumePosition(for: video.id), account: accountStart(video.id),
                                record: library?.state.record(for: video.id), duration: stream.duration ?? video.duration)
        } : nil
        let saved = resume?.seconds
        let carried = continuing ? place : nil, moment = continuing ? liveMoment : nil
        if !switching {
            change { $0.accept(requestedAt: selection.revision) }
            captions.setTracks(stream.captionTracks, spokenLanguage: stream.spokenLanguage)
        } else {
            captions.renewTracks(stream.captionTracks)
        }
        change { $0.adopt(switching: switching) }
        if switching {
            // The displayed frame can only be copied while paused; play or pause is restored after the seek.
            player.rate = 0
            let captured = surfaces.host?.holdFrame() ?? false
            change { $0.cover(captured) }
        }
        change { $0.install(listening: incoming.listening) }   // a stream with no separate audio to play alone drops the wish
        loudnessGain = Loudness.gain(stream.loudness(listening: incoming.listening))
        install(prepared.item, resources: prepared.resources, resumeAt: carried.flatMap { $0.isFinite ? $0 : nil } ?? selection.linkStart ?? saved,
                exact: switching || selection.linkStart != nil,
                continuingSession: continuing, liveMoment: moment)
        details.opened(id, stream, info: WatchInfo(stream, listedAt: video?.timestamp), sameVideo: switching)
        if sponsorBlockEnabled, let id { sponsors.start(videoID: id, duration: stream.duration) }
        if !switching { resumeNotice.show(saved.map { Resumed(position: $0, fromAccount: resume?.fromAccount == true) }) }
    }

    /// For a stream that came without it (`WatchDetails`).
    private func nameChannel(_ title: String, of id: String) {
        guard let video = currentVideo, video.id == id, video.channelTitle.isEmpty else { return }
        currentVideo?.channelTitle = title
    }

    // MARK: Installing and releasing an item

    /// A link's timestamp is exact; a saved position (already a few seconds early) may land on the nearest
    /// keyframe within ±2 s, so the first frame doesn't wait for decoding forward from it.
    private func install(_ item: AVPlayerItem, resources: ManifestServer.Served? = nil, resumeAt: Double? = nil, exact: Bool = true, continuingSession: Bool = false, liveMoment: Date? = nil) {
        // Spectral keeps voices clear at any speed (the default, time-domain, smears them above about 1.5×); its extra
        // cost is a few percent of one core, next to video decode.
        item.audioTimePitchAlgorithm = .spectral
        // A quality switch carries on from the same moment: Rewind with Captions' temporary captions and
        // its return point stay (the boundary is the player's, not the item's).
        if !continuingSession { captions.endRewindCaptions() }
        removeItemObservers()
        watchReports.itemChanging(to: currentURL?.isFileURL == true ? nil : currentVideo?.id, duration: currentVideo?.duration,
                                  continuing: continuingSession, position: player.currentTime().seconds)
        if !continuingSession { library?.beginWatchSession(videoID: currentVideo?.id); leavingUpNext = currentVideo?.id }
        change { $0.itemInstalled(continuing: continuingSession) }
        startup.installed(item)
        // With a tenth of the bytes, audio can buffer further ahead and leave the network alone for longer.
        item.preferredForwardBufferDuration = audioOnlyInstalled ? 30 : 6
        // Play the creator's stereo mix as-is, like the website: AVPlayer otherwise spatializes stereo for AirPods
        // and other headphones (a virtual room with head tracking), which sounds roomy and moves with your head.
        item.allowedAudioSpatializationFormats = []
        itemObservers = PlayerItemObservers(item: item, player: player) { [weak self] event, item in self?.itemEvent(event, item) }
        let previousResources = mediaResources
        mediaResources = resources
        startupProbe.follow(item)
        player.replaceCurrentItem(with: item)
        recovery.installedAt = Date()
        applyPowerCap()
        withExtendedLifetime(previousResources) {}
        awaitedMoment = liveMoment
        if let carried, !carried.handedOver { takeOver(from: carried, item) }   // handed over, this player has the place
        else if liveMoment != nil, let resumeAt { _ = change { $0.seekBegan(to: resumeAt) } }   // on its way, until the item can say where that is
        else if let resumeAt { seek(to: resumeAt, tolerance: exact ? nil : 2, keepingRewindCaptions: continuingSession) }
        else if wantsToPlay { player.playImmediately(atRate: playbackRate) }
        else { player.pause() }
        publish()
    }

    /// The moment of a live stream to go to once its new item is ready. A live item counts its times from when it loaded, so the last
    /// one's say nothing in the next; the time of day in the playlist does.
    @ObservationIgnored private var awaitedMoment: Date?

    private var liveMoment: Date? {
        if let awaitedMoment { return awaitedMoment }
        guard let item = player.currentItem, item.duration.isIndefinite, let date = item.currentDate() else { return nil }
        return date + (place - item.currentTime().seconds)
    }

    private func goToAwaitedMoment(_ item: AVPlayerItem) {
        guard let moment = awaitedMoment else { return }
        // Without a time of day it's the live edge, where a stream starts.
        guard let date = item.currentDate() else { seek(to: .greatestFiniteMagnitude); return }
        seek(to: item.currentTime().seconds + moment.timeIntervalSince(date))
    }

    // MARK: A clicked preview, playing on

    private func pictureIsStill(_ facts: PlayerFacts) -> Bool { facts.pictureCanRest && carried == nil }

    /// Whether a click on this video leaves its preview playing over the stage: where it's the stage that opens, with a picture.
    func canCarry(_ video: FeedVideo) -> Bool {
        !surfaces.elsewhere && !audioOnly && (currentVideo?.id != video.id || player.currentItem == nil)
    }

    private func carry(_ preview: CarriedPreview, _ video: FeedVideo?) {
        carried = preview
        preview.player.volume = player.volume
        if muted { preview.player.isMuted = true }
        // At the speed the video will have, in step with what takes over.
        preview.play(at: video.map { Float(rate(for: $0)) } ?? playbackRate)
    }

    /// The full item is in: it catches up with the preview, which leaves once this shows the same moment. To everything that asks,
    /// that's a seek to where the preview is.
    private func takeOver(from preview: CarriedPreview, _ item: AVPlayerItem) {
        let ticket = change { $0.seekBegan(to: preview.seconds) }
        preview.handOver(to: player, rate: { [weak self] in self.flatMap { $0.wantsToPlay ? $0.playbackRate : nil } }) { [weak self] in
            guard let self, self.carried === preview, self.player.currentItem === item, self.change({ $0.seekLanded(ticket, finished: true) }) else { return }
            self.releaseHeldFrameIfSettled()
            self.publish(); self.saveProgress(settled: false)
            self.updateNowPlaying(force: true)
        }
    }

    /// The page is left, or another window takes the picture: the video goes on from where the preview is, by itself.
    private func dropCarried() {
        guard let carried else { return }
        let seconds = carried.seconds
        endCarried()
        if player.currentItem != nil { seek(to: seconds) }
    }

    private func endCarried() {
        carried?.stop()
        carried = nil
    }

    /// The video that went in, until an item of it is ready: only then does it leave Up Next. Put there again while it plays, it stays.
    @ObservationIgnored private var leavingUpNext: String?

    /// What the installed item says, while it's still the player's (`PlayerItemObservers` drops the rest).
    private func itemEvent(_ event: PlayerItemObservers.Event, _ item: AVPlayerItem) {
        switch event {
        case .status:
            if item.status == .failed { failCurrent(item.error?.localizedDescription ?? "The stream could not be played.", underlying: item.error) }
            else {
                if item.status == .readyToPlay { goToAwaitedMoment(item); watchTimes(of: item); scheduleBufferWidening(for: item); noteNoVideoSurface() }
                if item.status == .readyToPlay, let id = leavingUpNext { leavingUpNext = nil; library?.confirmQueuedPlayback(id: id) }
                publish()
            }
        case .presentationSize(let size):
            let ratio = size.width / size.height
            if videoAspectRatio != ratio { videoAspectRatio = ratio }
            let tier = VideoQuality.tier(for: Int(min(size.width, size.height).rounded()))
            if playingTier != tier { playingTier = tier }
        case .reachedEnd: itemReachedEnd(item)
        case .failedToPlayToEnd(let message, let error): failCurrent(message, underlying: error)
        case .timeJumped, .checkpoint: saveProgress(settled: false)
        case .queuePreparation: queueAhead.refresh(atMoment: true)
        }
    }

    /// How far behind a live stream's edge playback resumes after catching up with it.
    static let liveEdgeMargin = 8.0

    /// At the edge faster than 1× would only catch up again: 1×, and the speed pill says so.
    private func playAtLiveEdge() {
        if playbackRate > 1 { setRateWithoutRemembering(1) }
        player.playImmediately(atRate: playbackRate)
    }

    /// End, or the LIVE pill: a live stream's edge, or a recording's end.
    func goToEnd() {
        guard let item = player.currentItem else { return }
        guard item.duration.isIndefinite else { if item.duration.seconds.isFinite { seek(to: item.duration.seconds) }; return }
        guard let end = item.seekableTimeRanges.last?.timeRangeValue.end.seconds, end.isFinite else { return }
        seekBehindLiveEdge(end, of: item)
    }

    /// A little behind a live stream's edge, playing on there at 1× once the seek lands, if it's still wanted.
    private func seekBehindLiveEdge(_ edge: Double, of item: AVPlayerItem) {
        flash("dot.radiowaves.left.and.right", "Live")
        seek(to: edge - Self.liveEdgeMargin) { [weak self] done in
            guard done, let self, self.player.currentItem === item, self.wantsToPlay else { return }
            self.playAtLiveEdge()
        }
    }

    /// Home: the start, or as far back as a live stream goes.
    func goToStart() {
        guard let item = player.currentItem else { return }
        seek(to: item.duration.isIndefinite ? item.seekableTimeRanges.first?.timeRangeValue.start.seconds ?? 0 : 0)
    }

    /// The item's end, or a stall on its last frame (`PlaybackEnd.decide`): nothing, a live stream's edge, the loop's wrap, or
    /// the video's end and the queue's next video.
    private func itemReachedEnd(_ item: AVPlayerItem, at time: Double? = nil) {
        let live = item.duration.isIndefinite, duration = item.duration.seconds
        let facts = PlaybackEnd.Facts(live: live, liveEdge: live ? item.seekableTimeRanges.last?.timeRangeValue.end.seconds : nil, duration: duration,
                                      seekTarget: seekTarget, ended: state.ended, loading: loading, wantsToPlay: wantsToPlay,
                                      loopEndsWithVideo: loop.endsWithVideo(duration: duration), continuesQueue: continuesQueue,
                                      stopsAfterThisVideo: stopsAfterThisVideo, queueStopsHere: queueAhead.stops(at: currentVideo?.id))
        switch PlaybackEnd.decide(facts, time: time ?? item.currentTime().seconds) {
        case .ignore:
            // Mostly an end from before a seek back. But a seek past where the shorter track ends lands early, at the last segment,
            // and AVPlayer says it's over from there: it has stopped, with nothing else to come.
            guard !live, !state.ended, time == nil else { return }
            Task { [weak self, weak item] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let item, self.player.currentItem === item, self.player.rate == 0, self.wantsToPlay, !self.loading, self.seekTarget == nil else { return }
                self.itemReachedEnd(item, at: item.duration.seconds)
            }
        case .liveEdge(let edge):
            // Faster playback caught up with the live edge and the item stopped loading: back a little, which starts it loading again.
            seekBehindLiveEdge(edge, of: item)
        case .wrapLoop: wrapLoop()
        case .finish(let finish): finishVideo(item, finish)
        }
    }

    private func finishVideo(_ item: AVPlayerItem, _ finish: PlaybackEnd.Finish) {
        if finish.consumesStops { queueAhead.ended(currentVideo?.id) }
        saveProgress(completed: true)
        watchReports.ended(position: item.currentTime().seconds)   // ahead of the pause, which would be reported as one
        change { $0.finished(pausing: finish.pauses) }
        captions.endRewindCaptions()
        captions.videoEnded()
        if finish.pauses { player.pause() }   // after a stall on the last frame the player still has a rate
        publish()
        if currentURL?.isFileURL != true, let currentVideo { onWatchFinished?(currentVideo, true, item.currentTime().seconds) }
        guard finish.continues, currentVideo != nil, let next = library?.nextVideo else { return }
        openVideo(next, revealPlayer: false, trigger: .queue)
    }

    /// This video plays H.264 from now on. Once per video (`canRetryWithoutAV1`).
    private func giveUpAV1(_ url: URL) {
        recovery.noteAV1Failed(url)
        startup.record("av1_fallback")
    }

    /// A recovery resolves only the failed video afresh, at the chosen or the default height (`PlaybackRecovery.evict`).
    private func evictStream(_ url: URL, height: Int? = nil) {
        PlaybackRecovery.evict(url, heights: [height ?? qualityOverride ?? maxHeight, maxHeight])
    }

    /// The playing item failed: retried with H.264, a wait for the network, resolved afresh, or shown (`FailureRoute.item`).
    private func failCurrent(_ message: String, underlying: Error? = nil) {
        recovery.failedItem = player.currentItem
        // Something is already opening over this one, and says so if it fails: another video, while the Floating Player keeps this up, a
        // switch, or this item's own recovery (AVPlayer can tell of one failure twice, by the item's status and by a notification).
        if loading { return }
        pipeline.failedSelection = nil   // Try Again is for this one now, not for a click that failed over it
        if change({ $0.dropHold() }) { surfaces.host?.releaseFrame() }
        guard let url = currentURL, !url.isFileURL else { showFailure(message); return }
        saveProgress()
        let item = player.currentItem
        Task { [weak self] in
            let errors = await item?.recentErrors ?? []
            guard let self, !self.loading, self.player.currentItem === item, self.currentURL == url else { return }
            self.recover(url, from: message, underlying: underlying, errors: errors)
        }
    }

    private func recover(_ url: URL, from message: String, underlying: Error?, errors: [AVPlayerItemErrorLogEvent]) {
        // The account's TV URLs refused partway (a token YouTube now wants): the recovery below, and the next starts, go the usual way.
        let statuses = errors.map(\.errorStatusCode) + [(underlying as NSError?)?.code ?? 0]
        NativePremium.noteForbiddenIfTV(installed?.stream, statusCodes: statuses, message: message)
        let key = url.absoluteString
        switch FailureRoute.item(decoding: underlying.map(PlaybackRecovery.isDecodeFailure) ?? false,
                                 av1Retryable: recovery.canRetryWithoutAV1(codec: installed?.codec ?? "", url: url), wantsToPlay: wantsToPlay,
                                 lostConnection: PlaybackRecovery.lostConnection(underlying, message: message, errors: errors),
                                 claimable: recovery.canClaim(key)) {
        case .retryWithoutAV1:
            // With the same position and play or pause, as a quality change keeps them.
            giveUpAV1(url)
            reopen(url, video: currentVideo, revealPlayer: showingPlayer, trigger: .codecFallback, continuing: true)
        case .waitForNetwork:
            // Resolving with no network would fail and spend the recovery, so first ask whether there is one. The answer takes milliseconds.
            waitForNetwork(url, video: currentVideo) { [weak self] in self?.showFailure(FailureMessage.unreachable) }
        case .reresolve:
            recovery.noteRecovery(key)
            evictStream(url)
            reopen(url, video: currentVideo, revealPlayer: showingPlayer, trigger: .networkRecovery, continuing: true,
                   recoveryReason: "item: " + FailureMessage.logReason(message) + " " + statuses.filter { $0 != 0 }.map(String.init).joined(separator: ","))
        case .show:
            evictStream(url)   // however it's opened next, that isn't what it gets
            showFailure(message)
        }
    }

    private func showFailure(_ message: String) {
        saveProgress()
        startup.fail(message)
        change { $0.failed(FailureMessage.summary(message, signedIn: signedIn())) }; player.pause(); endCarried()
        publish()
    }

    // MARK: Waiting for the network

    /// Listens for the network for this video, and reopens it when a recovery can be claimed (`PlaybackRecovery.listen`). For a
    /// failure, `showOffline` puts it on screen if the path is down, or if it can't be retried yet. `request`: the open that failed.
    private func waitForNetwork(_ url: URL, video: FeedVideo?, stalled: Bool = false, again request: OpenRequest? = nil, showOffline: (() -> Void)? = nil) {
        recovery.listen(for: url.absoluteString, stalled: stalled,
                        stillStalled: { [weak self] in self?.stalledOnNetwork == true }, show: showOffline) {
            var revision: UInt64?
            if !stalled {
                let away = self.leavingPauses
                revision = self.change { $0.retryAfterNetwork(away: away, answering: request?.revision) }
            }
            self.evictStream(url)
            if let request { self.openAgain(request, trigger: .networkRecovery, recoveryReason: "network back", answering: revision); return }
            self.reopen(url, video: video, revealPlayer: self.showingPlayer, trigger: .networkRecovery, continuing: self.player.currentItem != nil,
                        recoveryReason: stalled ? "stall" : "network back")
        }
    }

    var stalledOnNetwork: Bool { facts().stalledOnNetwork }

    /// A stall that lasts means listening for the network; an ordinary moment of buffering doesn't. AVPlayer usually carries on by
    /// itself when the connection returns, so a stall reopens only if it's still stuck a few seconds later (`RecoveryWait`).
    private func noteStallChange() {
        let url = currentURL
        recovery.stallChanged(stalled: stalledOnNetwork, streaming: url.map { !$0.isFileURL } ?? false,
                              stillStalled: { [weak self] in self?.stalledOnNetwork == true }) { [weak self] in
            guard let self, let url else { return }
            self.waitForNetwork(url, video: self.currentVideo, stalled: true)
        }
    }

    /// A file with no video of its own has nothing following it.
    private var queueFollows: Bool { currentURL?.isFileURL == false || currentVideo != nil }

    private func queueFacts() -> QueueAhead.Facts {
        guard queueFollows, !state.ended else { return .init() }
        let item = player.currentItem.flatMap { $0.status == .readyToPlay ? $0 : nil }
        return .init(next: library?.nextVideo, videoID: currentVideo?.id, duration: item?.duration.seconds, position: { item?.currentTime().seconds ?? .nan })
    }

    /// The times the item is watched for: every two minutes to save the place, and near the end to have the queue's next video ready.
    private func watchTimes(of item: AVPlayerItem) {
        guard let observers = itemObservers else { return }
        observers.setQueuePreparation(at: nil)
        let duration = item.duration.seconds
        guard duration.isFinite, duration > 0 else { return }
        if !observers.hasCheckpoints {
            observers.addCheckpoints(at: stride(from: 120.0, to: duration, by: 120).map { CMTime(seconds: $0, preferredTimescale: 600) })
        }
        guard queueFollows else { return }
        observers.setQueuePreparation(at: CMTime(seconds: QueueAhead.moment(in: duration), preferredTimescale: 600))
        queueAhead.refresh()
    }

    /// How far ahead a video buffers once it's being watched: far enough that a 10 s skip lands in loaded video, about 110 ms to
    /// its frame rather than 300–450 ms for one that fetches (scripts/yt bench seek). A start keeps 6 s, which starts as fast as any
    /// size (measured) and wastes little when a video is left at once.
    static let watchingBuffer: TimeInterval = 15

    /// Widens the buffer after 10 s of playing this item, unless the network is metered or in Low Data Mode. Audio-only already
    /// buffers 30 s; a file on this Mac has nothing to fetch.
    private func scheduleBufferWidening(for item: AVPlayerItem) {
        guard let observers = itemObservers else { return }
        guard currentURL?.isFileURL == false, !audioOnlyInstalled else { observers.bufferWidening = nil; return }
        observers.bufferWidening = PlayedFor(.seconds(10)) { [weak observers, weak item] in
            let network = NetworkConditions.shared.current
            guard let item, observers?.isCurrent == true, !network.expensive, !network.constrained else { return }
            item.preferredForwardBufferDuration = max(item.preferredForwardBufferDuration, Self.watchingBuffer)
        }
        observers.bufferWidening?.playing = isPlaying
    }

    private func removeItemObservers(preservingPreparationFor url: URL? = nil) {
        queueAhead.letGo(unless: url)
        itemObservers?.cancel(); itemObservers = nil
    }

    private func cancelResolution() {
        pipeline.cancel()
        recovery.cancelWait()
    }

    /// For `onWatchFinished`, stopping in the outro. Reaching the end has already said so, a failure isn't stopping, and another
    /// account's list isn't this watch's.
    private func watchLeft() {
        guard !state.ended, !itemIsFailed, !sessionChanging, currentURL?.isFileURL != true,
              let currentVideo, player.currentItem != nil else { return }
        onWatchFinished?(currentVideo, false, player.currentTime().seconds)
    }

    /// Saves and drops the current item and everything derived from it; the player stays on screen.
    private func releaseCurrentItem(preservingPreparationFor url: URL? = nil) {
        saveProgress(); removeItemObservers(preservingPreparationFor: url); watchLeft()
        watchReports.released(position: player.currentTime().seconds)
        library?.beginWatchSession(videoID: nil)
        player.pause(); player.replaceCurrentItem(with: nil)
        change { $0.itemReleased() }
        surfaces.host?.releaseFrame()   // a switch abandoned before its first frame mustn't leave its still up until the next video
        mediaResources = nil
        sponsors.reset(); skipNotice.show(nil)
        resumeNotice.show(nil)
        installed = nil; details.released()
        captions.setTracks([])
        if videoAspectRatio != 16 / 9 { videoAspectRatio = 16 / 9 }   // the next video's picture starts from the usual shape
    }

    func stop() {
        noteChoice()
        surfaces.leaveFullScreen()
        closeFloatingPlayer()
        cancelResolution(); change { $0.pause() }
        releaseCurrentItem(); clearLoop(); endCarried()
        stopsAfterThisVideo = false
        currentVideo = nil; currentURL = nil; pendingTitle = nil; isLiveStream = false
        startup.finish("abandoned")
        startup.forget(); pipeline.failedSelection = nil
        change { $0.stopped() }; showingPlayer = false
        title = "Ready when you are"
        publish()
    }

    // MARK: Test media and retry

    /// Plays a file on this Mac, for development and the tests: no network, no account. As `video` it has a history like any other.
    func openFile(_ url: URL, as video: FeedVideo? = nil, startAt: Double? = nil) {
        cancelResolution(); saveProgress(); clearLoop(); endCarried()
        let resume = startAt == nil ? video.flatMap { library?.resumePosition(for: $0.id) }.map { max(0, $0 - 3) } : nil
        change { $0.openedFile() }
        sponsors.reset(); currentVideo = video; currentURL = url; installed = nil; details.released()
        isLiveStream = false; loudnessGain = 1
        captions.setTracks([])
        title = video?.title ?? url.lastPathComponent
        if !floatingPlayerOpen { showingPlayer = true }
        pendingTitle = nil; error = nil; pipeline.failedSelection = nil
        beginStartup(path: "file")
        startup.record("resolved"); startup.record("prepared")
        install(AVPlayerItem(url: url), resumeAt: startAt ?? resume)
        resumeNotice.show(resume.map { Resumed(position: $0) })
    }

    func retry() {
        let selection = pipeline.failedSelection ?? currentURL.map { ($0, currentVideo) }
        guard let (url, video) = selection else { return }
        if url.isFileURL {
            let position = place
            let startAt = position.isFinite && position > 0 ? position : nil
            openFile(url, as: video, startAt: startAt)
        } else {
            evictStream(url)
            guard player.currentItem != nil, url == currentURL else {
                open(url.absoluteString, video: video, startAt: startAskedFor(url))
                return
            }
            // From where it stopped, its last picture held, as a recovery does.
            change { $0.play() }
            reopen(url, video: video, revealPlayer: showingPlayer, trigger: .networkRecovery, continuing: true, recoveryReason: "try again")
        }
    }

    // MARK: Seeking

    /// `tolerance` nil seeks to the frame (within 0.15 s after); a value lets the seek land on a keyframe that close.
    func seek(to seconds: Double, tolerance: Double? = nil, keepingRewindCaptions: Bool = false, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard seconds.isFinite, let item = player.currentItem else { completion?(false); return }
        carried?.hold(); awaitedMoment = nil
        if !keepingRewindCaptions { captions.endRewindCaptions() }
        let raw = item.duration.seconds
        var duration = raw.isFinite && raw > 0 ? raw : currentDuration ?? .greatestFiniteMagnitude
        var earliest = 0.0
        // Live: inside the seekable window (the stream's last few hours).
        if item.duration.isIndefinite, let window = item.seekableTimeRanges.last?.timeRangeValue, window.duration.seconds > 0 {
            earliest = window.start.seconds; duration = window.end.seconds
        }
        let target = max(earliest, min(duration, seconds))
        let ticket = change { $0.seekBegan(to: target) }
        publish()
        let before = CMTime(seconds: tolerance ?? 0, preferredTimescale: 600), after = CMTime(seconds: tolerance ?? 0.15, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: before, toleranceAfter: after) { [weak self, weak item] finished in
            Task { @MainActor in
                // Only a failing item ends one early: it's replaced, and where this was going is where to land (`SeekState.interrupted`).
                guard let self, let item, self.player.currentItem === item, self.change({ $0.seekLanded(ticket, finished: finished) }) else {
                    completion?(false); return
                }
                self.releaseHeldFrameIfSettled()
                if self.state.intent.allowsResume(after: ticket.command) && item.status != .failed { self.player.playImmediately(atRate: self.playbackRate) }
                self.publish(); self.saveProgress(settled: false)
                self.updateNowPlaying(force: true)
                if finished { self.queueAhead.refresh() }
                completion?(finished)
            }
        }
    }

    func rewindWithCaptions() {
        guard !loading, !seeking, player.currentItem?.status == .readyToPlay else { return }
        let position = player.currentTime().seconds
        guard position.isFinite, position > 0.15 else { return }
        let configured = preferences.integer(forKey: CaptionPreference.rewindKey)
        let seconds = CaptionPreference.rewindOptions.contains(configured) ? configured : CaptionPreference.defaultRewindSeconds
        let target = steppingBack(Double(seconds), from: position)
        let rewindID = captions.beginRewindCaptions(until: position)
        seek(to: target, keepingRewindCaptions: true) { [weak self] finished in
            if let rewindID { self?.captions.finishRewindSeek(id: rewindID, succeeded: finished) }
        }
        let elapsed = Int((position - target).rounded())
        let feedback = elapsed > 0 ? "Back \(elapsed)s" : "Back to start"
        flash(rewindID == nil ? "gobackward" : "captions.bubble", feedback, edge: .leading)
    }

    // MARK: Playback speed

    static let playbackRates = PlaybackSpeeds.options
    private var speeds: PlaybackSpeeds
    /// The speed is changing by itself, which isn't a choice to remember.
    @ObservationIgnored private var rateIsntAChoice = false
    private func setRateWithoutRemembering(_ rate: Float) { rateIsntAChoice = true; playbackRate = rate; rateIsntAChoice = false }
    var remembersRateForChannel: Bool { speeds.remembers(currentVideo?.channelID) }

    /// The speed a video will play at: its channel's remembered speed, else the usual one.
    func rate(for video: FeedVideo) -> Double { Double(speeds.speed(for: video.channelID)) }

    func setRemembersRateForChannel(_ remember: Bool) {
        guard let channel = currentVideo?.channelID, !channel.isEmpty else { return }
        speeds.remember(remember ? playbackRate : nil, for: channel)
        if !remember { applyChannelRate() }
    }

    /// A channel's remembered speed; nil plays it at the usual speed.
    func channelRate(for channelID: String) -> Float? { speeds.channels[channelID] }
    /// Every channel with a remembered speed, for Settings' list.
    var channelsWithRates: [String] { Array(speeds.channels.keys) }

    /// Remembers a channel's speed, or forgets it. Playing one of its videos, the speed changes now.
    func setChannelRate(_ rate: Float?, for channelID: String) {
        guard !channelID.isEmpty, rate.map(Self.playbackRates.contains) ?? true else { return }
        speeds.remember(rate, for: channelID)
        if currentVideo?.channelID == channelID { applyChannelRate() }
    }

    /// The current video's channel speed if remembered, otherwise the usual one.
    private func applyChannelRate() {
        let rate = speeds.speed(for: currentVideo?.channelID)
        if rate != playbackRate { setRateWithoutRemembering(rate) }
    }

    /// Shift-. / Shift-, as on YouTube: one step through the speed menu's rates.
    func stepPlaybackRate(_ direction: Int) { playbackRate = PlaybackSpeeds.step(from: playbackRate, direction) }

    // MARK: Transport

    /// Number keys jump to tenths of the video, as on YouTube.
    func seek(toFraction fraction: Double, completion: (@MainActor (Bool) -> Void)? = nil) {
        let span = PlaybackClock.span(player.currentItem)
        guard span.length.isFinite, span.length > 0 else { completion?(false); return }
        seek(to: span.start + span.length * min(1, max(0, fraction)), completion: completion)
    }

    /// Where the scrubbers' 0 is (`PlaybackClock.span`): a live stream's window start, a recording's 0.
    var timelineStart: Double { PlaybackClock.span(player.currentItem).start }
    /// A time as the scrubbers and the clock count it.
    func seekOnTimeline(_ seconds: Double, completion: (@MainActor (Bool) -> Void)? = nil) { seek(to: timelineStart + seconds, completion: completion) }

    /// The loop is kept in the stream's own times.
    var loopOnTimeline: ABLoop { loop.isOff ? loop : loop.shifted(by: -timelineStart) }

    /// Plays the queue's next video (`AppModel.playNext`). Set by the app.
    @ObservationIgnored var playNextInQueue: (() -> Bool)?

    /// `,` and `.`: one frame back or forward, pausing first, as on YouTube. Streamed items often can't `step(byCount:)`: a seek.
    func stepFrame(_ count: Int) {
        guard let item = player.currentItem, item.status == .readyToPlay, !audioOnlyInstalled else { return }
        if wantsToPlay { saveProgress(); change { $0.pause() }; player.pause(); publish() }
        if count > 0 ? item.canStepForward : item.canStepBackward { surfaces.stir(); item.step(byCount: count); return }
        let position = seekTarget ?? player.currentTime().seconds
        guard position.isFinite else { return }
        seek(to: position + Double(count) / (installed?.frameRate ?? InstalledStream.usualFrameRate), tolerance: 0)
    }

    func skip(by seconds: Double) {
        let position = seekTarget ?? player.currentTime().seconds
        guard position.isFinite else { return }
        seek(to: seconds < 0 ? steppingBack(-seconds, from: position) : position + seconds)
    }

    private func steppingBack(_ seconds: Double, from position: Double) -> Double {
        SponsorRanges.steppingBack(seconds, from: position, over: sponsorSpans.filter(\.skips).map(\.range))
    }

    /// The playhead is at the end, whether or not the player has said so.
    private var itemAtEnd: Bool {
        guard let item = player.currentItem else { return false }
        return PlaybackEnd.isAtEnd(time: item.currentTime().seconds, duration: item.duration.seconds)
    }

    /// Trying again might help (`FailureMessage.Kind.retryable`). A removed or private video's answer won't change, so no
    /// control, key or hot key retries it; its failure offers what can help instead.
    var failureRetryable: Bool { playbackFailure.map { FailureMessage.Kind(message: $0).retryable } ?? true }

    func togglePlayback() {
        if phase == .failed { change { $0.returned() }; if failureRetryable { retry() }; return }
        if hasSelection, wantsToPlay { saveProgress() }
        switch change({ $0.toggle(atEnd: itemAtEnd) }) {
        case .none: return
        case .pause: player.pause(); carried?.pause()
        case .restart: seek(to: 0)
        case .play:
            if let carried, !carried.handedOver { carried.play(at: playbackRate) }
            else if player.currentItem != nil, !renewExpiredStream() { player.playImmediately(atRate: playbackRate) }
        }
        publish()
    }

    /// Left paused past its addresses' end, usually six hours: opened again where it stopped, rather than once it has played what it
    /// had and failed. True when that's under way.
    private func renewExpiredStream() -> Bool {
        guard !loading, let url = currentURL, !url.isFileURL, installed?.stream.hasExpired == true else { return false }
        recovery.failedItem = player.currentItem   // it can't play on, so if this fails there's nothing to go back to
        evictStream(url)
        reopen(url, video: currentVideo, revealPlayer: showingPlayer, trigger: .networkRecovery, continuing: true, recoveryReason: "expired")
        return true
    }

    /// The Mac going to sleep: paused, as a person would (waking shouldn't start a video out loud), and where it is saved.
    func pauseForSleep() {
        saveProgress()
        guard change({ $0.sleep() }) == .pause else { return }
        player.pause(); carried?.pause()
        publish()
    }

    func undoSponsorSkip() { sponsors.undo(); skipNotice.show(nil) }

    func startOver() { resumeNotice.show(nil); seek(to: 0) }

    /// The held picture gave up after 4 s (`NativePlayer`): nothing waits on it any more, so play and pause answer again, and a
    /// later quality switch shows its spinner and label.
    func frameHoldTimedOut() { if change({ $0.dropHold() }) { publish() } }

    /// The held still goes once the new stream shows the right moment: its first frame, and the seek to where the old one was.
    private func releaseHeldFrameIfSettled() {
        if let carried, carried.handedOver, hasFirstFrame, !seeking { self.carried = nil; carried.finish() }
        guard change({ $0.settle(itemFailed: player.currentItem?.status == .failed) }) else { return }
        surfaces.host?.releaseFrame()
    }

    /// With no layer attached nothing will ever show a first frame, so startup settles on the item being ready instead
    /// (an auto-advance while the window is covered). The layer reports its own frame once it's attached again.
    func noteNoVideoSurface() {
        if !surfaces.layerAttached, !hasFirstFrame, player.currentItem?.status == .readyToPlay { firstFrameReady(displayable: false) }
    }

    func firstFrameReady(displayable: Bool = true) {
        change { $0.firstFrame(displayable: displayable) }
        captions.playbackStarted()
        releaseHeldFrameIfSettled()
        details.firstFrame()
        startup.record(displayable ? "first_frame" : "item_ready_without_surface", of: player.currentItem)
        publish()
    }

    func sampleInlineStartupMotion(whileVisible: () -> Bool) async {
        await startupProbe.sampleMotion(of: { surfaces.host?.displayedBuffer() }, whileVisible: whileVisible)
    }
}
